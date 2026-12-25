/* Set a relocatable RUNPATH on the ELF files a recipe installed.
 *
 * usage: devkit-finalize-elf PREFIX
 *
 * Every regular file below PREFIX that carries an ELF header with a dynamic
 * section, and that no installed package owns, gets a RUNPATH of $ORIGIN and
 * the private library directory relative to the file. patchelf rewrites the
 * file in place.
 *
 * A compiled program rather than a script on purpose. patchelf rewrites files
 * under a running process, so an interpreter that lives in the same prefix as
 * the files it rewrites rewrites its own loaded modules. The Perl version of
 * this helper died that way during the perl recipe's build: the freshly built
 * perl had replaced the seed perl the finalizer had started with, and the
 * process crashed in Cwd.so right after patchelf had rewritten it. This binary
 * links nothing from the channel, and its own file belongs to its package,
 * which the ownership records exclude, so it never rewrites anything it has
 * loaded.
 */

#define _GNU_SOURCE

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

_Noreturn static void die(const char *format, ...)
{
        va_list args;
        va_start(args, format);
        fprintf(stderr, "devkit-finalize-elf: ");
        vfprintf(stderr, format, args);
        va_end(args);
        fputc('\n', stderr);
        exit(1);
}

static void *xmalloc(size_t size)
{
        void *block = malloc(size ? size : 1);
        if (!block)
                die("out of memory");
        return block;
}

static char *xstrdup(const char *text)
{
        char *copy = xmalloc(strlen(text) + 1);
        strcpy(copy, text);
        return copy;
}

static char *xasprintf(const char *format, ...)
{
        char *text = NULL;
        va_list args;
        va_start(args, format);
        if (vasprintf(&text, format, args) < 0)
                die("out of memory");
        va_end(args);
        return text;
}

/* A growable list of file names. */
typedef struct {
        char **items;
        size_t length;
        size_t capacity;
} List;

static void list_push(List *list, char *text)
{
        if (list->length == list->capacity) {
                list->capacity = list->capacity ? list->capacity * 2 : 128;
                list->items = realloc(list->items,
                                      list->capacity * sizeof *list->items);
                if (!list->items)
                        die("out of memory");
        }
        list->items[list->length++] = text;
}

static int compare_strings(const void *left, const void *right)
{
        return strcmp(*(char *const *)left, *(char *const *)right);
}

/* A hash set of the file names installed packages own. */
#define SET_SIZE (1u << 17)
typedef struct {
        char *slots[SET_SIZE];
} Set;

static uint64_t hash(const char *text)
{
        uint64_t value = 1469598103934665603ull;
        for (; *text; text++) {
                value ^= (unsigned char)*text;
                value *= 1099511628211ull;
        }
        return value;
}

static void set_add(Set *set, char *text)
{
        size_t slot = hash(text) & (SET_SIZE - 1);
        while (set->slots[slot]) {
                if (!strcmp(set->slots[slot], text)) {
                        free(text);
                        return;
                }
                slot = (slot + 1) & (SET_SIZE - 1);
        }
        set->slots[slot] = text;
}

static int set_has(const Set *set, const char *text)
{
        size_t slot = hash(text) & (SET_SIZE - 1);
        while (set->slots[slot]) {
                if (!strcmp(set->slots[slot], text))
                        return 1;
                slot = (slot + 1) & (SET_SIZE - 1);
        }
        return 0;
}

static const char *skip_space(const char *cursor, const char *end)
{
        while (cursor < end && (*cursor == ' ' || *cursor == '\t' ||
                                *cursor == '\n' || *cursor == '\r'))
                cursor++;
        return cursor;
}

static void put_utf8(char **out, unsigned code)
{
        char *o = *out;
        if (code < 0x80) {
                *o++ = (char)code;
        } else if (code < 0x800) {
                *o++ = (char)(0xC0 | (code >> 6));
                *o++ = (char)(0x80 | (code & 0x3F));
        } else if (code < 0x10000) {
                *o++ = (char)(0xE0 | (code >> 12));
                *o++ = (char)(0x80 | ((code >> 6) & 0x3F));
                *o++ = (char)(0x80 | (code & 0x3F));
        } else {
                *o++ = (char)(0xF0 | (code >> 18));
                *o++ = (char)(0x80 | ((code >> 12) & 0x3F));
                *o++ = (char)(0x80 | ((code >> 6) & 0x3F));
                *o++ = (char)(0x80 | (code & 0x3F));
        }
        *out = o;
}

static unsigned hex4(const char *cursor)
{
        unsigned value = 0;
        for (int index = 0; index < 4; index++) {
                unsigned digit;
                char c = cursor[index];
                if (c >= '0' && c <= '9')
                        digit = (unsigned)(c - '0');
                else if (c >= 'a' && c <= 'f')
                        digit = (unsigned)(c - 'a' + 10);
                else if (c >= 'A' && c <= 'F')
                        digit = (unsigned)(c - 'A' + 10);
                else
                        die("bad \\u escape in an ownership record");
                value = value * 16 + digit;
        }
        return value;
}

/* Decode the JSON string at cursor, which points at the opening quote. */
static char *json_string(const char *cursor, const char *end,
                         const char **after)
{
        const char *p = cursor + 1;
        char *out = xmalloc((size_t)(end - p) + 1);
        char *o = out;
        while (p < end && *p != '"') {
                if (*p != '\\') {
                        *o++ = *p++;
                        continue;
                }
                p++;
                if (p >= end)
                        break;
                switch (*p++) {
                case '"':
                        *o++ = '"';
                        break;
                case '\\':
                        *o++ = '\\';
                        break;
                case '/':
                        *o++ = '/';
                        break;
                case 'b':
                        *o++ = '\b';
                        break;
                case 'f':
                        *o++ = '\f';
                        break;
                case 'n':
                        *o++ = '\n';
                        break;
                case 'r':
                        *o++ = '\r';
                        break;
                case 't':
                        *o++ = '\t';
                        break;
                case 'u':
                        if (p + 4 > end)
                                die("truncated \\u escape in an ownership record");
                        put_utf8(&o, hex4(p));
                        p += 4;
                        break;
                default:
                        die("bad escape in an ownership record");
                }
        }
        if (p >= end)
                die("unterminated string in an ownership record");
        *o = '\0';
        *after = p + 1;
        return out;
}

/* Add the strings of a JSON array of strings to the set; cursor points at
 * the opening bracket. */
static void collect_array(const char *cursor, const char *end, Set *set)
{
        cursor = skip_space(cursor + 1, end);
        if (cursor < end && *cursor == ']')
                return;
        for (;;) {
                cursor = skip_space(cursor, end);
                if (cursor >= end || *cursor != '"')
                        die("unexpected content in a files list of an ownership record");
                set_add(set, json_string(cursor, end, &cursor));
                cursor = skip_space(cursor, end);
                if (cursor >= end)
                        die("unterminated files list in an ownership record");
                if (*cursor == ']')
                        return;
                if (*cursor != ',')
                        die("bad separator in a files list of an ownership record");
                cursor++;
        }
}

static char *read_file(const char *path, size_t *length)
{
        int fd = open(path, O_RDONLY);
        if (fd < 0)
                die("cannot read %s: %s", path, strerror(errno));
        size_t size = 0, capacity = 4096;
        char *data = xmalloc(capacity);
        for (;;) {
                if (size == capacity) {
                        capacity *= 2;
                        data = realloc(data, capacity);
                        if (!data)
                                die("out of memory");
                }
                ssize_t got = read(fd, data + size, capacity - size);
                if (got < 0)
                        die("cannot read %s: %s", path, strerror(errno));
                if (got == 0)
                        break;
                size += (size_t)got;
        }
        close(fd);
        data = realloc(data, size + 1);
        if (!data)
                die("out of memory");
        data[size] = '\0';
        *length = size;
        return data;
}

/* Read the JSON records under conda-meta and add every "files" entry to the
 * set. The records
 * are machine written; a full JSON parser is not worth it for one key. */
static void load_owned(const char *prefix, Set *set)
{
        char *directory = xasprintf("%s/conda-meta", prefix);
        DIR *dir = opendir(directory);
        free(directory);
        if (!dir)
                return;
        struct dirent *entry;
        while ((entry = readdir(dir))) {
                size_t length = strlen(entry->d_name);
                if (length < 6 || strcmp(entry->d_name + length - 5, ".json"))
                        continue;
                char *path =
                        xasprintf("%s/conda-meta/%s", prefix, entry->d_name);
                size_t size;
                char *data = read_file(path, &size);
                const char *cursor = data, *end = data + size;
                while ((cursor = strstr(cursor, "\"files\"")) != NULL) {
                        cursor = skip_space(cursor + 7, end);
                        if (cursor < end && *cursor == ':')
                                cursor = skip_space(cursor + 1, end);
                        if (cursor < end && *cursor == '[') {
                                collect_array(cursor, end, set);
                        } else if (cursor < end && *cursor == '"') {
                                /* A large record stores the list as a string holding the JSON. */
                                const char *after;
                                char *inner = json_string(cursor, end, &after);
                                const char *start = strchr(inner, '[');
                                if (start)
                                        collect_array(start,
                                                      inner + strlen(inner),
                                                      set);
                                free(inner);
                                cursor = after;
                        }
                        cursor++; /* continue the search after this entry */
                }
                free(data);
                free(path);
        }
        closedir(dir);
}

static void walk(const char *directory, List *files)
{
        DIR *dir = opendir(directory);
        if (!dir)
                die("cannot open %s: %s", directory, strerror(errno));
        struct dirent *entry;
        while ((entry = readdir(dir))) {
                if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, ".."))
                        continue;
                char *path = xasprintf("%s/%s", directory, entry->d_name);
                struct stat st;
                if (lstat(path, &st) != 0)
                        die("cannot stat %s: %s", path, strerror(errno));
                if (S_ISDIR(st.st_mode)) {
                        walk(path, files);
                        free(path);
                } else if (S_ISREG(st.st_mode)) {
                        list_push(files, path);
                } else {
                        free(path);
                }
        }
        closedir(dir);
}

static uint16_t le16(const unsigned char *p)
{
        return (uint16_t)(p[0] | (p[1] << 8));
}

static uint32_t le32(const unsigned char *p)
{
        return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) |
               ((uint32_t)p[3] << 24);
}

static uint64_t le64(const unsigned char *p)
{
        uint64_t value = 0;
        for (int index = 7; index >= 0; index--)
                value = (value << 8) | p[index];
        return value;
}

/* Whether the ELF file has a dynamic section. Dies for other classes. */
static int has_dynamic_section(const char *path)
{
        int fd = open(path, O_RDONLY);
        if (fd < 0)
                die("cannot read %s: %s", path, strerror(errno));
        unsigned char header[64];
        ssize_t got = read(fd, header, sizeof header);
        int dynamic = 0;
        if (got >= 4 && !memcmp(header,
                                "\x7f"
                                "ELF",
                                4)) {
                if (got < 64 || header[4] != 2 || header[5] != 1)
                        die("unsupported ELF class or endianness: %s", path);
                uint64_t offset = le64(header + 32);
                uint16_t entry_size = le16(header + 54);
                uint16_t count = le16(header + 56);
                if (entry_size >= 56 && count && count < 4096) {
                        size_t size = (size_t)entry_size * count;
                        unsigned char *table = xmalloc(size);
                        if (pread(fd, table, size, (off_t)offset) ==
                            (ssize_t)size) {
                                for (uint16_t index = 0; index < count; index++)
                                        if (le32(table +
                                                 (size_t)index * entry_size) ==
                                            2)
                                                dynamic = 1;
                        }
                        free(table);
                }
        }
        close(fd);
        return dynamic;
}

static void append(char **out, const char *text, size_t length)
{
        memcpy(*out, text, length);
        *out += length;
}

static size_t count_components(const char *path)
{
        size_t total = 0;
        while (*path) {
                while (*path == '/')
                        path++;
                if (!*path)
                        break;
                total++;
                while (*path && *path != '/')
                        path++;
        }
        return total;
}

/* The lexical relative path from base to target, both absolute: the
 * os.path.relpath the first version used, without touching the file system. */
static char *relative_path(const char *target, const char *base)
{
        size_t base_count = count_components(base);
        /* Count the components both paths share from the root. */
        const char *t = target, *b = base;
        size_t shared = 0;
        for (;;) {
                while (*t == '/')
                        t++;
                while (*b == '/')
                        b++;
                if (!*t || !*b)
                        break;
                const char *te = t, *be = b;
                while (*te && *te != '/')
                        te++;
                while (*be && *be != '/')
                        be++;
                if ((size_t)(te - t) != (size_t)(be - b) ||
                    memcmp(t, b, (size_t)(te - t)))
                        break;
                shared++;
                t = te, b = be;
        }
        size_t ups = base_count - shared;
        /* t points at the first component of target that differs, if any. */
        size_t rest_length = strlen(t);
        char *out = xmalloc(ups * 3 + rest_length + 2);
        char *o = out;
        if (!ups && !rest_length) {
                strcpy(o, ".");
                return out;
        }
        for (size_t index = 0; index < ups; index++) {
                if (o != out)
                        *o++ = '/';
                append(&o, "..", 2);
        }
        while (*t) {
                while (*t == '/')
                        t++;
                if (!*t)
                        break;
                const char *te = t;
                while (*te && *te != '/')
                        te++;
                if (o != out)
                        *o++ = '/';
                append(&o, t, (size_t)(te - t));
                t = te;
        }
        *o = '\0';
        return out;
}

static char *directory_of(const char *path)
{
        const char *slash = strrchr(path, '/');
        if (!slash)
                return xstrdup(".");
        if (slash == path)
                return xstrdup("/");
        char *directory = xmalloc((size_t)(slash - path) + 1);
        memcpy(directory, path, (size_t)(slash - path));
        directory[slash - path] = '\0';
        return directory;
}

int main(int argc, char **argv)
{
        if (argc != 2) {
                fprintf(stderr, "usage: devkit-finalize-elf PREFIX\n");
                return 2;
        }
        const char *prefix = argv[1];
        size_t prefix_length = strlen(prefix);
        while (prefix_length > 1 && prefix[prefix_length - 1] == '/')
                prefix_length--;
        char *root = xmalloc(prefix_length + 1);
        memcpy(root, prefix, prefix_length);
        root[prefix_length] = '\0';

        static Set owned;
        load_owned(root, &owned);

        List files = { 0 };
        walk(root, &files);
        qsort(files.items, files.length, sizeof *files.items, compare_strings);
        char *library = xasprintf("%s/lib/devkit/lib", root);

        for (size_t index = 0; index < files.length; index++) {
                char *path = files.items[index];
                const char *relative = path + prefix_length;
                while (*relative == '/')
                        relative++;
                if (set_has(&owned, relative))
                        continue;
                if (!has_dynamic_section(path))
                        continue;
                char *directory = directory_of(path);
                char *relative_target = relative_path(library, directory);
                char *runpath;
                if (!strcmp(relative_target, ".")) {
                        runpath = xstrdup("$ORIGIN");
                } else {
                        runpath = xasprintf("$ORIGIN:$ORIGIN/%s",
                                            relative_target);
                }
                free(directory);
                free(relative_target);

                struct stat st;
                if (stat(path, &st) != 0)
                        die("cannot stat %s: %s", path, strerror(errno));
                mode_t mode = st.st_mode & 07777;
                if (chmod(path, mode | S_IWUSR) != 0)
                        die("cannot make %s writable: %s", path,
                            strerror(errno));
                pid_t child = fork();
                if (child < 0)
                        die("cannot fork: %s", strerror(errno));
                if (child == 0) {
                        execlp("patchelf", "patchelf", "--set-rpath", runpath,
                               path, (char *)NULL);
                        fprintf(stderr,
                                "devkit-finalize-elf: cannot run patchelf: %s\n",
                                strerror(errno));
                        _exit(127);
                }
                int status = 0;
                while (waitpid(child, &status, 0) < 0 && errno == EINTR) {
                }
                chmod(path, mode);
                if (!WIFEXITED(status) || WEXITSTATUS(status) != 0)
                        die("patchelf failed for %s", path);
                free(runpath);
                free(path);
        }
        free(files.items);
        free(library);
        free(root);
        return 0;
}

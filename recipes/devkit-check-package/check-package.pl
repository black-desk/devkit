#!/usr/bin/env perl
# Audit package-owned files, or a completed channel's installed prefix.
#
# The ELF dynamic section is read here rather than with readelf: the audit
# runs in the test environment of every package, and binutils would be one
# more dependency of every recipe's tests. Perl is used for the same reason:
# the closure's packages are tested before Python exists in the channel.

use strict;
use warnings;
use Cwd qw(realpath);
use File::Basename qw(dirname basename);
use File::Spec;
use File::Find;
use Getopt::Long qw(GetOptions);
use JSON::PP qw(decode_json);

my @PUBLIC_DEVELOPMENT = ("include", "lib/pkgconfig", "lib/cmake", "share/cmake");
my $TEST_INPUTS = "etc/conda/test-files";
my $DEVELOPMENT = "lib/devkit";
my $PRIVATE_LIB = "$DEVELOPMENT/lib";
# These are unmodified target-system inputs, not channel-built runtime files.
my @SYSROOTS = map {"$_/sysroot"} ("x86_64-pc-linux-gnu", "x86_64-conda-linux-gnu");
# The virtual DSOs, the loader and the host glibc are provided by the runtime
# rather than the channel; a package test does not install the sysroot. Every
# other NEEDED entry must resolve through the ELF's RUNPATH or a sysroot.
my %HOST_LIBRARIES = map {$_ => 1} (
    "linux-vdso.so.1",  "linux-vdso64.so.1",
    "ld-linux-x86-64.so.2", "ld64.so.2",
    "libc.so.6",       "libm.so.6",
    "libpthread.so.0", "libdl.so.2",
    "librt.so.1",      "libutil.so.1",
    "libresolv.so.2",
);

# The Python representation of a string, which the earlier messages used.
sub repr {
    my ($text) = @_;
    return "'$text'" unless $text =~ /'/;
    $text =~ s/\\/\\\\/g;
    return "\"$text\"";
}

sub is_relative_to {
    my ($path, $root) = @_;
    return $path eq $root || index($path, "$root/") == 0;
}

# Resolve a path the way Python's Path.resolve does without strict: existing
# components follow their symlinks, the rest is normalized lexically.
sub resolve_path {
    my ($path) = @_;
    my @trailing;
    my $current = $path;
    while (!-e $current && !-l $current) {
        my $name = basename($current);
        return File::Spec->rootdir() if $name eq File::Spec->rootdir();
        unshift @trailing, $name;
        $current = dirname($current);
    }
    my $resolved = realpath($current) // $current;
    # Lexical normalization of the part that does not exist.
    my @parts;
    for my $part (split m{/}, join("/", $resolved, @trailing)) {
        next if $part eq "" || $part eq ".";
        if ($part eq "..") {
            pop @parts if @parts;
            next;
        }
        push @parts, $part;
    }
    return "/" . join("/", @parts);
}

sub parts {
    my ($relative) = @_;
    return grep {$_ ne "" && $_ ne "."} split m{/}, $relative;
}

sub suffix {
    my ($name) = @_;
    return $name =~ /\.([^.\/]+)$/ ? ".$1" : "";
}

# Read the dynamic section of an ELF file: {needed => [], runpath => [],
# rpath => [], dynamic => 0|1}. Little-endian ELF32 and ELF64 are read.
sub elf_dynamic {
    my ($file) = @_;
    open my $stream, "<:raw", $file or die "cannot read $file: $!";
    local $/;
    my $data = <$stream>;
    close $stream;
    my %dyn = (needed => [], runpath => [], rpath => [], dynamic => 0);
    return \%dyn unless defined $data && length($data) >= 52 && substr($data, 0, 4) eq "\x7fELF";
    my ($class, $data_order) = unpack("C C", substr($data, 4, 2));
    # Packages ship foreign-architecture ELF as test data: Go's source tree
    # holds PowerPC and other objects under debug/elf/testdata. They have no
    # dynamic section to audit, like the readelf-based version concluded.
    return \%dyn unless ($class == 1 || $class == 2) && $data_order == 1;
    my $is64 = $class == 2;
    # e_phoff, e_phentsize and e_phnum: ELF64 at 32, 54 and 56; ELF32 at 28, 42
    # and 44.
    my ($phoff, $phentsize, $phnum) = $is64
        ? unpack("Q<x14vv", substr($data, 32, 26))
        : unpack("L<x10vv", substr($data, 28, 18));
    my (@dynamic, @loads);
    for my $index (0 .. $phnum - 1) {
        my $offset = $phoff + $index * $phentsize;
        # Phdr: type, flags (ELF64 only), offset, vaddr, paddr, filesz.
        my ($type, $p_offset, $p_vaddr, $p_filesz) = $is64
            ? unpack("L<x4Q<Q<x8Q<", substr($data, $offset, 40))
            : unpack("L<L<L<x4L<", substr($data, $offset, 20));
        push @dynamic, [$p_offset, $p_vaddr, $p_filesz] if $type == 2;    # PT_DYNAMIC
        push @loads,   [$p_offset, $p_vaddr, $p_filesz] if $type == 1;    # PT_LOAD
    }
    return \%dyn unless @dynamic;
    $dyn{dynamic} = 1;
    my ($doffset, $dvaddr, $dfilesz) = @{$dynamic[0]};
    my ($strtab, @needed, $runpath, $rpath);
    my $entry = $is64 ? 16 : 8;
    for (my $position = 0; $position + $entry <= $dfilesz; $position += $entry) {
        my ($tag, $value) = $is64
            ? unpack("q<Q<", substr($data, $doffset + $position, 16))
            : unpack("l<L<", substr($data, $doffset + $position, 8));
        last if $tag == 0;                                              # DT_NULL
        push @needed, $value if $tag == 1;                              # DT_NEEDED
        $strtab = $value if $tag == 5;                                  # DT_STRTAB
        $rpath = $value if $tag == 15;                                  # DT_RPATH
        $runpath = $value if $tag == 29;                                # DT_RUNPATH
    }
    return \%dyn unless defined $strtab;
    my $string_offset;
    for my $load (@loads) {
        my ($p_offset, $p_vaddr, $p_filesz) = @$load;
        if ($strtab >= $p_vaddr && $strtab < $p_vaddr + $p_filesz) {
            $string_offset = $strtab - $p_vaddr + $p_offset;
            last;
        }
    }
    die "string table outside the loaded segments: $file\n" unless defined $string_offset;
    my $string_at = sub {
        my ($index) = @_;
        my $start = $string_offset + $index;
        my $end = index($data, "\0", $start);
        die "unterminated string in $file\n" if $end < 0;
        return substr($data, $start, $end - $start);
    };
    $dyn{needed} = [map {$string_at->($_)} @needed];
    $dyn{rpath} = [defined $rpath ? split(/:/, $string_at->($rpath), -1) : ()];
    $dyn{runpath} = [defined $runpath ? split(/:/, $string_at->($runpath), -1) : ()];
    return \%dyn;
}

# Use installation ownership records, never audit dependencies as this package.
sub package_files {
    my ($prefix, $package) = @_;
    my @records;
    for my $record (glob("$prefix/conda-meta/*.json")) {
        open my $stream, "<:raw", $record or die "cannot read $record: $!";
        my $data = do {local $/; <$stream>};
        close $stream;
        my $json = decode_json($data);
        push @records, $json if ($json->{name} // "") eq $package;
    }
    die "expected one installed record for $package, got " . scalar(@records) . "\n"
        unless @records == 1;
    die "missing file ownership list for $package\n"
        unless exists $records[0]{files};
    # The installer writes UTF-8 JSON. Return filesystem bytes, like File::Find
    # does for the whole-prefix audit, for both literal and escaped JSON paths.
    my @files = @{$records[0]{files}};
    utf8::encode($_) for @files;
    return @files;
}

# Search RUNPATH in order for each direct dependency, then check the sysroot.
# dlopen paths cannot be inferred from NEEDED and may be allowed per file.
sub runtime_errors {
    my ($path, $prefix, $dyn, $check_redundant, $allowed_unused) = @_;
    my @errors;
    push @errors, "DT_RPATH is forbidden; use DT_RUNPATH: $path" if @{$dyn->{rpath}};
    my @entries = (@{$dyn->{runpath}}, @{$dyn->{rpath}});
    my @search_paths;
    my %seen_dirs;
    for my $entry (@entries) {
        my $suffix;
        if ($entry eq '$ORIGIN' || $entry eq '${ORIGIN}') {
            $suffix = "";
        } elsif ($entry =~ /^\$ORIGIN\/(.*)$/s || $entry =~ /^\$\{ORIGIN\}\/(.*)$/s) {
            $suffix = $1;
        } else {
            push @errors, "non-runtime search path in $path: " . repr($entry);
            next;
        }
        if (index($suffix, '$') >= 0) {
            push @errors, "unsupported runtime path token in $path: " . repr($entry);
            next;
        }
        # Normalize parent traversal and resolve installed directory aliases.
        my $target = resolve_path(dirname($path) . "/" . ($suffix eq "" ? "." : $suffix));
        if (!is_relative_to($target, $prefix)) {
            push @errors, "runtime search path escapes prefix in $path: $entry";
        } elsif (
            is_relative_to($target, "$prefix/$DEVELOPMENT")
            && !(
                is_relative_to($target, "$prefix/$PRIVATE_LIB")
                || is_relative_to($target, "$prefix/lib/devkit/libexec")
                || is_relative_to($target, "$prefix/lib/devkit/sbin")
            )
        ) {
            push @errors, "metadata runtime search path in $path: $entry";
        } elsif ($check_redundant && $seen_dirs{$target}++) {
            push @errors, "duplicate runtime search directory in $path: $entry";
        } else {
            push @search_paths, [$entry, $target];
        }
    }
    my %used_dirs;
    my @sysroot_dirs = map {
        my $root = "$prefix/$_";
        map {"$root/$_"} ("lib", "lib64", "usr/lib", "usr/lib64");
    } @SYSROOTS;
    for my $name (@{$dyn->{needed}}) {
        next if $HOST_LIBRARIES{$name};
        my ($match) = grep {-e "$_->[1]/$name"} @search_paths;
        if (defined $match) {
            $used_dirs{$match->[1]} = 1;
        } elsif (!grep {-e "$_/$name"} @sysroot_dirs) {
            push @errors, "unresolved NEEDED entry in $path: $name";
        }
    }
    if ($check_redundant) {
        my $public_bin = dirname($path) eq "$prefix/bin";
        for my $search_path (@search_paths) {
            my ($entry, $target) = @$search_path;
            next if $used_dirs{$target} || $allowed_unused->{$entry};
            # The finalizer can use the default bin path without inspecting NEEDED.
            next if $public_bin && $entry eq '$ORIGIN/../' . $PRIVATE_LIB;
            push @errors, "unused runtime search directory in $path: $entry";
        }
    }
    return @errors;
}

sub check_prefix {
    my ($prefix, $files, %options) = @_;
    my $check_runpath = $options{check_runpath} // 1;
    my $allow_aliases = $options{allow_seed_runtime_aliases} // 0;
    if (!defined $files) {
        $files = [];
        my $wanted = sub {
            my $path = $File::Find::name;
            return if $path eq $prefix;
            push @$files, substr($path, length($prefix) + 1) if -l $path || -f _;
        };
        File::Find::find({wanted => $wanted, no_chdir => 1}, $prefix);
    }
    my %seen;
    my @errors;
    for my $name (sort grep {!$seen{$_}++} @$files) {
        my @parts = parts($name);
        my $is_absolute = $name =~ m{^/};
        if ($is_absolute || grep {$_ eq ".."} @parts) {
            push @errors, "invalid package file path: $name";
            next;
        }
        unless (@parts) {
            push @errors, "invalid package file path: " . repr($name);
            next;
        }
        my $relative = join("/", @parts);
        next if is_relative_to($relative, $TEST_INPUTS)
            || $parts[0] eq "info" || $parts[0] eq "conda-meta";
        my $path = "$prefix/$relative";
        if (grep {is_relative_to($relative, $_)} @PUBLIC_DEVELOPMENT) {
            push @errors, "public development interface: $path";
        }
        my $parent = @parts > 1 ? join("/", @parts[0 .. $#parts - 1]) : "";
        my $base = $parts[-1];
        if ($parent eq "lib" && $base =~ /^lib/) {
            my $ext = suffix($base);
            if ($ext eq ".a" || ($ext eq ".so" && -l $path)) {
                push @errors, "public link-time interface: $path";
            }
        }
        if ($parent eq "lib" && index($base, ".so.") >= 0) {
            my $compatible = $allow_aliases && -l $path
                && is_relative_to(realpath($path) // "", "$prefix/$PRIVATE_LIB");
            push @errors, "public runtime library: $path" unless $compatible;
        }
        if (-l $path) {
            my $link = readlink $path;
            # Targets may belong to a dependency in the installed environment.
            if (!-e $path) {
                push @errors, "broken symbolic link: $path -> $link";
            } elsif (is_relative_to($relative, $DEVELOPMENT)) {
                my $resolved = realpath($path);
                if ($link =~ m{^/} || !defined($resolved) || !is_relative_to($resolved, $prefix)) {
                    push @errors, "non-relocatable development link: $path -> $link";
                }
            }
            next;
        }
        next if grep {is_relative_to($relative, $_)} @SYSROOTS;
        unless (-f $path) {
            push @errors, "missing package file: $path";
            next;
        }
        open my $stream, "<:raw", $path or die "cannot read $path: $!";
        my $magic = "";
        read $stream, $magic, 4;
        close $stream;
        next unless $magic eq "\x7fELF";
        my $dyn = elf_dynamic($path);
        if ($check_runpath) {
            push @errors, runtime_errors(
                $path, $prefix, $dyn, $options{check_redundant_runpath},
                $options{allowed_unused_runpaths}{$relative},
            );
        }
        if (
            is_relative_to($relative, $DEVELOPMENT)
            && (grep {is_relative_to($relative, "$DEVELOPMENT/$_")}
                    ("include", "lib/pkgconfig", "lib/cmake", "share/cmake"))
            && $dyn->{dynamic}
        ) {
            push @errors, "runtime ELF in metadata directory: $path";
        }
    }
    return @errors;
}

sub main {
    my ($package, $skip_runpath, $allow_aliases, $check_redundant);
    my @unused_runpaths;
    GetOptions(
        "package=s" => \$package,
        "skip-runpath-check" => \$skip_runpath,
        "allow-seed-runtime-aliases" => \$allow_aliases,
        "check-redundant-runpath" => \$check_redundant,
        "allow-unused-runpath=s@" => \@unused_runpaths,
    ) or exit 2;
    my %allowed_unused_runpaths;
    for my $spec (@unused_runpaths) {
        my ($file, $entry) = split /=/, $spec, 2;
        unless (length($file // "") && length($entry // "") && $check_redundant) {
            print STDERR "--allow-unused-runpath expects FILE=ENTRY and --check-redundant-runpath\n";
            exit 2;
        }
        $allowed_unused_runpaths{$file}{$entry} = 1;
    }
    my ($prefix) = @ARGV;
    exit 2 unless defined $prefix;
    $prefix = realpath($prefix) // $prefix;
    my $ok = eval {
        my $files = defined $package ? [package_files($prefix, $package)] : undef;
        my @errors = check_prefix(
            $prefix, $files,
            check_runpath => !$skip_runpath,
            allow_seed_runtime_aliases => $allow_aliases,
            check_redundant_runpath => $check_redundant,
            allowed_unused_runpaths => \%allowed_unused_runpaths,
        );
        if (@errors) {
            print STDERR join("\n", @errors), "\n";
            exit 1;
        }
        1;
    };
    unless ($ok) {
        print STDERR "package audit failed: $@" if $@;
        exit 1;
    }
    my $checks = $skip_runpath ? "package layout" : "package layout and ELF RUNPATH";
    print "$checks: OK (" . ($package // "completed prefix") . ")\n";
}

main() unless caller;

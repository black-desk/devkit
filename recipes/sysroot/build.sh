#!/usr/bin/env bash
set -euxo pipefail

: "${SYSROOT_TRIPLET:?rattler-build must provide sysroot_triplet}"

# Channel compiler configuration always uses this canonical layout. During
# seed builds, retain the seed triplet as a relative compatibility alias.
SYSROOT="${PREFIX}/x86_64-pc-linux-gnu/sysroot"
mkdir -p "${SYSROOT}"

extract_rpm() {
  local archive="$1" destination="$2"
  mkdir -p "${destination}"
  rpm2cpio "${archive}" | (cd "${destination}" && cpio -idm --quiet)
}

extract_rpm glibc.rpm binary-glibc
extract_rpm glibc-devel.rpm binary-glibc-devel
extract_rpm glibc-headers.rpm binary-glibc-headers
extract_rpm kernel-headers.rpm binary-kernel-headers

cd "${SYSROOT}"
mkdir -p usr/include usr/lib64 usr/share
# glibc-devel supplies generated ABI headers such as gnu/stubs-64.h.
cp -a "${SRC_DIR}/binary-glibc-devel/usr/include/." usr/include/
# glibc-headers supplies the C and POSIX headers and their internal includes.
cp -a "${SRC_DIR}/binary-glibc-headers/usr/include/." usr/include/
# The Linux UAPI headers describe the interface to the kernel.
cp -a "${SRC_DIR}/binary-kernel-headers/usr/include/." usr/include/
# Preserve the notices for the glibc files copied below.
cp -a "${SRC_DIR}/binary-glibc/usr/share/licenses" usr/share/

# The sysroot supplies link inputs for the Rocky glibc ABI. The running
# system supplies its own loader, libraries and system tools.
runtime="${SRC_DIR}/binary-glibc/usr/lib64"
development="${SRC_DIR}/binary-glibc-devel/usr/lib64"

# The ELF interpreter is also an input referenced by the libc linker script.
cp -a "${runtime}/ld-2.28.so" usr/lib64/              # Loader implementation
cp -a "${runtime}/ld-linux-x86-64.so.2" usr/lib64/   # x86-64 ELF interpreter name

# Startup objects selected by the compiler driver for dynamic executables.
cp -a "${development}/crt1.o" usr/lib64/  # Entry point for non-PIE executables
cp -a "${development}/Scrt1.o" usr/lib64/ # Entry point for PIE executables
cp -a "${development}/gcrt1.o" usr/lib64/ # Entry point for -pg profiling
cp -a "${development}/crti.o" usr/lib64/  # Starts the .init and .fini sections
cp -a "${development}/crtn.o" usr/lib64/  # Ends the .init and .fini sections

cp -a "${runtime}/libc-2.28.so" usr/lib64/             # C and POSIX APIs
cp -a "${runtime}/libc.so.6" usr/lib64/                # libc SONAME link
cp -a "${development}/libc.so" usr/lib64/             # -lc linker script
cp -a "${development}/libc_nonshared.a" usr/lib64/    # Objects pulled in by libc.so

cp -a "${runtime}/libm-2.28.so" usr/lib64/             # Scalar math functions
cp -a "${runtime}/libm.so.6" usr/lib64/                # libm SONAME link
cp -a "${development}/libm.so" usr/lib64/             # -lm script, also selects libmvec
cp -a "${runtime}/libmvec-2.28.so" usr/lib64/          # Vector math functions
cp -a "${runtime}/libmvec.so.1" usr/lib64/             # libmvec SONAME link
cp -a "${development}/libmvec.so" usr/lib64/          # Link name for -lmvec
cp -a "${development}/libmvec_nonshared.a" usr/lib64/ # Objects pulled in by libm.so

cp -a "${runtime}/libpthread-2.28.so" usr/lib64/       # POSIX threads on glibc 2.28
cp -a "${runtime}/libpthread.so.0" usr/lib64/          # libpthread SONAME link
cp -a "${development}/libpthread.so" usr/lib64/       # Link name for -pthread

cp -a "${runtime}/libdl-2.28.so" usr/lib64/            # dlopen, dlsym and related APIs
cp -a "${runtime}/libdl.so.2" usr/lib64/               # libdl SONAME link
cp -a "${development}/libdl.so" usr/lib64/            # Link name for -ldl

cp -a "${runtime}/librt-2.28.so" usr/lib64/            # POSIX timers and message queues
cp -a "${runtime}/librt.so.1" usr/lib64/               # librt SONAME link
cp -a "${development}/librt.so" usr/lib64/            # Link name for -lrt

cp -a "${runtime}/libresolv-2.28.so" usr/lib64/        # DNS resolver APIs
cp -a "${runtime}/libresolv.so.2" usr/lib64/           # libresolv SONAME link
cp -a "${development}/libresolv.so" usr/lib64/        # Link name for -lresolv

cp -a "${runtime}/libutil-2.28.so" usr/lib64/          # Pseudoterminal APIs such as openpty
cp -a "${runtime}/libutil.so.1" usr/lib64/             # libutil SONAME link
cp -a "${development}/libutil.so" usr/lib64/          # Link name for -lutil

cp -a "${runtime}/libanl-2.28.so" usr/lib64/           # Asynchronous address lookup
cp -a "${runtime}/libanl.so.1" usr/lib64/              # libanl SONAME link
cp -a "${development}/libanl.so" usr/lib64/            # Link name for -lanl

cp -a "${runtime}/libBrokenLocale-2.28.so" usr/lib64/  # Legacy C-locale regexp behavior
cp -a "${runtime}/libBrokenLocale.so.1" usr/lib64/     # libBrokenLocale SONAME link
cp -a "${development}/libBrokenLocale.so" usr/lib64/  # Link name for -lBrokenLocale

cp -a "${runtime}/libthread_db-1.0.so" usr/lib64/      # Debugger interface for glibc threads
cp -a "${runtime}/libthread_db.so.1" usr/lib64/         # libthread_db SONAME link
cp -a "${development}/libthread_db.so" usr/lib64/      # Link name for -lthread_db

# Preserve Rocky's relative /lib64 alias for the paths in its linker scripts.
# conda-forge reverses this layout for conda-build prefix detection:
# https://github.com/conda/conda-build/issues/5853
# We use rattler-build; the native layout passed local Clang/LLD link checks.
ln -s usr/lib64 lib64

# Follow conda-forge: do not let consumers auto-detect glibc's legacy
# libnsl.so.1, which is not guaranteed to exist on modern hosts. Packages
# needing NIS should depend on a separately packaged channel libnsl instead.
# https://github.com/conda-forge/rasterio-feedstock/issues/220
rm -f usr/include/rpcsvc/yp*

# Reuse the tzdata runtime dependency instead of duplicating its database.
# From sysroot/usr/share, four parents reach PREFIX; keep the link relocatable.
ln -s ../../../../share/zoneinfo usr/share/zoneinfo

# The conda-forge seed compiler uses x86_64-conda-linux-gnu. Let it access
# the canonical sysroot through a relative alias without duplicating files.
# Later stages use the canonical triplet and need no compatibility alias.
if [[ "${SYSROOT_TRIPLET}" != x86_64-pc-linux-gnu ]]; then
  ln -s x86_64-pc-linux-gnu "${PREFIX}/${SYSROOT_TRIPLET}"
fi

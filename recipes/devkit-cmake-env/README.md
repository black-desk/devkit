# CMake build-tree RUNPATH and implicit link directories

The helper sets `CMAKE_BUILD_RPATH` to `${PREFIX}/lib/devkit/lib`. Removing that
default in `4b44fbf` exposed a loader failure during the Clang 23.1.3 build.
Ninja linked `llvm-min-tblgen` successfully, then failed to start it while
generating `AArch64TargetParserDef.inc`. Its `DT_NEEDED` included `libc++.so.1`,
but its RUNPATH only contained LLVM's `$ORIGIN`-relative build directories. The
channel's libc++ was installed in the host prefix. The same omission can load a
system copy silently, as happened with the former Expat consumer test.
[CI failure log](https://github.com/black-desk/devkit/actions/runs/53015915428/job/164158137664)

CMake's ABI probe uses `try_compile` to link a small program and parses the
verbose linker command. It records the `-L` supplied by the recipe's global
flags in `CMAKE_<LANG>_IMPLICIT_LINK_DIRECTORIES`. RUNPATH generation uses the
same list to suppress entries, even for a target linked to a shared library by
its full path. The probe inspects the resulting binary and linker output.
Runtime library resolution first happens when Ninja launches the resulting tool.
[ABI probe](https://github.com/Kitware/CMake/blob/v3.31.8/Modules/CMakeDetermineCompilerABI.cmake#L74-L103)
[Link command parser](https://github.com/Kitware/CMake/blob/v3.31.8/Modules/CMakeParseImplicitLinkInfo.cmake#L169-L178)
[RUNPATH filtering](https://github.com/Kitware/CMake/blob/v3.31.8/Source/cmOrderDirectories.cxx#L267-L297)

## Minimal Linux reproducer

Run with CMake, a C compiler and `readelf`. Each configure uses a fresh build
directory because CMake saves the result of the compiler probe.

```sh
work=$(mktemp -d)
cd "$work"
mkdir private
printf 'int answer(void) { return 42; }\n' > library.c
cc -fPIC -shared -Wl,-soname,libcmake_implicit_probe.so \
  -o private/libcmake_implicit_probe.so library.c
printf 'int answer(void); int main(void) { return answer() != 42; }\n' > main.c
cat > CMakeLists.txt <<'CMAKE'
cmake_minimum_required(VERSION 3.27)
project(implicit_runpath C)
add_executable(probe main.c)
target_link_libraries(probe PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}/private/libcmake_implicit_probe.so")
CMAKE

LDFLAGS="-L$work/private" cmake -S . -B env-flags
LDFLAGS= cmake -S . -B cache-flags "-DCMAKE_EXE_LINKER_FLAGS=-L$work/private"
LDFLAGS= cmake -S . -B target-link
LDFLAGS="-L$work/private" cmake -S . -B explicit-rpath \
  "-DCMAKE_BUILD_RPATH=$work/private"

for build in env-flags cache-flags target-link explicit-rpath; do
  cmake --build "$build"
  grep CMAKE_C_IMPLICIT_LINK_DIRECTORIES "$build"/CMakeFiles/*/CMakeCCompiler.cmake
  readelf -d "$build/probe" | grep -E 'NEEDED|RUNPATH|RPATH'
  status=0
  env -u LD_LIBRARY_PATH -u LD_PRELOAD "$build/probe" || status=$?
  printf '%s exit status: %s\n' "$build" "$status"
done
```

On CMake 3.28.3 and 3.31.8, `env-flags` and `cache-flags` list `private` as
implicit, omit it from RUNPATH, and exit 127. `target-link` generates the
RUNPATH automatically from the explicit shared library dependency.
`explicit-rpath` retains the implicit directory classification and adds the
RUNPATH explicitly. Both exit zero. `CMakeFiles/CMakeConfigureLog.yaml` records
the verbose ABI probe output.

In a separate check with Clang 23.1.3, configuring LLVM directly with `-D` flags
reproduced the failure. Dropping the host prefix `-L` let CMake infer the host
library directory from the explicit zlib and zstd dependencies of
`llvm-min-tblgen`. The tool then found libc++ in the same directory and
generated the header. This only verified the TableGen target. A target that
receives all of its private shared dependencies implicitly from the compiler
driver may still need an explicit RUNPATH.

## Upstream history and follow-up

- In 2008, CMake documented that it omits system library directories from both
  linker and runtime search paths.
  [System library directories](https://github.com/Kitware/CMake/commit/f8f5dde2eec468f8c2ccebabb9771b5f8d21f864)
- In 2009, it added compiler probing and merged the detected directories with
  the existing platform list. The stated use was mixed-language linking, where
  the compiler driving the link may need another language's libraries and search
  paths. RUNPATH generation already used the same directory list.
  [Compiler probing](https://github.com/Kitware/CMake/commit/07ea19ad1f280e7a1cb07ab2b52c0081f72251dd)
  [Mixed-language linking](https://github.com/Kitware/CMake/commit/0de8be8b49fd073d3746095e4e9ed96155a5edc1)
- In 2025, CMake fixed the same mismatch on macOS for `/usr/local/lib`. The
  compiler can search it even when the dynamic loader does not. The fix excludes
  it from the detected list so RUNPATH generation will retain it.
  [macOS fix](https://github.com/Kitware/CMake/commit/6e63080d39c04bbc1fdff12d7cb6a7a299cf08b2)

An upstream fix could keep the compiler-probed directories for linking and use
separate platform or toolchain information when deciding which runtime paths to
omit. On native glibc, `ld.so --list-diagnostics` can show built-in system
directories. A general solution needs the target loader and its cache or
configuration, which can differ from the build machine's during cross
compilation. Whether upstream considered querying the loader remains an open
question.

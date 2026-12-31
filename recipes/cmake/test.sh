#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	unset LD_LIBRARY_PATH LD_PRELOAD
	test "$(command -v cmake)" = "${PREFIX}/bin/cmake"
	bash tests/discovery.sh
	test "$("${PREFIX}/bin/cmake" --version | head -n 1)" = "cmake version ${PKG_VERSION}"
	test "$("${PREFIX}/bin/ctest" --version | head -n 1)" = "ctest version ${PKG_VERSION}"
	test "$("${PREFIX}/bin/cpack" --version | head -n 1)" = "cpack version ${PKG_VERSION}"
	test "$("${PREFIX}/bin/ccmake" --version | head -n 1)" = "ccmake version ${PKG_VERSION}"
	SYSROOT="${PREFIX}/x86_64-pc-linux-gnu/sysroot"
	test -d "${SYSROOT}"
	"${PREFIX}/bin/cmake" -S tests -B "${PWD}/build" -G "Unix Makefiles" \
		-D CMAKE_C_COMPILER="${PREFIX}/bin/clang" \
		-D CMAKE_CXX_COMPILER="${PREFIX}/bin/clang++" \
		-D CMAKE_C_FLAGS="--no-default-config --config=${PREFIX}/lib/devkit/share/devkit/clang.cfg --sysroot=${SYSROOT} -O2" \
		-D CMAKE_CXX_FLAGS="--no-default-config --config=${PREFIX}/lib/devkit/share/devkit/clang.cfg --sysroot=${SYSROOT} -O2" \
		-D CMAKE_EXE_LINKER_FLAGS="--sysroot=${SYSROOT} -Wl,-rpath,${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${SYSROOT}/lib64" \
		-D CMAKE_BUILD_TYPE=Release
	"${PREFIX}/bin/cmake" --build "${PWD}/build" --parallel "${CPU_COUNT}"
	test "$(${PWD}/build/devkit-cmake-test)" = "hello-cmake"
	"${PREFIX}/bin/ctest" --test-dir "${PWD}/build" --output-on-failure
	cmake_dependencies="$(ldd "${PREFIX}/bin/cmake")"
	echo "$cmake_dependencies" | grep -F 'libssl.so.3 =>' | grep -F "${PREFIX}/"
	echo "$cmake_dependencies" | grep -F 'libcrypto.so.3 =>' | grep -F "${PREFIX}/"
	echo "$cmake_dependencies" | grep -F 'libc++.so.1 =>' | grep -F "${PREFIX}/"
	for soname in libcurl.so libarchive.so libjsoncpp.so libcppdap.so libexpat.so libuv.so librhash.so; do
		echo "$cmake_dependencies" | grep -F "$soname" | grep -F "${PREFIX}/"
	done
	ldd "${PREFIX}/bin/ccmake" | grep -F 'libncurses.so' | grep -F "${PREFIX}/"
	! echo "$cmake_dependencies" | grep -F 'libstdc++'
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac

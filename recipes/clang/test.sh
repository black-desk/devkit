#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
driver)
	unset LD_LIBRARY_PATH LD_PRELOAD
	readelf -d "${PREFIX}/bin/clang" | grep -F '(RUNPATH)'
	clang --version
	ld.lld --version
	llvm-ar --version
	test "$("${PREFIX}/lib/devkit/libexec/llvm/bin/llvm-config" --includedir)" = "${PREFIX}/lib/devkit/include"
	test "$("${PREFIX}/lib/devkit/libexec/llvm/bin/llvm-config" --libdir)" = "${PREFIX}/lib/devkit/lib"
	test "$("${PREFIX}/lib/devkit/libexec/llvm/bin/llvm-config" --cmakedir)" = "${PREFIX}/lib/devkit/lib/cmake/llvm"
	;;
compiler-rt)
	unset LD_LIBRARY_PATH LD_PRELOAD
	"${PREFIX}/bin/clang++" --no-default-config \
		--config="${PREFIX}/lib/devkit/share/devkit/clang.cfg" --unwindlib=none -O2 -fPIC \
		-fsanitize=address,undefined tests/runtime.cpp -lgcc_s \
		"-Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib" -o runtime-probe
	"${PREFIX}/bin/clang" --no-default-config \
		--config="${PREFIX}/lib/devkit/share/devkit/clang.cfg" --unwindlib=none -O2 -fPIC \
		-fsanitize=address tests/asan-error.c -lgcc_s \
		"-Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib" -o asan-error-probe
	"${PREFIX}/bin/clang" --no-default-config \
		--config="${PREFIX}/lib/devkit/share/devkit/clang.cfg" --unwindlib=none -O2 -fPIC \
		-stdlib=libc++ -fsanitize=fuzzer tests/fuzzer.c -lgcc_s \
		"-Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib" -o fuzzer-probe
	"${PREFIX}/bin/clang++" --no-default-config \
		--config="${PREFIX}/lib/devkit/share/devkit/clang.cfg" --unwindlib=none -O2 -fPIC \
		-fprofile-instr-generate -fcoverage-mapping tests/runtime.cpp -lgcc_s \
		"-Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib" -o profile-probe
	"${PREFIX}/bin/clang" --no-default-config \
		--config="${PREFIX}/lib/devkit/share/devkit/clang.cfg" --unwindlib=none -O2 -fPIC \
		-stdlib=libc++ -fxray-instrument tests/xray.c -lgcc_s \
		"-Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib" -o xray-probe
	./runtime-probe
	if ./asan-error-probe >asan.log 2>&1; then exit 1; fi
	grep -F 'AddressSanitizer' asan.log
	grep -F 'heap-buffer-overflow' asan.log
	./fuzzer-probe -runs=10
	LLVM_PROFILE_FILE="$PWD/default.profraw" ./profile-probe
	test -s default.profraw
	./xray-probe
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac

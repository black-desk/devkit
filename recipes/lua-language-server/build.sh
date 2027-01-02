#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

export DEVKIT_LUA_CC="${CC}"
export DEVKIT_LUA_FLAGS="${CPPFLAGS}"
# Luamake's bootstrap and generated Ninja rules otherwise hardcode GNU runtime
# linkage. Patch only that toolchain integration, retaining all LuaLS features.
python3 "${RECIPE_DIR}/prepare.py"
# Limit concurrency in both the bootstrap and the LuaLS build.
(
	cd 3rd/luamake
	ninja -f compile/ninja/linux.ninja -j "2" notest
)
# Use Luamake's notest targets for the packaged binaries. The recipe smoke
# test invokes the installed language server separately.
# The build-tree luamake loads the build toolchain's libc++, libc++abi and libgcc_s.
LD_LIBRARY_PATH="${BUILD_PREFIX}/lib/devkit/lib" \
	3rd/luamake/luamake -compiler clang -cc "${DEVKIT_LUA_CC} ${DEVKIT_LUA_FLAGS}" \
	-ar "${AR}" \
	-ldflags " ${LDFLAGS}" \
	rebuild -notest -j "2"
install_root="${DEVKIT_INSTALL_PREFIX}/lib/devkit/libexec/lua-language-server"
mkdir -p "${install_root}/bin" "${DEVKIT_INSTALL_PREFIX}/bin"
install -m 0755 bin/lua-language-server "${install_root}/bin/"
install -m 0644 bin/main.lua "${install_root}/bin/"
install -m 0644 main.lua debugger.lua changelog.md "${install_root}/"
cp -a locale meta script "${install_root}/"
# Relative executable link preserves upstream's executable-relative Lua lookup.
ln -s ../lib/devkit/libexec/lua-language-server/bin/lua-language-server "${DEVKIT_INSTALL_PREFIX}/bin/lua-language-server"
# The real executable is three levels below the private lib directory.
# shellcheck disable=SC2016
patchelf --set-rpath '$ORIGIN/../../../lib' "${install_root}/bin/lua-language-server"
devkit_finish_install

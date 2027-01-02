#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

export CPPFLAGS=""
export LDFLAGS="-L${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${PREFIX}/lib/devkit/lib"

# Both the host-side code generators and the target build need the channel
# sysroot flags even when LuaJIT replaces CFLAGS. The define selects the LLVM
# unwind conventions in the recipe's LuaJIT patch.
cat >"${SRC_DIR}/devkit-cc" <<DRIVER
#!/usr/bin/env bash
exec "${CC}" ${CFLAGS} -D_GNU_SOURCE -DDEVKIT_LLVM_UNWIND "\$@"
DRIVER
chmod +x "${SRC_DIR}/devkit-cc"
args=(CC="${SRC_DIR}/devkit-cc" HOST_CC="${SRC_DIR}/devkit-cc"
	"TARGET_AR=${AR} rcus" PREFIX="${PREFIX}" MULTILIB=lib/devkit/lib
	INSTALL_INC="${PREFIX}/lib/devkit/include/luajit-2.1.1774638290"
	INSTALL_SHARE_="${PREFIX}/lib/devkit/share"
	INSTALL_LJLIBD="${PREFIX}/lib/devkit/share/luajit-2.1"
	BUILDMODE=dynamic TARGET_DYNXLDOPTS=
	LDFLAGS="${LDFLAGS}"
)
make -j"${CPU_COUNT}" "${args[@]}"
make DESTDIR="${DEVKIT_DESTDIR}" install "${args[@]}"
# Advertise the same module installation directories used by the loader.
python3 - <<'PC'
import os
from pathlib import Path
p = Path(os.environ["DEVKIT_INSTALL_PREFIX"]) / "lib/devkit/lib/pkgconfig/luajit.pc"
p.write_text(p.read_text().replace("INSTALL_LMOD=${prefix}/share/", "INSTALL_LMOD=${prefix}/lib/devkit/share/"))
PC
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install

# PREFIX stays the configured install prefix and the dependency environment.
# Install using DESTDIR or write directly into DEVKIT_INSTALL_PREFIX.
devkit_start_install() {
  : "${PREFIX:?rattler-build must provide PREFIX}"
  DEVKIT_DESTDIR="${BUILD_DIR:?}/devkit-install"
  DEVKIT_INSTALL_PREFIX="${DEVKIT_DESTDIR}${PREFIX}"
  export DEVKIT_DESTDIR DEVKIT_INSTALL_PREFIX
  # debug run can execute the build again in the same workspace.
  rm -rf -- "${DEVKIT_DESTDIR}"
  mkdir -p -- "${DEVKIT_INSTALL_PREFIX}"
}

# Transfer the completed tree after the recipe finishes using dependencies.
# Rattler-Build reads explicit paths from PREFIX, including paths an older
# package also owns. Removing destination files preserves their old inodes.
devkit_finish_install() (
  set -e
  # Many imported toolchains contain thousands of files.
  set +x
  cd -- "${DEVKIT_INSTALL_PREFIX:?}"
  shopt -s dotglob globstar nullglob
  local file
  local -a files=()
  for file in **; do
    if [[ -f "${file}" || -L "${file}" ]]; then
      files+=("${file}")
    fi
  done
  if ((${#files[@]} == 0)); then
    printf 'No files installed into %s\n' "${DEVKIT_INSTALL_PREFIX}" >&2
    return 1
  fi
  : "${RATTLER_BUILD_PACKAGE_FILES:?}"
  # Copy the entries rather than the staging root, whose mode is unrelated to PREFIX.
  cp -a --remove-destination -- * "${PREFIX:?}/"
  printf '%s\n' "${files[@]}" >"${RATTLER_BUILD_PACKAGE_FILES}"
)

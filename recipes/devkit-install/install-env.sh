# During bootstrap, PREFIX can contain an older build of the package being
# rebuilt. Stage the new files so installation and post-install edits leave the
# dependency environment usable until the recipe finishes. Configure with
# PREFIX so generated metadata records the final install paths.
devkit_start_install() {
  : "${PREFIX:?rattler-build must provide PREFIX}"
  DEVKIT_DESTDIR="${BUILD_DIR:?}/devkit-install"
  DEVKIT_INSTALL_PREFIX="${DEVKIT_DESTDIR}${PREFIX}"
  export DEVKIT_DESTDIR DEVKIT_INSTALL_PREFIX
  # debug run can execute the build again in the same workspace.
  rm -rf -- "${DEVKIT_DESTDIR}"
  mkdir -p -- "${DEVKIT_INSTALL_PREFIX}"
}

# Rattler-Build collects files from PREFIX and normally skips paths owned by
# installed dependencies. List the staged files explicitly so it includes the
# new copy of each path that the older build also owns.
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
  # Preserve modes and links in the staged tree. Unlink old destination files
  # before copying to avoid ETXTBSY for running executables and preserve the
  # contents of package-cache hard links. Copy the entries to keep PREFIX's mode.
  cp -a --remove-destination -- * "${PREFIX:?}/"
  printf '%s\n' "${files[@]}" >"${RATTLER_BUILD_PACKAGE_FILES}"
)

# Discovery and dependency choices

CMake must keep host package discovery as its default even when installed beside
channel libraries. Its Unix platform module infers a system prefix from
`CMAKE_ROOT`; moving CMake's own modules below `lib/devkit` would expose that
private prefix to implicit searches. Keep those modules under public `share`;
other resources can follow the private installation policy. Hiding development
interfaces avoids patching CMake's package-search implementation. Recipes opt in
explicitly and pass versioned include paths when Find modules cannot infer them.

External channel libraries make CMake's build/runtime dependency closure visible
to the package graph and independently rebuildable. Feature assertions prevent
missing dependencies from silently dropping the curses frontend, debugger or
archive backends. Dependency discovery stays within the selected host prefix and
sysroot rather than falling back to the build machine.

CMake's own build defaults to using install RPATH in the build tree.
`CMAKE_BUILD_WITH_INSTALL_RPATH=OFF` lets the build use its own RUNPATH. CMake
detects the channel library directory as an implicit compiler search path and
omits it from the generated RUNPATH. `CMAKE_BUILD_RPATH` adds that directory so
the upstream tests can run the newly built `cmake` and `ctest` with their
channel libraries. `devkit-finalize-elf` sets the relative RUNPATH after
installation.

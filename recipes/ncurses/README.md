# Host terminfo compatibility

Mixed-case terminfo installation uses letter subdirectories such as `x/xterm`
rather than hexadecimal directories such as `78/xterm`. This matches Linux host
databases and lets `TERMINFO` select host entries such as `xterm-ghostty` while
retaining the packaged database. The recipe's installed test compiles and reads
a separate host-style database to cover this interface.

# Deterministic archives

`CF_AR_FLAGS` probes `-curvU` first, and the `U` keeps the real member
timestamps in the static libraries, so they differed from build to build. The
recipe presets `ARFLAGS=-curv`, which configure keeps because it names one of
the probed choices; `llvm-ar` then writes zero timestamps. See the maintenance
plan for the audit that found it.

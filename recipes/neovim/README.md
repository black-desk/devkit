# LuaJIT source choice

The editor uses the LuaJIT revision selected by its own upstream dependency
manifest, while the inspected
[conda-forge editor recipe](https://github.com/conda-forge/nvim-feedstock/tree/c375289764e0a517c3064911e24ca3a8c3396a72/recipe)
uses OpenResty's fork. Following the editor's pinned source keeps its dependency
choice explicit; compatibility with fork-specific behavior remains unverified.
The conda-forge `neovim` feedstock names its Python client; the editor
comparison must use the `nvim` feedstock.

# Reproducible code generation

LuaJIT randomizes its string hash seed per process, so `pairs()` over
string-keyed tables yields a different order in every generator run. Upstream
fixed some generators with `vim.spairs` and documents `LUA_GEN_PRG` with a
fixed-seed LuaJIT as a workaround; see the maintenance plan for why that
workaround was rejected here. `patches/reproducible-generators.patch` makes
hashy sort its input and makes the generator preload encode msgpack maps with
sorted keys, and the recipe builds with `COMPILE_LUA=OFF` so the embedded Lua
modules are source text rather than `string.dump()` bytecode, whose constant
order follows the hash. The patch is meant to go upstream; drop it once a
release contains the fix.

# Packaging guidelines

- Write single-use values directly in the recipe. Reserve `context` for values
  used in multiple places.
- Fetch pinned sources from upstream. Vendor upstream source files only when
  necessary.
- Use `install` with an explicit mode when installing files directly.

# Kivy lists

A small Kivy app to try lists in PySpirv shaders. `pyspirv_builder`,
PySpirv's build backend, compiles them to OpenGL ES 2 (GLSL ES 1.00, what
Kivy draws with) whenever the app is built. The `pyspirv` it builds with is
this repository's.

| shader | the list in it | in OpenGL ES 2 |
|---|---|---|
| `shaders/swatches.py` | `PALETTE: list[float3]`, a module constant, read by an index computed for each pixel; a local `list[float]` written by one | a local array, the index a `for` loop over its elements |
| `shaders/lamps.py` | `list[Lamp]`, `Lamp` a class: a module constant, a local one changed by an index, and a function that takes either | an array of a `struct` |
| `shaders/rects.py` | `rects: list[Rect]`, which the app fills: the vertex stage reads `rects[instance_index]` | a vertex attribute for each field of `Rect`, with the field's name |

```sh
cd Examples/kivy_lists
uv sync                   # compiles shaders/*.glsl beside the .py files
uv run kivy-lists
```

`RectsView` in `src/kivy_lists/app.py` is the app's side of `rects`: a list
of `Rect`s, written into a `Mesh` whose format has the shader's `corner` and
then `center`, `size` and `tint`, the fields of the class. OpenGL ES 2 has no
buffer to hand a list over in, so every corner of a rectangle carries that
rectangle's fields. The same `rects.py` compiles to SPIR-V, where the list
is a storage buffer and the draw is instanced.

That element is all OpenGL ES 2 reads of a list the app fills. Another
index, `len(rects)`, or such a list in a fragment stage stop the build at
their lines.

## Compiled again when something changed

uv builds a project again, which is when its shaders are compiled, only
when its `pyproject.toml` changed. `[tool.uv] cache-keys` in this one adds
the shaders and the compiler, so `uv sync` and `uv run` compile again after

- a shader was edited, and
- the compiler was built again: `uv run scripts/build_wasm.py --only swift`
  at the repository root, after a change to PySpirv itself.

`uv sync --reinstall-package kivy-lists` compiles them whatever changed.

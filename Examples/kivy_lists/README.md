# Kivy lists

A Kivy app that hands a list to a PySpirv shader. The shader takes
`rects: list[Rect]`. The Kivy code makes that list and changes it.

The shader, `src/kivy_lists/shaders/rects.py`:

```py
class Rect:
    position: float2
    size: float2
    color: float4

def vertex(corner: float2, instance_index: int, rects: list[Rect]) -> Corner:
    rect = rects[instance_index]
    spot = rect.position + corner * rect.size
    return Corner(float4(spot, 0.0, 1.0), color=rect.color)
```

The Kivy code, `src/kivy_lists/app.py`:

```py
view = RectsView(rects=[
    Rect(position=(40, 60), size=(70, 70), color=(1.0, 0.25, 0.25, 1.0)),
    ...
])
view.rects.append(Rect(...))        # a touch adds one
```

`Rect` there is a dataclass with the fields of the shader's class.

```sh
cd Examples/kivy_lists
uv sync                   # compiles shaders/rects.glsl beside rects.py
uv run kivy-lists         # touch or drag in the window to add to the list
```

`pyspirv_builder`, PySpirv's build backend, compiles the shader to OpenGL
ES 2 (GLSL ES 1.00, what Kivy draws with) whenever the app is built. The
`pyspirv` it builds with is this repository's.

## How the list gets to the shader

OpenGL ES 2 has no buffer to put a list in. There `rects[instance_index]` is
the `Rect` of the rectangle being drawn, read from a vertex attribute for
each field, which has the field's name:

```glsl
attribute vec2 corner;
attribute vec2 position;
attribute vec2 size;
attribute vec4 color;
```

`RectsView.on_rects` writes the list into a `Mesh` with those four in its
format: every corner of a rectangle carries its `corner` and the fields of
its `Rect`. Kivy calls it whenever `rects` is set or changed in place.

The same `rects.py` compiles to SPIR-V, where the list is a storage buffer
and the draw is instanced.

## What OpenGL ES 2 cannot read of such a list

- Only `vertex` takes the list, and it reads only `rects[instance_index]`.
  Another index, `len(rects)` and the list handed to a function stop the
  build at their lines.
- A list that a fragment stage takes, or the `main` of a fragment or compute
  target, stops the build: there is no attribute to read it from.
- Each field is a float or a vector of them.

## Compiled again when something changed

uv builds a project again, which is when its shader is compiled, only when
its `pyproject.toml` changed. `[tool.uv] cache-keys` in this one adds the
shader and the compiler, so `uv sync` and `uv run` compile again after

- the shader was edited, and
- the compiler was built again: `uv run scripts/build_wasm.py --only swift`
  at the repository root, after a change to PySpirv itself.

`uv sync --reinstall-package kivy-lists` compiles it whatever changed.

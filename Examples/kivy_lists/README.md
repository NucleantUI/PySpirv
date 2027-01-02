# Kivy lists

A Kivy app that hands lists to PySpirv shaders. Each shader takes one list.
The Kivy code makes the lists and changes them, every frame.

| shader | the list it takes | what the Kivy code does with it |
|---|---|---|
| `shaders/swatches.py` | `swatches: list[Swatch]`, a palette | lights one swatch at a time, by that element's `level` |
| `shaders/lamps.py` | `lamps: list[Lamp]`, each a glow the fragment stage draws | moves one lamp at a time around its place |
| `shaders/rects.py` | `rects: list[Rect]`, a grid of rectangles | resizes each in its turn, and appends one where the grid is touched |

A shader, `src/kivy_lists/shaders/rects.py`:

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
@dataclass
class Rect:                         # the fields of the shader's class
    position: tuple[float, float]
    size: tuple[float, float]
    color: tuple[float, float, float, float]

view = ListView("rects.glsl", Rect)
view.items = [Rect(position=(40, 60), size=(70, 70), color=(1.0, 0.25, 0.25, 1.0)), ...]
```

```sh
cd Examples/kivy_lists
uv sync                   # compiles shaders/*.glsl beside the .py files
uv run kivy-lists         # touch or drag in the grid to add to its list
```

`pyspirv_builder`, PySpirv's build backend, compiles the shaders to OpenGL
ES 2 (GLSL ES 1.00, what Kivy draws with) whenever the app is built. The
`pyspirv` it builds with is this repository's.

## How a list gets to its shader

OpenGL ES 2 has no buffer to put a list in. There `rects[instance_index]` is
the `Rect` of the rectangle being drawn, read from a vertex attribute for
each field, which has the field's name:

```glsl
attribute vec2 corner;
attribute vec2 position;
attribute vec2 size;
attribute vec4 color;
```

`ListView` is the Kivy side of that, for any of the three lists:

- `vertex_format(Rect)` is the format of its `Mesh`: the shader's `corner`,
  then an attribute for each field of the dataclass, under the field's name.
- `ListView.on_items` writes the list into that mesh. Every corner of a
  rectangle carries its `corner` and the fields of its element. Kivy calls
  it whenever `items` is set to another list or changed in place.

What the fragment stage needs of an element, the vertex stage passes on:
`lamps.py` hands its fragment stage the lamp's `tint` and where in the glow
the pixel is.

The same shaders compile to SPIR-V, where each list is a storage buffer and
the draw is instanced.

## What OpenGL ES 2 cannot read of such a list

- Only `vertex` takes the list, and it reads only `rects[instance_index]`.
  Another index, `len(rects)` and the list handed to a function stop the
  build at their lines.
- A list that a fragment stage takes, or the `main` of a fragment or compute
  target, stops the build: there is no attribute to read it from. That is
  why each lamp is a rectangle of its own here, and not a loop over the
  lamps for every pixel.
- Each field is a float or a vector of them.

## Compiled again when something changed

uv builds a project again, which is when its shaders are compiled, only
when its `pyproject.toml` changed. `[tool.uv] cache-keys` in this one adds
the shaders and the compiler, so `uv sync` and `uv run` compile again after

- a shader was edited, and
- the compiler was built again: `uv run scripts/build_wasm.py --only swift`
  at the repository root, after a change to PySpirv itself.

`uv sync --reinstall-package kivy-lists` compiles them whatever changed.

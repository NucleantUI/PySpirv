# Standard library

[pyspirv-stdlib](https://github.com/NucleantUI/pyspirv-stdlib) is a library
of shader functions written in PySpirv: curves, colours, shapes, distance
fields, patterns, noise, light, materials, and helpers for the vertex stage. It installs under
`pyspirv` as `pyspirv.stdlib` and imports like any other module (see the
[imports tutorial](../tutorials/imports.md)). Only the functions a shader uses
are compiled into it.

```pyspirv height="260"
from pyspirv import *
from pyspirv.stdlib.fragment.noise import fbm
from pyspirv.stdlib.fragment.color import palette
from pyspirv.stdlib.fragment.coords import centered
import pyspirv.stdlib.fragment.sdf as sdf


def main(uv: float2, time: float, resolution: float2) -> float4:
    p = centered(uv, resolution)
    n = fbm(p * 3.0 + time * 0.15, 5)
    color = palette(n + time * 0.05, float3(0.5), float3(0.5), float3(1.0), float3(0.0, 0.15, 0.3))
    d = sdf.op_smooth_union(sdf.sd_circle(p - float2(0.3 * sin(time), 0.0), 0.25),
                            sdf.sd_box(p + float2(0.3 * sin(time), 0.0), float2(0.2)), 0.15)
    return float4(mix(color * 0.35, color, 1.0 - smoothstep(0.0, 0.01, d)), 1.0)
```

## Install

```toml title="pyproject.toml"
[project]
dependencies = ["pyspirv", "pyspirv-stdlib"]

[tool.uv.sources]
pyspirv = { git = "https://github.com/NucleantUI/PySpirv" }
pyspirv-stdlib = { git = "https://github.com/NucleantUI/pyspirv-stdlib", branch = "master" }
```

`uv sync` puts it in the project's `.venv` as `pyspirv/stdlib/`, next to the
`pyspirv` stubs, where the compiler and the editor find it. Install both
packages the usual way, not editable: two editable packages under one
`pyspirv` hide each other from the editor.

## Two levels

| Import | What is in it |
|---|---|
| [`pyspirv.stdlib.fragment.shaping`, `.easing`](shaping.md) | curves that bend a 0..1 value, and animation easing |
| [`pyspirv.stdlib.fragment.color`, `.blend`](color.md) | HSB, YUV, palettes, sRGB; layer blend modes |
| [`pyspirv.stdlib.fragment.shapes`, `.sdf`](shapes.md) | shapes as masks, and 2D signed distance functions |
| [`pyspirv.stdlib.fragment.light`](light.md) | glows from any shape, neon, LEDs and LED rings, shading, soft shadows, tone mapping |
| [`pyspirv.stdlib.fragment.surface`, `.material`](materials.md) | physically based shading; plastic, rubber, metals, stone, wood, leather, fabric, glass, water, ice |
| [`pyspirv.stdlib.fragment.coords`, `.matrix`, `.pattern`](patterns.md) | centering and polar coordinates, 2D rotation, tiling |
| [`pyspirv.stdlib.fragment.random`, `.noise`, `.cellular`](noise.md) | hashes, value / gradient / simplex noise, fBm, Voronoi |
| [`pyspirv.stdlib.vertex.*`](vertex.md) | 4x4 transforms, quads from `vertex_index`, deformations |

[Knobs, encoders & sliders](encoders-sliders.md) puts the shapes, materials
and lights together: value rings, textured knobs, and flat encoders and
sliders lit with neon.

Functions take their arguments in shader space: `uv` runs 0..1 with y up,
and the shapes and distance functions work around the origin (move the point
to place them: `sd_circle(p - center, r)`).

## Credits

Every module names its sources in its docstring, and the library's
[CREDITS.md](https://github.com/NucleantUI/pyspirv-stdlib/blob/master/CREDITS.md)
collects them: The Book of Shaders by Patricio Gonzalez Vivo and Jen Lowe,
whose chapters the `fragment` modules follow; Inigo Quilez's shaping
functions, distance functions and palettes; simplex noise by Ian McEwan
(Ashima Arts) and Stefan Gustavson; Dave Hoskins' hashes; Golan Levin's
shaping functions; Robert Penner's easing equations; the W3C blend modes;
Steven Worley's cellular noise.

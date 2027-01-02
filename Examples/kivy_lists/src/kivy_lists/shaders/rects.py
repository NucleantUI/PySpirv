"""A list the app fills: `rects: list[Rect]`, a `Rect` for each rectangle
drawn. In SPIR-V it is a storage buffer. In OpenGL ES 2 the vertex stage
reads the `Rect` it is drawing from vertex attributes with the names of the
fields, which the app's mesh holds (`RectsView` in `app.py`)."""

from pyspirv import *


class Rect:
    center: float2
    size: float2
    tint: float4


class Corner:
    position: float4
    color: float4


def vertex(corner: float2, instance_index: int, rects: list[Rect]) -> Corner:
    rect = rects[instance_index]
    return Corner(float4(rect.center + corner * rect.size, 0.0, 1.0), color=rect.tint)


def fragment(color: float4) -> float4:
    return color

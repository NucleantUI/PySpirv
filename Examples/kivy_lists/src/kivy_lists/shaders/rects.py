"""A list that the Kivy code fills: `rects: list[Rect]`, a `Rect` for each
rectangle drawn. `app.py` keeps the list and hands it over.

In SPIR-V the list is a storage buffer and the draw is instanced. OpenGL
ES 2 has neither, so there `vertex` gets the `Rect` it is drawing from
vertex attributes with the names of the fields: `position`, `size` and
`color`."""

from pyspirv import *


class Rect:
    position: float2    # the lower left corner, in window pixels
    size: float2
    color: float4


class Corner:
    position: float4
    color: float4


def vertex(corner: float2, instance_index: int, rects: list[Rect]) -> Corner:
    rect = rects[instance_index]
    spot = rect.position + corner * rect.size
    return Corner(float4(spot, 0.0, 1.0), color=rect.color)


def fragment(color: float4) -> float4:
    return color

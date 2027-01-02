"""A palette that the Kivy code holds: `swatches: list[Swatch]`. The Kivy
code lights one swatch at a time, by changing that element's `level`."""

from pyspirv import *


class Swatch:
    position: float2    # the lower left corner, in window pixels
    size: float2
    color: float3
    level: float        # how lit it is, 0 to 1


class Corner:
    position: float4
    color: float3


def vertex(corner: float2, instance_index: int, swatches: list[Swatch]) -> Corner:
    swatch = swatches[instance_index]
    spot = swatch.position + corner * swatch.size
    return Corner(float4(spot, 0.0, 1.0), color=swatch.color * swatch.level)


def fragment(color: float3) -> float4:
    return float4(color, 1.0)

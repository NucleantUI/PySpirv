"""A `list[Lamp]`, `Lamp` a class: one a module constant holds, a local one
changed by an index, and a function that takes either."""

from pyspirv import *


class Lamp:
    at: float2
    tint: float3


LAMPS: list[Lamp] = [
    Lamp(float2(0.25, 0.30), float3(1.00, 0.35, 0.20)),
    Lamp(float2(0.75, 0.30), float3(0.20, 0.90, 0.40)),
    Lamp(float2(0.50, 0.75), float3(0.25, 0.45, 1.00)),
]


def glow(lamps: list[Lamp], p: float2) -> float3:
    total = float3(0.0)
    for i in range(len(lamps)):
        total += lamps[i].tint * 0.03 / max(length(p - lamps[i].at), 0.001)
    return total


def main(uv: float2, time: float) -> float4:
    lamps: list[Lamp] = [LAMPS[0], LAMPS[1], LAMPS[2]]
    # One lamp at a time circles its place.
    k = int(time) % 3
    lamps[k].at += 0.08 * float2(cos(time * 6.28), sin(time * 6.28))
    return float4(glow(lamps, uv), 1.0)

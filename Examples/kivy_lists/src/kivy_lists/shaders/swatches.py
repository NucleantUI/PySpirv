"""A `list[float3]` a module constant holds, read by an index computed for
each pixel, and a local `list[float]` written by one."""

from pyspirv import *

PALETTE: list[float3] = [
    float3(0.90, 0.20, 0.30),
    float3(0.95, 0.60, 0.15),
    float3(0.95, 0.85, 0.25),
    float3(0.25, 0.75, 0.45),
    float3(0.20, 0.50, 0.95),
    float3(0.55, 0.30, 0.85),
]


def main(uv: float2, time: float) -> float4:
    k = int(uv.x * 6.0)
    # The swatch the clock points at is lit, the others dimmed.
    levels: list[float] = [0.35] * 6
    levels[int(time) % 6] = 1.0
    return float4(PALETTE[k] * levels[k], 1.0)

"""Lamps that the Kivy code places and moves: `lamps: list[Lamp]`. The
vertex stage reads the lamp it is drawing and passes on what the fragment
stage needs of it, which then draws that lamp's glow."""

from pyspirv import *


class Lamp:
    at: float2          # its place, in window pixels
    reach: float        # how far its glow goes
    tint: float3


class Glow:
    position: float4
    offset: float2      # from the lamp, in reaches
    tint: float3


def vertex(corner: float2, instance_index: int, lamps: list[Lamp]) -> Glow:
    lamp = lamps[instance_index]
    offset = corner * 2.0 - 1.0
    return Glow(float4(lamp.at + offset * lamp.reach, 0.0, 1.0), offset=offset, tint=lamp.tint)


def fragment(offset: float2, tint: float3) -> float4:
    # Bright at the lamp, gone at its reach. The alpha lays the glow over
    # what is behind it; where the glow is more than that can show, it
    # whitens the lamp instead.
    glow = 0.2 / max(length(offset), 0.001) - 0.2
    return float4(tint * max(glow, 1.0), glow)

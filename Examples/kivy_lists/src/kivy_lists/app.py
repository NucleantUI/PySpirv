"""Lists that Kivy code hands to shaders.

Each shader in `shaders/` takes one list: `swatches: list[Swatch]`,
`lamps: list[Lamp]`, `rects: list[Rect]`. The lists are made here, every
frame, out of the dataclasses below, which have the fields of the shaders'
classes. `ListView.items` is where a list is handed to its shader.
"""

from __future__ import annotations

import colorsys
import math
from dataclasses import dataclass, fields
from importlib.resources import files
from typing import get_args, get_type_hints

from kivy.app import App
from kivy.base import EventLoop
from kivy.clock import Clock
from kivy.graphics import Mesh, RenderContext
from kivy.metrics import dp
from kivy.properties import ListProperty
from kivy.uix.boxlayout import BoxLayout
from kivy.uix.widget import Widget


@dataclass
class Swatch:
    """An element of `swatches.py`'s `swatches: list[Swatch]`."""

    position: tuple[float, float]
    size: tuple[float, float]
    color: tuple[float, float, float]
    level: float


@dataclass
class Lamp:
    """An element of `lamps.py`'s `lamps: list[Lamp]`."""

    at: tuple[float, float]
    reach: float
    tint: tuple[float, float, float]


@dataclass
class Rect:
    """An element of `rects.py`'s `rects: list[Rect]`."""

    position: tuple[float, float]
    size: tuple[float, float]
    color: tuple[float, float, float, float]


# The hand-over


def vertex_format(element: type) -> list[tuple[bytes, int, str]]:
    """The format of a mesh that holds a list of `element`s: the shader's
    `corner`, then a vertex attribute for each field, under the field's name."""
    return [(b"corner", 2, "float")] + [
        (name.encode(), len(get_args(hint)) or 1, "float") for name, hint in get_type_hints(element).items()
    ]


class ListView(Widget):
    """Draws `items` with a shader that takes them as a `list[element]`."""

    #: The shader's list. Set it, or change it in place.
    items = ListProperty()

    CORNERS = ((0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0))

    def __init__(self, shader: str, element: type, **kwargs):
        # The shader and the mesh below need the window's OpenGL context.
        # `Widget.__init__` makes the window, but that comes after them.
        EventLoop.ensure_window()
        self.canvas = RenderContext(use_parent_projection=True, use_parent_modelview=True)
        # Kept here: a Kivy mesh reads its attributes' names from the format
        # it was given without holding on to them.
        self.format = vertex_format(element)
        with self.canvas:
            self.mesh = Mesh(fmt=self.format, mode="triangles")
        program = self.canvas.shader
        program.source = str(files("kivy_lists") / "shaders" / shader)
        if not program.success:
            raise RuntimeError(f"Kivy could not compile {shader}; see the log above")
        super().__init__(**kwargs)

    def on_items(self, _view, items: list) -> None:
        """Hands the list to the shader, whenever it was set or changed.

        OpenGL ES 2 has no buffer to put a list in. Each element goes to the
        four corners of its rectangle instead, its fields as vertex
        attributes with the fields' names.
        """
        vertices: list[float] = []
        indices: list[int] = []
        for k, item in enumerate(items):
            values: list[float] = []
            for field in fields(item):
                value = getattr(item, field.name)
                values += value if isinstance(value, tuple) else [value]
            for corner in self.CORNERS:
                vertices += [*corner, *values]
            indices += [4 * k, 4 * k + 1, 4 * k + 2, 4 * k, 4 * k + 2, 4 * k + 3]
        self.mesh.vertices = vertices
        self.mesh.indices = indices


# The lists

PALETTE = [
    (0.90, 0.20, 0.30),
    (0.95, 0.60, 0.15),
    (0.95, 0.85, 0.25),
    (0.25, 0.75, 0.45),
    (0.20, 0.50, 0.95),
    (0.55, 0.30, 0.85),
]


def swatches(box: Widget, time: float) -> list[Swatch]:
    """The palette side by side in `box`. The swatch the clock points at is lit."""
    width = box.width / len(PALETTE)
    lit = int(time) % len(PALETTE)
    return [
        Swatch(
            position=(box.x + k * width, box.y),
            size=(width, box.height),
            color=color,
            level=1.0 if k == lit else 0.35,
        )
        for k, color in enumerate(PALETTE)
    ]


def lamps(box: Widget, time: float) -> list[Lamp]:
    """Three lamps in `box`. One at a time circles its place."""
    tints = [(1.00, 0.35, 0.20), (0.20, 0.90, 0.40), (0.25, 0.45, 1.00)]
    moving = int(time) % len(tints)
    result = []
    for k, tint in enumerate(tints):
        x = box.x + box.width * (k + 1) / (len(tints) + 1)
        y = box.center_y
        if k == moving:
            x += box.height * 0.08 * math.cos(time * math.tau)
            y += box.height * 0.08 * math.sin(time * math.tau)
        result.append(Lamp(at=(x, y), reach=box.height * 0.4, tint=tint))
    return result


def rects(box: Widget, time: float) -> list[Rect]:
    """A grid of rectangles in `box`, each swelling in its turn."""
    columns, rows = 12, 3
    width, height = box.width / columns, box.height / rows
    result = []
    for k in range(columns * rows):
        swell = 0.55 + 0.35 * math.sin(time * 2.0 + k * 0.5)
        size = (width * swell, height * swell)
        center_x = box.x + (k % columns + 0.5) * width
        center_y = box.y + (k // columns + 0.5) * height
        result.append(Rect(
            position=(center_x - size[0] / 2, center_y - size[1] / 2),
            size=size,
            color=(*colorsys.hsv_to_rgb(k / (columns * rows), 0.75, 1.0), 1.0),
        ))
    return result


class ListsApp(App):
    title = "Lists from Kivy code"

    def build(self):
        self.swatches = ListView("swatches.glsl", Swatch, size_hint_y=0.4)
        self.lamps = ListView("lamps.glsl", Lamp)
        self.rects = ListView("rects.glsl", Rect)
        #: The `Rect`s that touches added, which go after the grid's.
        self.added: list[Rect] = []
        self.rects.bind(on_touch_down=self.add, on_touch_move=self.add)
        root = BoxLayout(orientation="vertical", spacing=dp(4))
        for view in (self.swatches, self.lamps, self.rects):
            root.add_widget(view)
        Clock.schedule_interval(self.frame, 0)
        return root

    def frame(self, _dt) -> None:
        self.show(Clock.get_boottime())

    def show(self, time: float) -> None:
        """Makes the three lists for `time` and hands each to its shader."""
        self.swatches.items = swatches(self.swatches, time)
        self.lamps.items = lamps(self.lamps, time)
        self.rects.items = rects(self.rects, time) + self.added

    def add(self, view: ListView, touch) -> None:
        """A touch or a drag in the grid puts one more `Rect` in its list."""
        if view.collide_point(*touch.pos):
            side = dp(20)
            self.added.append(Rect(
                position=(touch.x - side / 2, touch.y - side / 2),
                size=(side, side),
                color=(1.0, 1.0, 1.0, 1.0),
            ))


def main() -> None:
    ListsApp().run()


if __name__ == "__main__":
    main()

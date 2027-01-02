"""Three shaders that use lists, each a `.glsl` the build backend compiled
from the PySpirv module of the same name in `shaders/`.

`swatches` and `lamps` hold their lists themselves and fill a rectangle.
`rects` takes its list from the app: `rects: list[Rect]`. OpenGL ES 2 has no
buffer to hand a list over in, so each `Rect`'s fields go to the vertices of
its rectangle, as vertex attributes with the fields' names.
"""

from __future__ import annotations

import colorsys
import math
from dataclasses import dataclass
from importlib.resources import files

from kivy.app import App
from kivy.clock import Clock
from kivy.graphics import Mesh, Rectangle, RenderContext
from kivy.properties import StringProperty
from kivy.uix.boxlayout import BoxLayout
from kivy.uix.widget import Widget

SHADERS = files("kivy_lists") / "shaders"


def load(canvas: RenderContext, shader: str) -> None:
    program = canvas.shader
    program.source = str(SHADERS / shader)
    if not program.success:
        raise RuntimeError(f"Kivy could not compile {shader}; see the log above")


class ShaderView(Widget):
    """A rectangle filled by one compiled PySpirv shader."""

    shader = StringProperty("")

    def __init__(self, **kwargs):
        self.canvas = RenderContext(use_parent_projection=True, use_parent_modelview=True)
        with self.canvas:
            self.rect = Rectangle(pos=self.pos, size=self.size)
        super().__init__(**kwargs)
        self.bind(pos=self._layout, size=self._layout)
        load(self.canvas, self.shader)
        Clock.schedule_interval(self._tick, 0)

    def _layout(self, *_):
        self.rect.pos = self.pos
        self.rect.size = self.size

    def _tick(self, _dt):
        self.canvas["time"] = Clock.get_boottime()


@dataclass
class Rect:
    """One element of the shader's `rects: list[Rect]`, field for field."""

    center: tuple[float, float]
    size: tuple[float, float]
    tint: tuple[float, float, float, float]


#: What `vertex` takes: its `corner`, then the fields of `Rect`.
FORMAT = [(b"corner", 2, "float"), (b"center", 2, "float"), (b"size", 2, "float"), (b"tint", 4, "float")]
CORNERS = ((-1.0, -1.0), (1.0, -1.0), (1.0, 1.0), (-1.0, 1.0))


class RectsView(Widget):
    """Rectangles drawn from a list of `Rect`s by `rects.glsl`."""

    columns = 12
    rows = 3

    def __init__(self, **kwargs):
        self.canvas = RenderContext(use_parent_projection=True, use_parent_modelview=True)
        with self.canvas:
            self.mesh = Mesh(fmt=FORMAT, mode="triangles")
        super().__init__(**kwargs)
        load(self.canvas, "rects.glsl")
        Clock.schedule_interval(self._tick, 0)

    def rects(self, time: float) -> list[Rect]:
        """A grid of them in the widget, each swelling in its turn."""
        width, height = self.width / self.columns, self.height / self.rows
        rects = []
        for row in range(self.rows):
            for column in range(self.columns):
                k = row * self.columns + column
                swell = 0.55 + 0.35 * math.sin(time * 2.0 + k * 0.5)
                rects.append(Rect(
                    center=(self.x + (column + 0.5) * width, self.y + (row + 0.5) * height),
                    size=(width * 0.5 * swell, height * 0.5 * swell),
                    tint=(*colorsys.hsv_to_rgb(k / (self.columns * self.rows), 0.75, 1.0), 1.0),
                ))
        return rects

    def _tick(self, _dt):
        rects = self.rects(Clock.get_boottime())
        # Every corner of a rectangle carries that rectangle's fields.
        vertices: list[float] = []
        indices: list[int] = []
        for k, rect in enumerate(rects):
            for corner in CORNERS:
                vertices += [*corner, *rect.center, *rect.size, *rect.tint]
            indices += [4 * k, 4 * k + 1, 4 * k + 2, 4 * k, 4 * k + 2, 4 * k + 3]
        self.mesh.vertices = vertices
        self.mesh.indices = indices


class ListsApp(App):
    title = "PySpirv lists on Kivy"

    def build(self):
        root = BoxLayout(orientation="vertical", spacing=4)
        root.add_widget(ShaderView(shader="swatches.glsl", size_hint_y=0.4))
        root.add_widget(ShaderView(shader="lamps.glsl"))
        root.add_widget(RectsView())
        return root


def main() -> None:
    ListsApp().run()


if __name__ == "__main__":
    main()

"""A list that Kivy code hands to a shader.

The shader, `shaders/rects.py`, takes `rects: list[Rect]` and draws a
rectangle for each element. The list is made here: `ListsApp` fills it and
adds a `Rect` wherever the window is touched, and `RectsView.rects` is
where it is handed to the shader.
"""

from __future__ import annotations

import colorsys
from dataclasses import dataclass
from importlib.resources import files

from kivy.app import App
from kivy.graphics import Mesh, RenderContext
from kivy.metrics import dp
from kivy.properties import ListProperty
from kivy.uix.widget import Widget


@dataclass
class Rect:
    """An element of the list: the shader's `Rect`, field for field."""

    position: tuple[float, float]
    size: tuple[float, float]
    color: tuple[float, float, float, float]


class RectsView(Widget):
    """Draws its `rects` with the shader compiled from `shaders/rects.py`."""

    #: The shader's `rects: list[Rect]`. Set it, or change it in place.
    rects = ListProperty()

    #: What the shader's `vertex` takes of a vertex: its `corner`, and the
    #: fields of the `Rect` that vertex belongs to, under the fields' names.
    FORMAT = [
        (b"corner", 2, "float"),
        (b"position", 2, "float"),
        (b"size", 2, "float"),
        (b"color", 4, "float"),
    ]
    CORNERS = ((0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0))

    def __init__(self, **kwargs):
        self.canvas = RenderContext(use_parent_projection=True, use_parent_modelview=True)
        with self.canvas:
            self.mesh = Mesh(fmt=self.FORMAT, mode="triangles")
        shader = self.canvas.shader
        shader.source = str(files("kivy_lists") / "shaders" / "rects.glsl")
        if not shader.success:
            raise RuntimeError("Kivy could not compile rects.glsl; see the log above")
        super().__init__(**kwargs)

    def on_rects(self, _view, rects: list[Rect]) -> None:
        """Hands the list to the shader, whenever it was set or changed.

        OpenGL ES 2 has no buffer to put a list in. Each `Rect` goes to the
        four corners of its rectangle instead, its fields as the vertex
        attributes `position`, `size` and `color`.
        """
        vertices: list[float] = []
        indices: list[int] = []
        for k, rect in enumerate(rects):
            for corner in self.CORNERS:
                vertices += [*corner, *rect.position, *rect.size, *rect.color]
            indices += [4 * k, 4 * k + 1, 4 * k + 2, 4 * k, 4 * k + 2, 4 * k + 3]
        self.mesh.vertices = vertices
        self.mesh.indices = indices


def shade(k: int) -> tuple[float, float, float, float]:
    """A colour for the `k`th `Rect`."""
    return (*colorsys.hsv_to_rgb(k * 0.11 % 1.0, 0.75, 1.0), 1.0)


class ListsApp(App):
    title = "A list[Rect] from Kivy code"

    def build(self):
        # The list the shader draws. Nothing about a rectangle is in the shader.
        rects = [
            Rect(position=(dp(40 + 90 * k), dp(60)), size=(dp(70), dp(70 + 40 * k)), color=shade(k))
            for k in range(6)
        ]
        view = RectsView(rects=rects)
        view.bind(on_touch_down=self.add, on_touch_move=self.add)
        return view

    def add(self, view: RectsView, touch) -> None:
        """A touch, or a drag, puts one more `Rect` in the list."""
        side = dp(36)
        view.rects.append(Rect(
            position=(touch.x - side / 2, touch.y - side / 2),
            size=(side, side),
            color=shade(len(view.rects)),
        ))


def main() -> None:
    ListsApp().run()


if __name__ == "__main__":
    main()

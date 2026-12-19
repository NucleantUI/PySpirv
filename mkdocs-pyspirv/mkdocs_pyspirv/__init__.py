"""MkDocs plugin: PySpirv code fences with a live WebGPU preview.

Three fences, registered with pymdownx.superfences by the plugin:

    ```pyspirv            code block + preview
    ```pyspirv-preview    preview only
    ```pyspirv-edit       Monaco editor + preview, recompiled as you type

Fence options: file="path" (source from a file instead of the body, relative
to the mkdocs config directory), args="name:kind=value,..." (ShaderArguments),
content="image.png" (a `layer()` content image), height=NNN, target=compute|graphics,
vertices=N instances=N (graphics target draw call).
"""

__all__ = ["PySpirvPlugin"]

from .plugin import PySpirvPlugin

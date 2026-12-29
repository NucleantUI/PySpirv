"""Compiling a shader from Python: ``compile`` and ``compile_source``.

The names are those of the Swift API (``PySpirv.compile``, ``CompiledShader``).
"""

from __future__ import annotations

import os
import threading
from collections.abc import Iterable, Mapping
from dataclasses import dataclass
from pathlib import Path

from . import _compiler, _config, _modules
from ._compiler import CompileError


@dataclass(frozen=True)
class ShaderVertexAttribute:
    """What ``vertex`` reads from a vertex buffer: a parameter of it."""

    name: str
    #: ``float3``, ``uint4``, …
    type: str
    location: int


@dataclass(frozen=True)
class ShaderClassInput:
    """A buffer a class parameter is read from."""

    #: The class's name; an imported one has its module's in front, ``scene.Placement``.
    class_name: str
    #: A ``list[…]`` of the class, as many elements as the host binds.
    is_list: bool
    binding: int


@dataclass(frozen=True)
class ShaderTexture:
    """An image a ``Texture`` or ``TextureCube`` parameter samples."""

    name: str
    #: ``Texture``, bound as a 2D view, or ``TextureCube``, as a cube view.
    type: str
    binding: int


@dataclass(frozen=True)
class CompiledShader:
    """A SPIR-V module, and what the host has to know to use it."""

    #: The module, as ``vkCreateShaderModule`` takes it.
    spirv: bytes
    #: The name of its entry point; for the graphics target the fragment stage's.
    entry_point: str
    #: The vertex stage's, for the graphics target.
    vertex_entry_point: str | None
    #: By location.
    vertex_attributes: tuple[ShaderVertexAttribute, ...]
    #: In the order the entry points declare them.
    class_inputs: tuple[ShaderClassInput, ...]
    #: By binding.
    textures: tuple[ShaderTexture, ...]


def compile(
    file: str | os.PathLike[str],
    *,
    target: str = "fragment",
    content: bool = False,
    content_top_down: bool = False,
    textures_top_down: bool = False,
    arguments: Iterable[str] = (),
    modules: Mapping[str, str] | None = None,
    site_packages: str | os.PathLike[str] | None = None,
) -> CompiledShader:
    """Compiles a shader file to SPIR-V.

    ``target`` is ``"fragment"``, ``"compute"`` or ``"graphics"``.
    ``content`` lets the shader read the content image with ``layer()``, and
    ``content_top_down`` says it is stored top-down. ``textures_top_down``
    says so of the images its ``Texture`` parameters sample. ``arguments`` are
    the shader's arguments in the order of the host's buffer,
    ``["gain:float", "tint:float4"]``.

    The shader imports PySpirv modules from its own folder, then from
    ``site_packages``, by default that of the nearest ``.venv`` above it, then
    from the environment this runs in. ``modules`` are more of them, as
    sources by dotted name (a package's ``__init__.py`` under the package's
    name), and come first.

    Raises ``CompileError`` for a shader that does not compile, ``OSError``
    for a file that cannot be read.
    """
    file = Path(file)
    return compile_source(
        file.read_text(encoding="utf-8"), file=file, target=target, content=content, content_top_down=content_top_down,
        textures_top_down=textures_top_down, arguments=arguments, modules=modules, site_packages=site_packages,
    )


def compile_source(
    source: str,
    *,
    file: str | os.PathLike[str] | None = None,
    target: str = "fragment",
    content: bool = False,
    content_top_down: bool = False,
    textures_top_down: bool = False,
    arguments: Iterable[str] = (),
    modules: Mapping[str, str] | None = None,
    site_packages: str | os.PathLike[str] | None = None,
) -> CompiledShader:
    """``compile`` for a shader that is text.

    ``file`` is where the text is from, if it is from a file: its folder is
    looked in for modules, and errors and the module's line information name
    it. It is not read.
    """
    if target not in _config.TARGETS:
        raise ValueError(f"target is one of {', '.join(_config.TARGETS)}, not {target!r}")
    arguments = tuple(arguments)
    for argument in arguments:
        name, _, kind = argument.partition(":")
        if not name.isidentifier() or kind not in _config.ARGUMENT_KINDS:
            raise ValueError(f"argument {argument!r} is not \"name:kind\", kind one of {', '.join(_config.ARGUMENT_KINDS)}")
    file = Path(file) if file is not None else None
    options = _config.Section(
        name="", source=file.name if file is not None else "", output="", target=target, content=content,
        content_top_down=content_top_down, textures_top_down=textures_top_down, arguments=arguments,
    ).options()
    found = _modules.ModuleFinder(source, file, Path(site_packages) if site_packages is not None else None, modules)
    try:
        return _compiled(source, options, found.sources)
    except CompileError as error:
        if error.file is None:
            error.file = str(file) if file is not None else None
        else:
            error.file = str(found.files.get(error.file, error.file))
        raise


#: The compiler is kept: starting it takes much longer than a shader. It
#: compiles one at a time.
_lock = threading.Lock()
_running: _compiler.Compiler | None = None


def _compiled(source: str, options: str, modules: dict[str, str]) -> CompiledShader:
    global _running
    with _lock:
        if _running is None or not _running.is_usable:
            _running = _compiler.Compiler()
        spirv, _ = _running.compile(source, options, modules)
        entry_point, vertex_entry_point = _running.entry_points()
        interface = _running.interface()
    return CompiledShader(
        spirv=spirv,
        entry_point=entry_point,
        vertex_entry_point=vertex_entry_point,
        vertex_attributes=tuple(ShaderVertexAttribute(**a) for a in interface["vertex_attributes"]),
        class_inputs=tuple(ShaderClassInput(**c) for c in interface["class_inputs"]),
        textures=tuple(ShaderTexture(**t) for t in interface["textures"]),
    )

"""PySpirv's compiler, the Swift one, run as WebAssembly through wasmtime.

``pyspirv.wasm`` is the module ``scripts/build_wasm.py`` builds (the one the
docs' previews run), shipped beside this file. ``PYSPIRV_WASM`` points at
another build of it.
"""

from __future__ import annotations

import json
import os
import re
from pathlib import Path

WASM_NAME = "pyspirv.wasm"
# "line 12: message" for the shader itself, "noise.py, line 3: message" for a module.
_LOCATED = re.compile(r"^(?:(?P<file>[^\n]+?), )?line (?P<line>\d+): (?P<message>.*)$", re.DOTALL)


class CompileError(Exception):
    """A shader that does not compile: the message, and where."""

    message: str
    #: The line, from 1; None when the error has no line of its own.
    line: int | None
    #: The file the line is in: the shader's, or that of a module it imports.
    #: None for a shader that is not from a file.
    file: str | None

    def __init__(self, message: str, line: int | None = None, file: str | None = None):
        super().__init__(message, line, file)
        self.message = message
        self.line = line
        self.file = file

    def __str__(self) -> str:
        if self.file is None:
            return self.message if self.line is None else f"line {self.line}: {self.message}"
        return f"{self.file}: {self.message}" if self.line is None else f"{self.file}:{self.line}: {self.message}"

    @classmethod
    def parse(cls, text: str) -> CompileError:
        match = _LOCATED.match(text.strip())
        if match is None:
            return cls(text.strip())
        return cls(match["message"], int(match["line"]), match["file"])


def wasm_path() -> Path:
    override = os.environ.get("PYSPIRV_WASM")
    path = Path(override) if override else Path(__file__).with_name(WASM_NAME)
    if not path.is_file():
        raise FileNotFoundError(
            f"PySpirv's compiler is missing: {path} does not exist. It is built into the pyspirv wheel by "
            "`uv run scripts/build_wasm.py` in a PySpirv checkout; PYSPIRV_WASM can point at a build of it."
        )
    return path


class Compiler:
    """One instance of the compiler; compiles any number of shaders, one at a time."""

    def __init__(self, path: Path | None = None):
        try:
            import wasmtime
        except ImportError as error:
            raise ImportError("PySpirv's compiler runs on wasmtime: install `pyspirv[compiler]`") from error

        self._stopped = (wasmtime.Trap, wasmtime.WasmtimeError)
        config = wasmtime.Config()
        try:
            config.cache = True   # the compiled machine code, reused by the next build
        except Exception:
            pass
        engine = wasmtime.Engine(config)
        module = wasmtime.Module.from_file(engine, str(path or wasm_path()))
        linker = wasmtime.Linker(engine)
        linker.define_wasi()
        self._store = wasmtime.Store(engine)
        self._store.set_wasi(wasmtime.WasiConfig())
        instance = linker.instantiate(self._store, module)
        exports = instance.exports(self._store)
        self._exports = exports
        self._memory = exports["memory"]
        exports["_initialize"](self._store)
        #: False once the compiler has stopped halfway: its memory is not to be trusted after that.
        self.is_usable = True

    def _call(self, name: str, *args):
        return self._exports[name](self._store, *args)

    def _put(self, data: bytes) -> int:
        if not data:
            return 0
        pointer = self._call("pyspirv_alloc", len(data))
        self._memory.write(self._store, data, pointer)
        return pointer

    def compile(self, source: str, options: str, modules: dict[str, str]) -> tuple[bytes, bytes]:
        """The compiled shader: SPIR-V words as bytes, or OpenGL ES 2 text as UTF-8,
        and for gles2 without ``single-file`` the vertex stage too (else ``b""``),
        the first being the fragment stage.

        Raises CompileError with the compiler's message and line; its file is
        None for the shader itself, and for a module the name it goes by.
        """
        self._call("pyspirv_clear_modules")
        for name, text in modules.items():
            name_bytes, text_bytes = name.encode(), text.encode()
            n, t = self._put(name_bytes), self._put(text_bytes)
            self._call("pyspirv_add_module", n, len(name_bytes), t, len(text_bytes))
            self._free(n, len(name_bytes))
            self._free(t, len(text_bytes))
        source_bytes, option_bytes = source.encode(), options.encode()
        s, o = self._put(source_bytes), self._put(option_bytes)
        try:
            failed = self._call("pyspirv_compile", s, len(source_bytes), o, len(option_bytes))
        except self._stopped as error:
            self.is_usable = False
            raise CompileError(
                "the compiler stopped on this shader; please report it at https://github.com/NucleantUI/PySpirv/issues"
            ) from error
        self._free(s, len(source_bytes))
        self._free(o, len(option_bytes))
        pointer, length = self._call("pyspirv_result_ptr"), self._call("pyspirv_result_len")
        result = bytes(self._memory.read(self._store, pointer, pointer + length)) if length else b""
        self._call("pyspirv_result_free")
        if failed:
            raise CompileError.parse(result.decode("utf-8", errors="replace"))
        return result, self._vertex_stage()

    def _vertex_stage(self) -> bytes:
        return self._copied("pyspirv_vertex_stage")

    def entry_points(self) -> tuple[str, str | None]:
        """Of the last SPIR-V compiled: its entry point's name, and for the
        graphics target the vertex stage's, the first being the fragment stage's."""
        return self._copied("pyspirv_entry_point").decode(), self._copied("pyspirv_vertex_entry_point").decode() or None

    def interface(self) -> dict[str, list[dict]]:
        """What the last SPIR-V compiled reads (see ``pyspirv_interface`` in PySpirvWasm's Exports.swift)."""
        return json.loads(self._copied("pyspirv_interface"))

    def _copied(self, export: str) -> bytes:
        """What an export that copies into the caller's memory has to give."""
        length = self._call(export, 0, 0)
        if not length:
            return b""
        pointer = self._call("pyspirv_alloc", length)
        self._call(export, pointer, length)
        data = bytes(self._memory.read(self._store, pointer, pointer + length))
        self._free(pointer, length)
        return data

    def _free(self, pointer: int, length: int) -> None:
        if pointer:
            self._call("pyspirv_dealloc", pointer, length)

"""``python -m pyspirv_builder look.py -o look.spv``: a shader file compiled to SPIR-V.

The options are ``pyspirvc``'s. Exits with 1 when the shader does not
compile, its error as ``file:line: error: message``, which editors link to
the line.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

from . import _config
from ._compile import CompileError, compile


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="python -m pyspirv_builder", description="Compiles a PySpirv shader to SPIR-V.")
    parser.add_argument("input", type=Path, help="the shader, a .py file")
    parser.add_argument("-o", "--output", type=Path, help="the file to write; default: the input's name with .spv")
    parser.add_argument("--target", choices=_config.TARGETS, default="fragment", help="default: fragment")
    parser.add_argument("--content", action="store_true", help="the shader may read the content image, layer()")
    parser.add_argument("--content-top-down", action="store_true", help="as --content, the image stored top-down")
    parser.add_argument("--textures-top-down", action="store_true", help="the Texture parameters' images are stored top-down")
    parser.add_argument("--arg", action="append", default=[], metavar="name:kind",
                        help=f"a shader argument, in the buffer's order; kind is one of {', '.join(_config.ARGUMENT_KINDS)}")
    parser.add_argument("--site-packages", type=Path, metavar="dir",
                        help="where imported shader libraries are installed; default: the nearest .venv's")
    options = parser.parse_args(argv)
    output = options.output or options.input.with_suffix(".spv")
    try:
        shader = compile(
            options.input, target=options.target, content=options.content, content_top_down=options.content_top_down,
            textures_top_down=options.textures_top_down, arguments=options.arg, site_packages=options.site_packages,
        )
        output.write_bytes(shader.spirv)
    except CompileError as error:
        where = error.file if error.line is None else f"{error.file}:{error.line}"
        print(f"{where}: error: {error.message}{_excerpt(error)}", file=sys.stderr)
        return 1
    except (OSError, UnicodeDecodeError, ImportError) as error:
        print(f"{options.input}: error: {error}", file=sys.stderr)
        return 1
    except ValueError as error:   # an --arg that is not name:kind
        parser.error(str(error))
    print(f"{output}: {len(shader.spirv) // 4} words")
    for attribute in shader.vertex_attributes:
        print(f"  vertex attribute at location {attribute.location}: {attribute.name} {attribute.type}")
    for texture in shader.textures:
        print(f"  texture at binding {texture.binding}: {texture.name} {texture.type}")
    for read in shader.class_inputs:
        print(f"  class input at binding {read.binding}: {f'list[{read.class_name}]' if read.is_list else read.class_name}")
    return 0


def _excerpt(error: CompileError) -> str:
    """The line the error is about, under its message."""
    try:
        code = Path(error.file or "").read_text(encoding="utf-8").splitlines()[(error.line or 0) - 1].strip()
    except (OSError, UnicodeDecodeError, IndexError):
        return ""
    return f"\n    {code}" if code and error.line else ""


if __name__ == "__main__":
    raise SystemExit(main())

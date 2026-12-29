"""Compiling from Python: ``pyspirv_builder.compile`` and ``python -m pyspirv_builder``.

Needs ``src/pyspirv_builder/pyspirv.wasm`` (``uv run scripts/build_wasm.py``):
``uv run --group test pytest python-tests``.
"""

from __future__ import annotations

import concurrent.futures
import subprocess
import sys
import tomllib
from pathlib import Path

import pytest

import pyspirv_builder
from pyspirv_builder import CompileError, _compile, _compiler, _modules
from pyspirv_builder import ShaderClassInput as ClassInput
from pyspirv_builder import ShaderTexture as Texture
from pyspirv_builder import ShaderVertexAttribute as Attribute

pytestmark = pytest.mark.skipif(
    not (Path(pyspirv_builder.__file__).with_name("pyspirv.wasm")).is_file(),
    reason="pyspirv.wasm is not built (uv run scripts/build_wasm.py)",
)

MAGIC = bytes.fromhex("03022307")

MESH = """\
from pyspirv import *
from lib import Placement, Seen


class Look:
    tint: float4


def vertex(position: float3, joints: uint4, placement: Placement) -> Seen:
    return Seen(placement.view_projection * float4(position, float(joints.x)), position.xy)


def fragment(s: Seen, look: Look, albedo: Texture, detail: Texture, sky: TextureCube) -> float4:
    return albedo(s.uv) * detail(s.uv) * look.tint + sky(float3(s.uv, 1.0))
"""

LIB = """\
class Placement:
    view_projection: float4x4


class Seen:
    position: float4
    uv: float2
"""


@pytest.fixture(autouse=True)
def no_environment(monkeypatch):
    monkeypatch.delenv("VIRTUAL_ENV", raising=False)


def write(root: Path, files: dict[str, str]) -> Path:
    for name, text in files.items():
        path = root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
    return root


def test_a_file_with_its_modules_and_what_it_reads(tmp_path):
    write(tmp_path, {"look.py": MESH, "lib.py": LIB})
    shader = pyspirv_builder.compile(tmp_path / "look.py", target="graphics", textures_top_down=True)
    assert shader.spirv[:4] == MAGIC and len(shader.spirv) % 4 == 0
    assert (shader.vertex_entry_point, shader.entry_point) == ("vertex_main", "fragment_main")
    assert shader.vertex_attributes == (Attribute("position", "float3", 0), Attribute("joints", "uint4", 1))
    assert shader.textures == (Texture("albedo", "Texture", 4), Texture("detail", "Texture", 5), Texture("sky", "TextureCube", 6))
    assert shader.class_inputs == (ClassInput("lib.Placement", False, 3), ClassInput("Look", False, 7))
    y_up = pyspirv_builder.compile(str(tmp_path / "look.py"), target="graphics")
    assert y_up.spirv != shader.spirv
    # The next compile reports its own interface, not the last one's.
    plain = pyspirv_builder.compile_source("def main(uv: float2) -> float4:\n    return float4(uv, 0.0, 1.0)\n")
    assert (plain.entry_point, plain.vertex_entry_point) == ("main", None)
    assert (plain.vertex_attributes, plain.class_inputs, plain.textures) == ((), (), ())


def test_source_as_text():
    source = "from lib import half\ndef main(uv: float2, gain: float) -> float4:\n    return layer(uv) * half(gain)\n"
    modules = {"lib": "from .deep import half\n", "lib.deep": "def half(x: float) -> float:\n    return x * 0.5\n"}
    shader = pyspirv_builder.compile_source(source, target="compute", content=True, arguments=["gain:float"], modules=modules)
    assert shader.spirv[:4] == MAGIC
    assert b"look.py" not in shader.spirv
    named = pyspirv_builder.compile_source(
        source, file="nowhere/look.py", target="compute", content=True, arguments=["gain:float"], modules=modules)
    assert b"look.py" in named.spirv, "the name is in the line information"


def test_modules_handed_over_come_first_and_find_the_ones_on_disk(tmp_path):
    write(tmp_path, {
        "look.py": "from a import f\ndef main(uv: float2) -> float4:\n    return float4(f(uv.x))\n",
        "a.py": "this is not read\n",
        "b.py": "def g(x: float) -> float:\n    return x\n",
    })
    shader = pyspirv_builder.compile(tmp_path / "look.py", modules={"a": "import b\ndef f(x: float) -> float:\n    return b.g(x)\n"})
    assert b"b.g" in shader.spirv


ORDINARY = "import os\nfrom .scene import *\n\nCACHE = {}\nprint(os.getcwd())\n"


@pytest.mark.parametrize(("form", "call"), [
    ("from mylib.shaders import tint", "tint"),
    ("from mylib.shaders.shade import tint", "tint"),
    ("from mylib import shaders", "shaders.tint"),
    ("from mylib import shaders", "shaders.shade.tint"),
    ("import mylib.shaders", "mylib.shaders.tint"),
    ("import mylib.shaders.shade", "mylib.shaders.shade.tint"),
    ("import mylib.shaders as s", "s.shade.tint"),
])
def test_modules_inside_an_ordinary_python_package(tmp_path, form, call):
    """Issue #8, item 2: the library's own `__init__.py` is not PySpirv."""
    site = write(tmp_path / "site", {
        "mylib/__init__.py": ORDINARY,
        "mylib/scene.py": "import os\n",
        "mylib/shaders/__init__.py": "from .shade import tint\n",
        "mylib/shaders/shade.py": "def tint(c: float) -> float:\n    return c * 0.5\n",
        "mylib-1.0.dist-info/entry_points.txt": "[pyspirv.modules]\nmylib = mylib.shaders\n",
    })
    source = f"from pyspirv import *\n{form}\ndef main(uv: float2) -> float4:\n    return float4({call}(uv.x))\n"
    assert b"mylib.shaders.shade.tint" in pyspirv_builder.compile_source(source, site_packages=site).spirv
    # The same found through the nearest .venv, for a file.
    write(tmp_path, {"app/look.py": source})
    (tmp_path / ".venv" / "lib" / "python3.13").mkdir(parents=True)
    site.rename(tmp_path / ".venv" / "lib" / "python3.13" / "site-packages")
    assert b"mylib.shaders.shade.tint" in pyspirv_builder.compile(tmp_path / "app" / "look.py").spirv


def test_only_what_is_imported_is_read(tmp_path, monkeypatch):
    write(tmp_path, {
        "look.py": "from pyspirv import *\nfrom used import f\ndef main(uv: float2) -> float4:\n    return float4(f(uv.x))\n",
        "used/__init__.py": "from .f import f\n",
        "used/f.py": "def f(x: float) -> float:\n    return x\n",
        "used/other.py": "",
        "unrelated/deep/down.py": "",
        "beside.py": "",
    })
    (tmp_path / "latin.py").write_bytes(b"# caf\xe9\n")
    (tmp_path / "used" / "f").mkdir()   # a folder of a module's name: the file comes first
    looked_in: set[Path] = set()
    listing = _modules.ModuleFinder._listing
    monkeypatch.setattr(_modules.ModuleFinder, "_listing", lambda self, folder: looked_in.add(folder) or listing(self, folder))
    monkeypatch.setattr(_modules, "_running_environment", lambda: [])
    file = tmp_path / "look.py"
    found = _modules.ModuleFinder(file.read_text(), file)
    assert set(found.sources) == {"used.__init__", "used.f"}
    assert found.files == {"used/__init__.py": tmp_path / "used" / "__init__.py", "used/f.py": tmp_path / "used" / "f.py"}
    assert looked_in == {tmp_path, tmp_path / "used"}
    assert pyspirv_builder.compile(file).spirv[:4] == MAGIC
    # A shader that imports no module has nothing looked up at all.
    monkeypatch.setattr(_modules, "_running_environment", lambda: pytest.fail("nothing to look for"))
    looked_in.clear()
    alone = "from pyspirv import *\nimport pyspirv\ndef main(uv: float2) -> float4:\n    return float4(uv.x)\n"
    assert not _modules.ModuleFinder(alone, file).sources and not looked_in


def test_errors_say_where(tmp_path):
    write(tmp_path, {
        "look.py": "from pyspirv import *\nfrom lib import f\n\ndef main(uv: float2) -> float4:\n    return float4(f(uv.x))\n",
        "lib/__init__.py": "from .f import f\n",
        "lib/f.py": "def f(x: float) -> float:\n    y = x\n    return nope(y)\n",
        "bad.py": "def main(uv: float2) -> float4:\n    return uv\n",
    })
    with pytest.raises(CompileError) as raised:
        pyspirv_builder.compile(tmp_path / "look.py")
    error = raised.value
    assert (error.file, error.line) == (str(tmp_path / "lib" / "f.py"), 3), "a module's own file"
    assert error.message == "unknown function `nope`"
    assert str(error) == f"{tmp_path / 'lib' / 'f.py'}:3: unknown function `nope`"
    with pytest.raises(CompileError) as raised:
        pyspirv_builder.compile(tmp_path / "bad.py")
    assert (raised.value.file, raised.value.line) == (str(tmp_path / "bad.py"), 2)
    with pytest.raises(CompileError) as raised:
        pyspirv_builder.compile_source((tmp_path / "bad.py").read_text())
    assert (raised.value.file, raised.value.line) == (None, 2)
    assert str(raised.value).startswith("line 2: ")
    with pytest.raises(CompileError) as raised:
        pyspirv_builder.compile_source("import numpy\ndef main(uv: float2) -> float4:\n    return float4(1.0)\n")
    assert "cannot import `numpy`" in raised.value.message
    with pytest.raises(FileNotFoundError):
        pyspirv_builder.compile(tmp_path / "missing.py")
    with pytest.raises(ValueError, match="target is one of"):
        pyspirv_builder.compile_source("", target="vertex")
    with pytest.raises(ValueError, match="name:kind"):
        pyspirv_builder.compile_source("", arguments=["gain:float target=graphics"])


def test_from_several_threads():
    def compiled(i: int) -> bytes:
        return pyspirv_builder.compile_source(f"def main(uv: float2) -> float4:\n    return float4({i}.0)\n").spirv

    alone = [compiled(i) for i in range(8)]
    with concurrent.futures.ThreadPoolExecutor(4) as pool:
        assert list(pool.map(compiled, range(8))) == alone


def test_the_compiler_starts_again_after_stopping(monkeypatch):
    import wasmtime

    source = "def main(uv: float2) -> float4:\n    return float4(uv, 0.0, 1.0)\n"
    before = pyspirv_builder.compile_source(source).spirv
    running = _compile._running
    call = _compiler.Compiler._call

    def stops(self, name, *args):
        if name == "pyspirv_compile":
            raise wasmtime.WasmtimeError("wasm trap: unreachable")
        return call(self, name, *args)

    with monkeypatch.context() as patch:
        patch.setattr(_compiler.Compiler, "_call", stops)
        with pytest.raises(CompileError, match="please report it"):
            pyspirv_builder.compile_source(source)
    assert pyspirv_builder.compile_source(source).spirv == before
    assert _compile._running is not running


def run(*args: str, cwd: Path) -> subprocess.CompletedProcess:
    return subprocess.run([sys.executable, "-m", "pyspirv_builder", *args], cwd=cwd, capture_output=True, text=True)


def test_command_line(tmp_path):
    write(tmp_path, {"look.py": MESH, "lib.py": LIB, "bad.py": "def main(uv: float2) -> float4:\n    return uv\n"})
    done = run("look.py", "-o", "out.spv", "--target", "graphics", cwd=tmp_path)
    assert done.returncode == 0, done.stderr
    spirv = (tmp_path / "out.spv").read_bytes()
    assert spirv == pyspirv_builder.compile(tmp_path / "look.py", target="graphics").spirv
    assert done.stdout.splitlines() == [
        f"out.spv: {len(spirv) // 4} words",
        "  vertex attribute at location 0: position float3",
        "  vertex attribute at location 1: joints uint4",
        "  texture at binding 4: albedo Texture",
        "  texture at binding 5: detail Texture",
        "  texture at binding 6: sky TextureCube",
        "  class input at binding 3: lib.Placement",
        "  class input at binding 7: Look",
    ]
    failed = run("bad.py", cwd=tmp_path)
    assert failed.returncode == 1
    first, code = failed.stderr.splitlines()
    assert first.startswith("bad.py:2: error: ")
    assert code == "    return uv"
    assert not (tmp_path / "bad.spv").exists()
    assert run("missing.py", cwd=tmp_path).returncode == 1
    assert run("look.py", "--arg", "gain", cwd=tmp_path).returncode == 2


def test_the_extra_is_what_a_build_asks_for():
    pyproject = tomllib.loads((Path(__file__).parents[1] / "pyproject.toml").read_text())
    assert pyproject["project"]["optional-dependencies"]["compiler"] == pyspirv_builder.get_requires_for_build_wheel()


def test_without_wasmtime(monkeypatch):
    monkeypatch.setitem(sys.modules, "wasmtime", None)
    with pytest.raises(ImportError, match=r"pyspirv\[compiler\]"):
        _compiler.Compiler()

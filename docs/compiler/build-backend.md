# Python build backend

`pyspirv_builder` is a [PEP 517](https://peps.python.org/pep-0517/) build
backend that ships with the `pyspirv` package. It compiles a Python
project's shaders while the project is built, the way the
[package plugins](plugins.md) do for a Swift package, and puts the results
in its wheel. An app can then load its OpenGL ES 2 shaders from its own
package, compiled from PySpirv modules beside them.

```toml title="pyproject.toml"
[project]
name = "myapp"
version = "0.1.0"
requires-python = ">=3.13"

[build-system]
requires = ["pyspirv"]
build-backend = "pyspirv_builder"

[tool.pyspirv.glow]
source = "src/myapp/shaders/glow.py"
output = "src/myapp/shaders/glow"       # glow.vert and glow.frag
target = "compute"
format = "gles2"
```

The backend's compiler comes in the `pyspirv` wheel on PyPI, published with
each [release](https://github.com/NucleantUI/PySpirv/releases). A `pyspirv`
installed from git has the stubs only, not the compiler.

| command | what happens to the shaders |
|---|---|
| `uv build`, `pip wheel .` | compiled into the wheel, each at its `output` |
| `uv sync`, `pip install -e .` | compiled into the source tree, at each `output`, beside the code that loads it |
| `uv build --sdist` | the sources only; the compiled files are built from them later |

```python
from importlib.resources import files

shaders = files("myapp") / "shaders"
vertex = (shaders / "glow.vert").read_text()
fragment = (shaders / "glow.frag").read_text()
```

### After a shader changed

uv builds a project again, and so compiles its shaders, only when it takes
the project to have changed: by default when `pyproject.toml` did. A shader
edited since is not compiled by `uv sync` or `uv run`, and the app goes on
loading the file of the last build. Name the shaders as
[cache keys](https://docs.astral.sh/uv/reference/settings/#cache-keys), and
both compile them again:

```toml title="pyproject.toml"
[tool.uv]
cache-keys = [{ file = "pyproject.toml" }, { file = "src/**/*.py" }]
```

`uv sync --reinstall-package myapp` compiles them whatever changed, and
`pip install -e .` always does.

## Configuration

The shaders are listed in `[tool.pyspirv]` in `pyproject.toml`, or in a
[`pyspirv.toml`](plugins.md#pyspirvtoml) at the project's root, the file
the SwiftPM plugins read. Use one or the other, not both. The keys are the
same, with paths relative to the project's root:

| key | |
|---|---|
| `source` | the shader's `.py` file |
| `output` | where it goes; inside one of the wheel's packages. Default `<section>.spv`; for `gles2`, `<output>.vert` and `<output>.frag` (its extension replaced), or with `single-file` the one file, `<section>.glsl` by default |
| `format` | `spirv` (default), for Vulkan, or `gles2`: [OpenGL ES 2](gles2.md) |
| `target` | `fragment` (default), `compute` or `graphics` |
| `content`, `content-top-down` | `layer()` reads the content image |
| `textures-top-down` | the `Texture` parameters' images are stored top-down; y-up by default |
| `arguments` | the shader arguments, `["gain:float", "tint:float4"]` |
| `single-file`, `position-attribute`, `uv-varying`, `position-matrices`, … | `gles2`: how the stages are written out, and the names they declare; see [OpenGL ES 2 options](gles2.md#options) |

Outside the sections, `site-packages` names where imported shader libraries
are installed, as in `pyspirv.toml`, and `packages` lists the wheel's
package folders when they are not `src/<name>` or `<name>`:

```toml
[tool.pyspirv]
packages = ["src/myapp"]
site-packages = ".venv/lib/python3.13/site-packages"
```

Settings that several shaders share go once in
[`[tool.pyspirv.globals]`](plugins.md#globals), which every section starts
from; a key a section sets itself replaces the global one:

```toml
[tool.pyspirv.globals]
format = "gles2"
single-file = true
target = "compute"
position-matrices = ["projection_mat", "modelview_mat"]

[tool.pyspirv.glow]
source = "src/myapp/shaders/glow.py"
output = "src/myapp/shaders/glow.glsl"

[tool.pyspirv.blur]
source = "src/myapp/shaders/blur.py"
output = "src/myapp/shaders/blur.glsl"
content = true
```

`optimize` is not available here. It runs spirv-opt, which only `pyspirvc`
links in. The backend reads `[project]` as written; fields marked `dynamic`
need another backend.

## Imports

A shader imports what `pyspirvc` would find:

1. the modules in its folder;
2. the packages installed in `site-packages`, or else in the nearest
   `.venv` above the shader, that declare a
   [`pyspirv.modules`](../language/modules.md) entry point;
3. the same, installed in the build environment, for a shader library
   listed in `[build-system] requires`.

A library the shaders import is a build dependency, so it goes in
`[build-system] requires`: the build environment always has it, also on the
first `uv sync` and in `uv build`, where the project's `.venv` may not have it
yet. `pyspirv` and the library go in the `dev` group too, which `uv sync`
installs into `.venv` by default, so the editor sees the stubs and the
library's functions while you work on the shaders:

```toml
[build-system]
requires = ["pyspirv", "pyspirv-stdlib"]
build-backend = "pyspirv_builder"

[dependency-groups]
dev = ["pyspirv", "pyspirv-stdlib"]
```

`pyspirv-stdlib` installs as `pyspirv/stdlib/`, next to the stubs, so
`pyspirv` must not be an editable install: an editable one is imported from
its source folder, which has no `stdlib`.

```py
import pyspirv.stdlib.fragment.noise as noise
```

## Errors

A shader that does not compile stops the build. The message gives its file,
its line, the line of code, and the section it came from:

```text
src/myapp/shaders/glow.py:2: error: OpenGL ES 2 has no bitwise operators (`&`)
    k = int(uv.x * 8.0) & 3
  in [glow] of pyproject.toml [tool.pyspirv], target = "compute", format = "gles2"
```

A project with a build backend of its own, for its C extensions for instance,
can call the compiler itself: see [Compiling from Python](python.md).

## How it runs

The compiler is PySpirv's Swift one, built to WebAssembly
(`pyspirv.wasm`, the module the docs' previews run). It ships inside the
`pyspirv` wheel of each release and runs through [wasmtime](https://pypi.org/project/wasmtime/),
which the backend asks the build frontend to install. No Swift toolchain is
needed on the machine that builds. `PYSPIRV_WASM` points the backend at
another build of the module.

A PySpirv checkout builds the module with:

```sh
uv run scripts/build_wasm.py --only swift   # -> src/pyspirv_builder/pyspirv.wasm
```

[Examples/kivy_shaders](https://github.com/NucleantUI/PySpirv/tree/main/Examples/kivy_shaders)
is a [Kivy](gles2.md#kivy) app built this way, with a gallery of a fragment
shader, a compute shader, and an effect that reads its image through
`layer()`.

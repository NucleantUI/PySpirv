# Modules

A shader can import functions, constants and classes from other PySpirv
modules: plain `.py` files written in the same subset. What the shader uses
is compiled into it as if it were written there; everything else is left
out.

```py
from pyspirv import *
from noise import fbm          # one name
import palettes                # palettes.shade(...), palettes.OCEAN
from shaderlib.sdf import *    # only the names the code uses

def main(uv: float2, time: float) -> float4:
    d = fbm(uv * 4.0 + time)
    return float4(palettes.shade(palettes.OCEAN, d), 1.0)
```

The [imports tutorial](../tutorials/imports.md) walks through it with live
examples; this page is the reference.

The same rules apply in a module as in a shader: it may define functions,
classes and constants (and variables a function declares `global`), and
import `pyspirv` and other PySpirv modules — nothing from the Python
standard library or any other Python package.

### Entry points

The entry points (`main`, `vertex`, `fragment`) are the shader's own, or ones it
imports by name. So a renderer's module can hold the vertex stage every material
uses:

```py
from pyspirv import *
from lib import Seen, vertex

def fragment(s: Seen, albedo: Texture) -> float4:
    return albedo(s.uv)
```

`from lib import standard as vertex` and `from lib import *` do the same; an
assignment, `vertex = lib.vertex`, does not. The
shader's own definition comes before one a `*` brings in, and an entry point it
does not import by name is just a function of its module.

## Import forms

| form | binds |
|---|---|
| `import noise` | `noise.fbm(...)`, `noise.SCALE`, `noise.Ray` (as a constructor or an annotation) |
| `import noise as n` | `n.fbm(...)` |
| `import shaderlib.noise` | `shaderlib.noise.fbm(...)` |
| `from noise import fbm, SCALE as K` | `fbm(...)`, `K` |
| `from shaderlib import noise` | the submodule, `noise.fbm(...)` |
| `from noise import *` | every public name (or the ones in `__all__`) that the code actually uses |
| `from .hash import hash21` | inside a package: relative to it |

A package is a folder with an `__init__.py`; what its `__init__.py` imports
it re-exports (`from .fbm import fbm` there makes `from noise import fbm`
work). Modules may import each other in a circle.

A package's `__init__.py` is read when the shader takes something from the
package itself: `from noise import fbm`. A package that is only on the way to a
module, `mylib` in `from mylib.shaders import tint`, is not read, so its
`__init__.py` can be ordinary Python.

Names follow Python's scoping: a function's parameters and the names it
assigns are its own, so a local `hash` does not reach a module's `hash`, and
the shader's own definitions win over names a `*` brings in. A name two `*`
imports both provide is an error where it is used; import it by name.

## Only what is used

Each definition the shader reaches — directly or through the modules'
own functions — is compiled once, under its module's qualified name
(`noise.fbm`, `shaderlib.noise.hash21`). That is the name in the SPIR-V
(`OpName`) and in error messages, and since it contains a `.` it never clashes
with the shader's names or another module's: two modules may each have a
`hash`. A function nothing calls is not compiled, so it does not have to be
valid for the targets the shader is built for.

## Where modules are found

In order:

1. the folder of the shader file being compiled — a module next to it imports by its file name;
2. a site-packages folder: the one given (`modules:` in Swift,
   `--site-packages` to `pyspirvc`), or else the one of the nearest `.venv`
   above the shader (or of `VIRTUAL_ENV` when there is none) — where
   `uv add` installs libraries, editable installs (`uv add --editable`)
   included, which it follows through their `.pth` file.

An environment holds every kind of Python package, so from site-packages
only the packages that declare themselves PySpirv modules can be imported;
`import numpy` says it is installed but is not a PySpirv module.

## Writing a library

A shader library is an ordinary Python package with a `pyproject.toml`. It
depends on `pyspirv` (for the editor) and on any other shader library it
imports, and declares its package under the `pyspirv.modules` entry point
group. That package, and everything below it, is what can be imported from
it:

```toml title="pyproject.toml"
[project]
name = "pyspirv-noise"
version = "0.1.0"
dependencies = ["pyspirv"]

[project.entry-points."pyspirv.modules"]
noise = "noise"

[build-system]
requires = ["hatchling"]
build-backend = "hatchling.build"

[tool.hatch.build.targets.wheel]
packages = ["src/noise"]
```

```py title="src/noise/__init__.py"
from .fbm import fbm
from .value import value_noise

__all__ = ["fbm", "value_noise"]
```

The declared package can also be one inside an ordinary Python package, for a
library that has code of its own beside its shader modules. PySpirv begins at
what the entry point names:

```text
mylib/__init__.py             import os, from .scene import Scene
mylib/scene.py
mylib/shaders/__init__.py     from .shade import tint
mylib/shaders/shade.py
```

```toml title="pyproject.toml"
[project.entry-points."pyspirv.modules"]
mylib = "mylib.shaders"
```

```py
from pyspirv import *
from mylib.shaders import tint
```

A shader project lists its libraries as dependencies and `uv sync` installs
them into its `.venv`, where the compiler — and the editor, for completion —
find them:

```sh
uv add pyspirv-noise                          # or: uv add --editable ../pyspirv-noise
uv sync
swift run pyspirvc clouds.py                  # finds noise in .venv
```

[Examples/modules](https://github.com/NucleantUI/PySpirv/tree/main/Examples/modules)
is such a project: a shader, a local module beside it, and a library in
`packages/pyspirv-noise`.

### Libraries under `pyspirv`

`pyspirv` itself is the compiler's: `from pyspirv import *` is never read
from a file. A library can still live under it, as `pyspirv.stdlib` does,
by declaring the dotted package. It installs into the `pyspirv/` folder of
the stubs, without an `__init__.py` of its own (with `uv_build`, a dotted
`module-name`):

```toml title="pyproject.toml"
[project.entry-points."pyspirv.modules"]
stdlib = "pyspirv.stdlib"

[tool.uv.build-backend]
module-name = "pyspirv.stdlib"
```

```py
from pyspirv import *
from pyspirv.stdlib.fragment.noise import fbm
import pyspirv.stdlib.fragment.sdf as sdf
```

Only the declared package opens: anything else under `pyspirv/` in
site-packages is not a PySpirv module. For the editor to see both the stubs
and the library under one `pyspirv`, install both the usual way, not
editable.

## Errors and source lines

An error inside a module names its file, relative to the folder it was found
in: ``noise/fbm.py, line 12: unknown function `nope` ``. When the shader is
compiled with its file name (`sourceFile:`, or `pyspirvc`), every module
file a compiled statement comes from gets its own `OpString`, and its
statements' `OpLine`s point there.

## From Swift

```swift
// A file on disk: its folder, then the nearest .venv's site-packages.
let shader = try PySpirv.compile(contentsOf: url, target: .nucleantUI)

// Source in memory, its modules from a site-packages folder (a URL or a path):
let shader = try PySpirv.compile(source, target: .nucleantUI, modules: sitePackagesURL)
let shader = try PySpirv.compile(source, target: .nucleantUI, modules: ".venv/lib/python3.13/site-packages")
```

Without `modules:`, a source string can import nothing besides `pyspirv`.

The web previews on this site compile a single source with no modules, so
the examples on this page are not live.

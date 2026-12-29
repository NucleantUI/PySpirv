# Compiling from Python

`pyspirv_builder`, the package that holds the
[build backend](build-backend.md), also compiles a single shader to SPIR-V:
for a project whose own build backend is another one, or for a host that
compiles a shader when it loads it.

```sh
uv add "pyspirv[compiler]"      # or: pip install "pyspirv[compiler]"
```

The `compiler` extra brings [wasmtime](https://pypi.org/project/wasmtime/),
which the compiler runs on. No Swift toolchain is needed.

```python
import pyspirv_builder

shader = pyspirv_builder.compile("look.py", target="graphics", textures_top_down=True)

shader.spirv                # bytes, for vkCreateShaderModule or a .spv file
shader.vertex_entry_point   # "vertex_main"
shader.entry_point          # "fragment_main"
for attribute in shader.vertex_attributes:
    print(attribute.location, attribute.name, attribute.type)   # 0 position float3
for texture in shader.textures:
    print(texture.binding, texture.name, texture.type)          # 4 albedo Texture
for read in shader.class_inputs:
    print(read.binding, read.class_name, read.is_list)          # 3 scene.Placement False
```

## `compile`

`compile(file, *, …)` compiles a `.py` file, `compile_source(source, *, file=None, …)`
one that is text. Both return a `CompiledShader`.

| argument | |
|---|---|
| `target` | `"fragment"` (default), `"compute"` or `"graphics"`; see [Targets](../targets/index.md) |
| `content`, `content_top_down` | `layer()` reads the content image, stored y-up or top-down |
| `textures_top_down` | the `Texture` parameters' images are stored top-down; y-up by default |
| `arguments` | the shader arguments in the order of the host's buffer, `["gain:float", "tint:float4"]` |
| `modules` | modules the shader may import besides the ones found, as sources by dotted name |
| `site_packages` | the folder installed shader libraries are looked for in, in place of the nearest `.venv`'s |
| `file` | `compile_source` only: where the text is from. Its folder is looked in for modules, and errors and the module's line information name it |

| `CompiledShader` | |
|---|---|
| `spirv` | the module, as `bytes` |
| `entry_point` | the entry point's name; for the graphics target the fragment stage's |
| `vertex_entry_point` | the vertex stage's, or `None` |
| `vertex_attributes` | `name`, `type` (`"float3"`) and `location` of each [vertex attribute](../targets/graphics.md#vertex-attributes) |
| `textures` | `name`, `type` and `binding` of each `Texture` or `TextureCube` parameter; the `type` is which of the two, and so which view to bind |
| `class_inputs` | `class_name`, `is_list` and `binding` of each [class input](../targets/compute.md#a-class-as-input) |

The compiler is started once, by the first shader, and kept. Any thread may
compile; they take turns.

## Imports

A shader imports what [`pyspirvc` would find](../language/modules.md#where-modules-are-found):
the modules in its own folder, then the shader libraries installed in the
nearest `.venv` above it. After those come the libraries installed in the
environment Python is running in. Only the files its imports lead to are read.

`modules` come before all of them, for a host with modules of its own:

```python
from importlib.resources import files

shaders = files("myrenderer") / "shaders"
modules = {
    "myrenderer.shaders": (shaders / "__init__.py").read_text(),
    "myrenderer.shaders.light": (shaders / "light.py").read_text(),
}
shader = pyspirv_builder.compile("look.py", target="graphics", modules=modules)
```

An installed library needs no such thing when it declares its modules; see
[Writing a library](../language/modules.md#writing-a-library).

## Errors

A shader that does not compile raises `CompileError`:

```python
try:
    shader = pyspirv_builder.compile("look.py")
except pyspirv_builder.CompileError as error:
    print(error.file, error.line, error.message)
```

`file` is the shader's, or that of the module it imports that has the
mistake. It is `None` for source that is not from a file. `line` counts from 1.
Either can be `None` when the mistake has no line of its own. `str(error)` is
``look.py:12: unknown function `nope` ``.

## Command line

```sh
python -m pyspirv_builder look.py -o look.spv --target graphics --textures-top-down
```

The options are [`pyspirvc`'s](api.md#pyspirvc): `--target`, `--content`,
`--content-top-down`, `--textures-top-down`, `--arg name:kind` and
`--site-packages`. It writes `look.spv` beside the shader when there is no `-o`,
and prints what the host has to bind. A shader that does not compile is printed
as `look.py:12: error: …` with the line under it, and the exit code is 1.

`--optimize` is `pyspirvc`'s alone, as it links in spirv-opt. OpenGL ES 2 output
comes from the [build backend](build-backend.md) and from `pyspirvc`.

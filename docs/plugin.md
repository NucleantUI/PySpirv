# Docs plugin

The previews on this site come from `mkdocs-pyspirv`, an MkDocs plugin in
the repository's [mkdocs-pyspirv/](https://github.com/NucleantUI/PySpirv/tree/main/mkdocs-pyspirv)
folder. It registers four code fences with
[pymdownx.superfences](https://facelessuser.github.io/pymdown-extensions/extensions/superfences/)
and ships the runtime: the compiler and decompiler as WebAssembly, naga as
WebAssembly, and a small WebGPU renderer.

## Fences

````md
```pyspirv
def main(uv: float2) -> float4:
    return float4(uv, 0.0, 1.0)
```
````

| fence | renders |
|---|---|
| ```` ```pyspirv ```` | the highlighted code, then the live preview under it |
| ```` ```pyspirv-preview ```` | the preview only |
| ```` ```pyspirv-edit ```` | a Monaco editor beside the preview, recompiling as you type |
| ```` ```pyspirv-api ```` | not a preview: a table of one installed PySpirv module's public functions and constants, with signatures and the first paragraph of each docstring, read from its source at build time. `module="pyspirv.stdlib.fragment.sdf"` names it; the [standard library](stdlib/index.md) pages are made of them |
| ```` ```pyspirv-convert ```` | a GLSL editor beside the PySpirv it decompiles to, as on [GLSL to PySpirv](convert.md); the body is GLSL. Its toolbar pastes the clipboard into the GLSL editor and copies the PySpirv out; `pyspirv-edit` blocks have the same pair for their editor, so a conversion can be carried to the [Playground](playground.md) in two clicks |

Options go on the fence line as `key="value"`:

| option | meaning |
|---|---|
| `file="Examples/plasma.py"` | take the source from a file (relative to `mkdocs.yml`) instead of the fence body |
| `modules="Examples/imports"` | a folder whose `.py` files the source can import, as the modules beside a shader file (`palette.py` is `palette`, `shapes/star.py` is `shapes.star`); see [Modules in previews](#modules-in-previews) |
| `examples="Examples/shadertoy/opengl"` | `pyspirv-convert` only: a folder whose `.glsl` files fill a picker; the first one is the initial source when the body is empty |
| `args="gain:float=1.5, tint:float4=1 0.6 0.2 1, mins:floatArray=0.2 0.5"` | `ShaderArgument`s: name, kind (`float` … `float4`, `floatArray`, `float2Array` … `float4Array`) and the values to pass, an array's one element after another. Without it the preview declares them off the entry points' parameters — everything that is not a built-in input or a varying — and passes 1s; a `pyspirv-edit` block's toolbar has a field per argument, taking its values as they are written here |
| `content="img/card.png"` | the image `layer()` reads, relative to the site root; a test card when omitted |
| `target="graphics"` | override the target. A module that defines a `vertex` and a `fragment` stage is compiled as a vertex + fragment pair and drawn; anything else is a `compute` shader. The preview reads that off the source, and off every edit in a `pyspirv-edit` block, so the option is only for forcing it |
| `vertices="6" instances="3"` | the draw call for a graphics target. `vertices` defaults to the length of the list the vertex stage indexes with `vertex_index` — 3 when it indexes none — and `instances` to 1. A `pyspirv-edit` block's toolbar offers both for a graphics module |
| `height="360"` | the preview's height (the editor's, in `pyspirv-edit`): pixels, or any CSS length such as `calc(100vh - 12rem)` |
| `aspect="16:9"` | size the preview by its width and this ratio instead of `height`; in `pyspirv-edit` the toolbar offers 16:9, 4:3, 1:1 and fill |
| `layout="horizontal"` | `pyspirv-edit` only: the initial layout — `horizontal` (editor and preview side by side), `vertical` (preview above the editor) or `auto` (default: by screen width). The block's toolbar lets the reader switch, and remembers the choice in the browser |
| `debounce="1000"` | `pyspirv-edit` only: milliseconds of typing pause before a recompile (default 1000; 700 in `pyspirv-convert`) |
| `title="…"` `linenums="1"` `hl_lines="2 3"` | passed to the code block |

## Setup

```yaml title="mkdocs.yml"
plugins:
  - search
  - pyspirv
```

```sh
uv sync --group docs           # mkdocs-material and the plugin, editable
python3 scripts/build_wasm.py  # pyspirv.wasm and naga.wasm into the plugin's assets
uv run mkdocs serve
```

The plugin adds `pymdownx.superfences` if missing, copies its assets to
`assets/pyspirv/` in the site (with a content hash on their URLs, so a
deploy is not served from a browser's cache) and injects a
`window.PySpirvConfig` with the paths; `assets_dir`, `monaco_url` and
`glslang_url` are its settings.

## Modules in previews

A preview can import two kinds of modules:

- **Libraries installed where MkDocs runs.** At build time the plugin finds
  every package declared under the `pyspirv.modules` entry point in its own
  environment, as `pyspirvc` finds them in a site-packages folder, and
  writes their sources to `assets/pyspirv/modules.json`. Every preview,
  `pyspirv-edit` blocks and the [Playground](playground.md) included, can
  import them. This site's docs dependency group installs
  [pyspirv-stdlib](stdlib/index.md), so `from pyspirv.stdlib… import`
  works in any block.
- **A fence's own modules**, from the folder its `modules=` option names,
  carried in that block alone.

Before each compile, the runtime hands both sets to `pyspirv.wasm`
(`pyspirv_clear_modules`, then `pyspirv_add_module` per module), and the
compiler links what the source uses, as it does on disk.

## How a preview runs

1. `pyspirv.wasm` — the Swift package `PySpirvWasm/` built as a WASI
   reactor with the wasm Swift SDK — compiles the source to SPIR-V for the
   compute target, or the graphics target when the fence asks for it or the
   module defines both stages, with `content=1` when the source calls
   `layer()` and the declared arguments.
2. `naga.wasm` — the Rust crate `NagaWasm/` — splits the combined image
   sampler `layer()` uses into a texture and a sampler (naga's SPIR-V
   frontend takes `OpSampledImage` but not a sampled-image global), then
   translates SPIR-V to WGSL.
3. WebGPU runs the compute shader over an `rgba8unorm` storage texture the
   size of the canvas and blits it, feeding `Uniforms` (time, frame,
   resolution, pointer) every frame; a graphics module is drawn straight
   into the canvas with alpha blending.

Both modules load once per page, lazily, when the first preview scrolls into
view. `pyspirv.wasm` is around 13 MB (4.7 MB gzipped): Swift's Foundation
comes along, minus ICU's data tables, which the build stubs out.

A `pyspirv-convert` block goes the other way. glslang, built to wasm by the
[@webgpu/glslang](https://www.npmjs.com/package/@webgpu/glslang) package and
fetched from `glslang_url`, compiles the GLSL (wrapped in NucleantVulkan's
fragment layout when it is a ShaderToy `mainImage`) to SPIR-V with debug
names, and `pyspirv.wasm`'s `pyspirv_decompile` export — the
`Spirv2PySpirv` library — turns that into Python.

## Limits

WebGPU differs from Vulkan in a few places the compiler does not paper over:
no push constants (so no fragment target), no `isnan` / `isinf`, no 16-bit
integers, no derivatives in compute. A preview that hits one shows the
translation error in its frame. `half` works when the adapter offers
`shader-f16`.

# Getting started

## Add the package

PySpirv is a Swift package with one library product, `PySpirv`, and one
executable, `pyspirvc`. It builds for macOS 14+ and iOS 17+.

```swift title="Package.swift"
dependencies: [
    .package(url: "https://github.com/NucleantUI/PySpirv.git", branch: "main"),
],
targets: [
    .target(name: "MyApp", dependencies: [
        .product(name: "PySpirv", package: "PySpirv"),
    ]),
]
```

## Compile a shader

```swift
import PySpirv

let source = """
    def main(uv: float2, time: float) -> float4:
        return float4(uv, 0.5 + 0.5 * sin(time), 1.0)
    """

let shader = try PySpirv.compile(source)                             // fragment stage, NucleantVulkan's layout
let compute = try PySpirv.compile(source, target: .nucleantUI)  // compute stage, NucleantUI's layout

shader.spirv        // [UInt32] for vkCreateShaderModule
shader.bytes        // the same words as Data, e.g. for a .spv file
shader.entryPoint   // "main"
```

Source embedded in a Swift multi-line string may be indented as a block; the
compiler strips the shared indentation. Errors are `PySpirvError` values
whose description reads `line 7: …` with the 1-based Python line.

## In NucleantUI

`ShaderFunction(pyspirv:)` goes wherever a `ShaderFunction` goes:

```swift
import NucleantUI
import PySpirv

Shader(ShaderFunction(pyspirv: source))                    // a full-view shader
Text("Hello").shader(ShaderFunction(pyspirv: effect))      // an effect over a view: layer(uv)
Shader(ShaderFunction(pyspirv: tinted), arguments: [       // ShaderArguments by name
    .color("tint", .orange), .float("strength", 0.45),
])
VertexShader(VertexShaderFunction(pyspirv: glow), vertices: 6, instances: n, arguments: […])
```

The [Compute](targets/compute.md) and [Graphics](targets/graphics.md) target
pages describe what `main` can take in each case.

## The command line

```sh
swift run pyspirvc shader.py -o shader.spv
swift run pyspirvc effect.py --target compute --content-top-down -o effect.spv
swift run pyspirvc glow.py --target graphics --arg touches:floatArray --arg glowSeconds:float
```

| flag | meaning |
|---|---|
| `--target fragment` (default) | NucleantVulkan's `NucleantShader` fragment layout |
| `--target compute` | NucleantUI's `Shader` view: a compute stage writing a storage image |
| `--target graphics` | NucleantUI's `VertexShader` view: vertex + fragment in one module |
| `--content` | the shader may call `layer()`, reading the content image stored y-up |
| `--content-top-down` | the shader may call `layer()`, reading the content image stored top-down — NucleantUI (0.0.3 and later) hands a module every image so, the view under `.shader(_:)` included |
| `--arg name:kind` | a `ShaderArgument`; kinds are `float` `float2` `float3` `float4` `floatArray` |

The output validates with `spirv-val --target-env vulkan1.0` and can be
shrunk further with `spirv-opt --target-env=vulkan1.0 -O`.

## Editor support

The repository is also the `pyspirv` Python package: typed stubs for every
type and builtin, generated from the same table the compiler implements. With
it installed, `from pyspirv import *` gives completion and type checking in
any Python editor; the compiler ignores the import.

```sh
uv pip install -e path/to/PySpirv        # or: uv add --editable path/to/PySpirv
```

## Try it here

The [Playground](playground.md) compiles what you type with the same compiler,
running as WebAssembly in your browser, and draws it with WebGPU. Each
[example](examples/index.md) page ends with its live result.

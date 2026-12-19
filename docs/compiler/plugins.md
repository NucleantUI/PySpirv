# Package plugins

Two SwiftPM plugins compile a package's shaders to SPIR-V ahead of time, so
nothing has to compile them at runtime. Both read `pyspirv.toml` at the
root of the package and run [`pyspirvc`](api.md#pyspirvc) once per section.

| plugin | when | writes |
|---|---|---|
| `PySpirvBuildPlugin` | every build of the target it is applied to, again whenever a source, a module it may import or the config changes | each section's `.spv` into the build, where it is one of the target's resources (`Bundle.module`) |
| `PySpirvCommandPlugin` | `swift package pyspirv-compile [section]...` | each section's `.spv` to its `output` path in the package |

## `pyspirv.toml`

```toml title="pyspirv.toml"
# Where imported shader libraries are installed, for every section (optional;
# by default the site-packages of the nearest .venv above each source).
site-packages = ".venv/lib/python3.13/site-packages"

[clouds]
source = "Shaders/clouds.py"
output = "Resources/clouds.spv"      # default: <section>.spv
target = "compute"                   # fragment (default) | compute | graphics
content-top-down = true              # pyspirvc --content-top-down (or content = true: --content)
textures-top-down = true             # pyspirvc --textures-top-down: the `Texture` parameters, top-down
arguments = ["gain:float", "tint:float4"]   # pyspirvc --arg, in order
optimize = ["-O"]                    # pyspirvc --optimize: spirv-opt passes, in order
# format = "gles2"                   # pyspirvc --format: spirv (default) or gles2, OpenGL ES 2
```

Each `[section]` is one shader. Paths are relative to the file. The keys
are `pyspirvc`'s options: `target`, `content`, `content-top-down`,
`textures-top-down`, `arguments` and `optimize` mean what `--target`,
`--content`, `--content-top-down`, `--textures-top-down`, `--arg` and
`--optimize` do; `site-packages` is
`--site-packages`, and like it, only the packages that declare a
`pyspirv.modules` entry point can be imported from it (see
[Modules](../language/modules.md)). A module beside the source is always
importable. The build plugin uses only the file name of `output`.
`content-top-down` is the one for NucleantUI's `.shader(_:)`: it hands a
module the view top-down, as it is stored, and `layer(uv)` then reads it
upright; with `content` alone it reads that view upside down.
Likewise `textures-top-down` for the [textures](../targets/compute.md#textures)
it binds: every `Texture` parameter is one, bound from 4 in the order the
source declares them, and read y-up unless `textures-top-down` is set.
`format = "gles2"` writes [OpenGL ES 2](gles2.md) instead of SPIR-V: a
`.vert` and a `.frag` named after `output`, or with `single-file = true` one
file holding both, `<section>.glsl` by default; its other
[options](gles2.md#options) name what the stages declare. `optimize` does not
apply to it.
The same table, in a Python project, is read by the
[Python build backend](build-backend.md).

### `[globals]`

When several shaders share their settings, a `[globals]` table holds them
once. Every section starts from it, and a key the section sets itself
replaces the global one:

```toml title="pyspirv.toml"
[globals]
format = "gles2"
single-file = true
target = "compute"
uv-varying = "tex_coord0"
arguments = ["t:float"]

[ripple]
source = "Shaders/ripple.py"

[tint]
source = "Shaders/tint.py"
arguments = ["tint:float4"]          # replaces the global arguments: no `t`
```

`[globals]` takes any section key but `source` and `output`, which are each
shader's own. A key's whole value is replaced, an array included. A global
that does not apply to a section's format is left out of it: a section that
sets `format = "spirv"` does not get the gles2 keys, and a gles2 one does not
get `optimize`. A mistake in a global is reported at its line in `[globals]`.
`globals` is not a shader name.

Only the TOML this needs is read: tables, `#` comments, and keys holding
strings, `true` / `false` or arrays of strings.

## Build plugin

```swift title="Package.swift"
dependencies: [
    .package(url: "https://github.com/NucleantUI/PySpirv.git", .upToNextMinor(from: "0.0.1")),
],
targets: [
    .executableTarget(
        name: "App",
        exclude: ["Shaders"],   // the .py files are the plugin's input, not resources
        plugins: [.plugin(name: "PySpirvBuildPlugin", package: "PySpirv")]
    ),
]
```

```swift
let url = Bundle.module.url(forResource: "clouds", withExtension: "spv")!
let words = try Data(contentsOf: url).withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
```

A shader that does not compile fails the build with
`path/to/shader.py:12: error: …`, which Xcode and editors link to the line.
`pyspirvc` is built for the host from source, as part of the same build.

## Command plugin

```sh
swift package --allow-writing-to-package-directory pyspirv-compile          # every section
swift package --allow-writing-to-package-directory pyspirv-compile clouds   # just these
```

For `.spv` files that are committed, or shipped by something other than
SwiftPM. Without `--allow-writing-to-package-directory`, SwiftPM asks first.

[Examples/precompiled](https://github.com/NucleantUI/PySpirv/tree/main/Examples/precompiled)
is a package that uses both: a shader that imports a module beside it, and
two of the repository's other examples, one of them a vertex + fragment pair.

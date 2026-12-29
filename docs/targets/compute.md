# Compute target

`.computeImage(ComputeImageInterface)` — `.nucleantUI` — compiles
`main` as a compute stage that writes one pixel per invocation into an
`rgba8` storage image. It is what NucleantUI's `Shader` view and
`.shader(_:)` effect run, and what the previews on this site run.

| parameter      | type     | source |
|----------------|----------|--------|
| `uv`           | `float2` | `frag_coord / resolution`, y-up |
| `frag_coord`   | `float2` | pixel centre, y-up (ShaderToy's `fragCoord`) |
| `pixel`        | `int2`   | store location, y-down |
| `time`         | `float`  | `Uniforms.timeInfo.x` |
| `time_delta`   | `float`  | `Uniforms.timeInfo.y` |
| `frame`        | `int`    | `Uniforms.timeInfo.z` |
| `resolution`   | `float2` | `imageSize(uOutput)` |
| `mouse`        | `float2` | `Uniforms.mouseInfo.xy`, y flipped |
| `mouse_click`  | `float2` | `Uniforms.mouseInfo.zw`, y flipped |
| *argument*     | `float` / `float2` / `float3` / `float4` / `FloatArray` / `Float2Array` … `Float4Array` | the `ShaderArgument` of that name |
| *texture*      | `Texture` | the image bound for it — see [Textures](#textures) |
| *texture*      | `TextureCube` | the cube map bound for it — see [Cube maps](#cube-maps) |
| *any name*     | a module class | the [class input](#a-class-as-input), read whole |
| *any name*     | `list[` a module class `]` | the [list input](#a-list-of-a-class-as-input), read an element at a time |

## Bindings

Descriptor set 0, local size 8 × 8:

| binding | resource |
|---|---|
| 0 | `writeonly image2D` rgba8, the output |
| 1 | `Uniforms { vec4 timeInfo; vec4 res; vec4 mouseInfo; }`, std140 |
| 2 | `sampler2D` of the view under the effect — only with `samplesContent: true`; enables `layer()` |
| 3 | `readonly buffer { float data[]; }` — only with arguments; or the first [class input](#a-class-as-input) or [list input](#a-list-of-a-class-as-input), at `inputBinding` |
| 4 and up | `sampler2D` per `Texture` parameter and `samplerCube` per `TextureCube`, in the order `main` declares them (or at the binding a listed `ShaderTexture` gives) |
| after those | each [further class or list input](#several-class-inputs) |

The argument buffer starts with an `(offset, count)` float pair per argument,
then the values, an array's elements packed one after another; `a[i]` on an
array clamps to the ends.

## Effects: `layer()`

Under a `.shader(_:)` effect the shader reads the view it is applied to with
`layer(p)`, sampled at `p` in `uv` space with explicit LOD 0:

```pyspirv file="Examples/compute/effect_ripple.py"
```

The previews use a test card as the content image; the [Effects](../examples/effects.md)
page shows the whole gallery.

## Arguments

```swift
let interface = ComputeImageInterface.nucleantUI(
    samplesContent: false,
    arguments: [("gain", .float), ("tint", .float4), ("mins", .floatArray)]
)
let shader = try PySpirv.compile(source, target: .computeImage(interface))
```

In NucleantUI the same declaration comes from the `ShaderArgument`s
handed to `Shader(_:arguments:)`; `main` takes them by name:

```pyspirv file="Examples/compute/arguments.py" args="gain:float=1.5, tint:float4=1 0.6 0.2 1, mins:floatArray=0.2 0.5 0.9 0.4"
```

An argument name that is also a built-in input is an error.

## A class as input

A `main` parameter typed as one of the module's classes is an input the
host writes, read whole from a storage buffer at `inputBinding` (3 by
default):

```py
class Look:
    color_a: float4
    color_b: float4
    intensity: float

def main(uv: float2, look: Look) -> float4:
    return float4(mix(look.color_a.xyz, look.color_b.xyz, uv.x) * look.intensity, 1.0)
```

The host writes the fields in order, each at its std430 offset: a `float`
or `int` on 4 bytes, a `float2` on 8, a `float3` on 16 (12 long, so a scalar
after it fills its fourth slot), a `float4` on 16; a nested class aligns to
its widest field, a fixed-size list's elements are each rounded up to their
alignment, a matrix is a list of its columns. `Look` above is `color_a` at
0, `color_b` at 16, `intensity` at 32. A `bool` or 16-bit field cannot be
read from a buffer and is refused.

It may sit beside arguments only at another binding — set `inputBinding` —
since both default to 3. In NucleantUI it is what a `ShaderInput` packs:
each value's `pack(into:)` puts itself at its std430 offset, so a model
packing the same fields in the same order matches.

## Several class inputs

A shader can take several, each its own buffer, so what the host writes at
different times does not have to share one. In a
[graphics](graphics.md) pair the scene's matrices can change with every draw
while the material's values stay:

```py
class Placement:
    view_projection: float4x4
    model: float4x4

class Look:
    tint: float4
    cutoff: float

class Seen:
    position: float4
    uv: float2

def vertex(position: float3, texcoord: float2, placement: Placement) -> Seen:
    return Seen(placement.view_projection * placement.model * float4(position, 1.0), texcoord)

def fragment(s: Seen, look: Look, albedo: Texture) -> float4:
    color = albedo(s.uv) * look.tint
    if color.a < look.cutoff:
        discard()
    return color
```

**Bindings.** The first class is at `inputBinding`, 3 by default. Each further
one takes the next binding above everything else the shader binds, its textures
included. They count in the order they are declared, the vertex stage's first:
above, `Placement` is at 3, `albedo` at 4 and `Look` at 5. A second texture
would move `Look` to 6, so read the binding from what the compiler reports
rather than writing it down. `pyspirvc` prints it, `CompiledShader.classInputs`
has it in Swift, and in the module the struct in each buffer has its class's
name:

```text
  class input at binding 3: Placement
  class input at binding 5: Look
```

A class imported from another module keeps that module's name in front,
however it was imported: `from scene import Placement` is `scene.Placement` in
all three places.

**One class is one buffer.** Parameters of the same class, in either stage and
under any name, read the same one. A `Light` and a `list[Light]` are two.

## A list of a class as input

A `main` parameter typed as a list of one of the module's classes is a
class input too: the class's elements one after another in the buffer,
`readonly buffer ShaderInput { Step value[]; }`, as many as the host writes.

```py
class Step:
    color: float4
    flags: uint

def main(uv: float2, steps: list[Step]) -> float4:
    total = float4(0.0)
    for i in range(len(steps)):
        if (steps[i].flags & 1) != 0:
            total += steps[i].color
    return total
```

The host writes each element at the class's std430 stride, its size rounded
up to its alignment: `Step` above is 20 bytes aligned to 16, so the steps
are 32 bytes apart — `color` at 0, `flags` at 16, then 12 bytes of padding.
`steps[i]` reads one element, clamped to the ends and zero when the list is
empty, as an [array argument](#arguments) does; `len(steps)` is how many
whole elements the buffer bound there holds, so a host that binds more than
it writes sees the rest as elements too.

The list is read where it is, never copied: it cannot be stored in a
variable or assigned to, and a function taking a `list[Step]` reads the same
buffer when it is handed the list. Both stages of a
[graphics](graphics.md) pair can take it, as they can the class input —
`Examples/step_sequencer/step_sequencer.py` draws a step sequencer's 64 pads
as one instanced draw, the vertex stage reading `steps[instance_index]`.

## Textures

Besides the content image, a shader can sample images the host binds by name.
A texture is a `main` parameter typed `Texture`, and the body uses it as a
callable:

```py
def main(uv: float2, blend: float, a: Texture, b: Texture) -> float4:
    s = float2(a_size)                     # pixel size, int2
    return mix(a(uv), b(uv + float2(1.0 / s.x, 0.0)), blend)
```

`a(p)` samples at `p` in `uv` space, at the full-size image, as `layer(p)`
does. `a_size` is that image's size in pixels.

### Mipmaps

Two more forms read an image's smaller levels:

| call | reads |
|---|---|
| `a(p)` | level 0, the full-size image |
| `a(p, lod)` | the level `lod`, a `float`: 0 the full size, 1 half of it, 2.5 between two levels if the sampler blends them |
| `a(p, dx, dy)` | the level that fits how fast `p` changes from one pixel to the next: `dx` along x and `dy` along y, both `float2` |

The last one is what a textured surface wants, and in a fragment stage the
derivatives are the two gradients:

```py
class Seen:
    position: float4
    uv: float2

def vertex(position: float3, texcoord: float2) -> Seen:
    return Seen(float4(position, 1.0), uv=texcoord)

def fragment(uv: float2, albedo: Texture) -> float4:
    return albedo(uv, dfdx(uv), dfdy(uv))
```

The GPU then picks the level, and filters along a slanted surface where the
sampler is anisotropic, as it does for `texture(albedo, uv)` in GLSL. Take the
derivatives outside any `if`: the sampling itself can stand inside one.

A compute stage has no derivatives, so it works out the gradients or the level
itself. A vertex stage does too.

The levels are the host's to provide. In Vulkan the image and its view hold
them, and the sampler's `maxLod` lets them be read: at 0 every form reads
level 0.

### Cube maps

A parameter typed `TextureCube` is a cube map: a sky, or the light and the
reflections of an environment. It is sampled in a direction, a `float3` of any
length:

```py
def reflection(environment: TextureCube, view: float3, normal: float3, roughness: float) -> float3:
    levels = log2(float(environment_size.x))
    return environment(reflect(view, normal), roughness * levels).rgb
```

| call | reads |
|---|---|
| `sky(d)` | what lies in the direction `d`, at level 0 |
| `sky(d, lod)` | the level `lod`, as rough reflections do |
| `sky(d, dx, dy)` | the level that fits how fast `d` changes, both gradients `float3`: `sky(d, dfdx(d), dfdy(d))` in a fragment stage |

`sky_size` is the size of one face, an `int2`.

It is bound and counted with the other textures. The host binds a cube view,
`VK_IMAGE_VIEW_TYPE_CUBE`, over six layers in Vulkan's order: +x, -x, +y, -y,
+z, -z. `CompiledShader.textures` says which bindings take one. A direction
has no way up, so `texturesAreTopDown` changes nothing here.

NucleantUI hands its shaders 2D images only, so cube maps are for a host that
binds its own.

### Handing a texture to a function

A texture is passed to other functions like any other parameter: a `def` or
lambda taking a `Texture` or a `TextureCube` samples and measures whichever
texture of that type it is handed, under its own name, and can pass it on again. Each function is compiled once
per texture it is called with.

```py
def blur(t: Texture, p: float2) -> float4:
    d = float2(1.0) / float2(t_size)
    return (t(p - d) + t(p + d)) * 0.5

def main(uv: float2, a: Texture, b: Texture) -> float4:
    return blur(a, uv) * blur(b, uv)
```

A texture is a handle, not a value: it cannot be stored or returned, and
reading `a` without calling it or passing it is an error that says how to
sample it.

### How textures are bound

The `Texture` and `TextureCube` parameters are the textures: nothing else
declares them. Each gets the next binding from 4, in the order `main` declares them, so `a` above
is at 4 and `b` at 5, and the host binds its images in that order.

By default `a(p)` reads the image at `p` as stored, y-up, as OpenGL and
Vulkan sample. When the host stores its images top-down, as NucleantUI's
`RenderTexture`s are, `texturesAreTopDown` reads them at `(p.x, 1 - p.y)`, so
they are upright:

```swift
let interface = ComputeImageInterface.nucleantUI(
    samplesContent: false,
    arguments: [("blend", .float)],
    texturesAreTopDown: true
)
```

It is `--textures-top-down` for `pyspirvc` and `textures-top-down = true` in a
[`pyspirv.toml`](../compiler/plugins.md#pyspirvtoml) section. A host with
another layout lists its textures instead, each with its own binding and
orientation, `textures: [ShaderTexture(name: "a", binding: 7, isTopDown: false)]`,
and `kind: .cube` for a cube map; then only those are textures. A texture name that is also an input or an
argument is an error.

In NucleantUI the images are the `RenderTexture`s handed to the view or
effect, in the same order:

```swift
Shader(mix, arguments: [.float("blend", t)], textures: [.init("a", layerA), .init("b", layerB)])
content.shader(effect, textures: [.init("noise", noise)])
```

The graphics target takes textures the same way, in either stage. The
previews on this site have no textures to bind.

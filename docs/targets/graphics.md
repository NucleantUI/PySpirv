# Graphics target

`.graphics(GraphicsInterface)` — `.nucleantUIGraphics` — compiles one
module with two entry points for NucleantVulkan's `VertFragShaderNode`, as
NucleantUI's `VertexShader` view drives it. `CompiledShader.entryPoint`
names the fragment stage, `vertexEntryPoint` the vertex stage: `fragment_main`
and `vertex_main` for `def fragment` and `def vertex`. Not the Python names —
`vertex` and `fragment` are keywords in Metal, and MoltenVK keeps a module's
entry-point names when it translates it.

`vertex` returns a `class` whose first field is the `float4` position
(y-up clip space, as in OpenGL — the wrapper flips it for Vulkan); every
other field is a varying, which `fragment` takes by name like any other input
— or all at once, as a parameter of the vertex stage's class, its position
then the fragment's own (`gl_FragCoord`):

```py
def fragment(g: Glow, time: float) -> float4:
    return float4(float3(mod(g.seed + time, 1.0)), smoothstep(0.5, 0.0, distance(g.local, float2(0.5))))
```

```py
class Glow:
    position: float4
    local: float2
    seed: float

def vertex(vertex_index: int, instance_index: int, touches: FloatArray) -> Glow:
    t = instance_index * 3
    corner = QUAD[vertex_index]
    return Glow(float4(float2(touches[t], touches[t + 1]) + corner * 0.25, 0.0, 1.0),
                local=corner * 0.5 + 0.5, seed=touches[t + 2])

def fragment(local: float2, seed: float, time: float) -> float4:
    return float4(float3(mod(seed + time, 1.0)), smoothstep(0.5, 0.0, distance(local, float2(0.5))))
```

## Inputs

The vertex stage has `vertex_index`, `instance_index` and its
[vertex attributes](#vertex-attributes) besides the uniforms and the
arguments; the fragment stage has `uv`, `frag_coord`, `pixel`,
`front_facing` and `point_coord` besides those. A varying may shadow a built-in input (`uv` for
a quad's own coordinate is common), but not an argument.

| parameter | vertex | fragment |
|---|---|---|
| any other name: a [vertex attribute](#vertex-attributes) | ✓ | |
| `vertex_index` `instance_index` (`int`) | ✓ | |
| `time` `time_delta` `frame` `resolution` `mouse` `mouse_click` | ✓ | ✓ |
| *arguments* | ✓ | ✓ |
| *textures* (`Texture`, `TextureCube`) | ✓ | ✓ |
| [class inputs](compute.md#a-class-as-input) and [list inputs](compute.md#a-list-of-a-class-as-input), [one or several](compute.md#several-class-inputs) | ✓ | ✓ |
| `uv` `frag_coord` `pixel` `front_facing` [`point_coord`](#points) | | ✓ |
| varyings, by name — or the vertex stage's class, whole | | ✓ |

Bindings match the compute target: `Uniforms` at set 0 binding 1, the
content image at binding 2 with `samplesContent`, the argument buffer at
binding 3, and named [textures](compute.md#textures) at 4 and up. A texture
is one uniform that either stage may declare: the `Texture` and
[`TextureCube`](compute.md#cube-maps) parameters of both stages are one set, bound in the order their names first appear, the
vertex stage's first. The first class input is at binding 3, the others
[after the textures](compute.md#several-class-inputs). A texture may have the
name of a vertex attribute or a varying, `normal` for a normal map: the
annotation says which one a parameter is.

`discard()` and the derivatives (`dfdx`, `dfdy`, `fwidth`) work in
`fragment` and in any function it calls. Where `vertex` reaches one, it is an
error at that line. `a(uv)` samples a texture at its full size in both stages;
`a(uv, dfdx(uv), dfdy(uv))` reads its [mipmaps](compute.md#mipmaps).

## Vertex attributes

A parameter of `vertex` that is none of the above is read from the host's
vertex buffers. This is a mesh out of a glTF file:

```py
class Scene:
    view_projection: float4x4
    model: float4x4


class Seen:
    position: float4
    uv: float2
    normal: float3


def vertex(position: float3, normal: float3, texcoord: float2, scene: Scene) -> Seen:
    world = scene.model * float4(position, 1.0)
    return Seen(scene.view_projection * world, uv=texcoord,
                normal=(scene.model * float4(normal, 0.0)).xyz)


def fragment(uv: float2, normal: float3, albedo: Texture) -> float4:
    color = albedo(uv, dfdx(uv), dfdy(uv))
    if color.a < 0.5:
        discard()
    return float4(color.rgb * max(normalize(normal).z, 0.0), color.a)
```

**Locations follow the parameters.** The first attribute is at location 0, the
next at 1, whatever other inputs stand between them: here `position` 0,
`normal` 1, `texcoord` 2. In the module each is an `Input` variable of
`vertex_main` with that `Location` and the parameter's name as its `OpName`, so
a host can match its buffers by either.

**The type is the shader's side of the vertex format.** An attribute is a
`float`, `int` or `uint`, or a vector of 2 to 4 of them, and needs its
annotation. A `float4` takes any float, `UNORM` or `SNORM` format
(`R8G8B8A8_UNORM` for a colour), a `uint4` a `UINT` one (`R8G8B8A8_UINT` for
joints), an `int2` a `SINT` one. A matrix is passed as its columns.

**The rest is the host's.** Buffer bindings, strides, offsets and the input
rate are pipeline state the module says nothing about: a per-instance
attribute is written like any other.

`pyspirvc` prints the attributes of what it compiles, and
`CompiledShader.vertexAttributes` has them in Swift:

```text
mesh.spv: 1001 words
  vertex attribute at location 0: position float3
  vertex attribute at location 1: normal float3
  vertex attribute at location 2: texcoord float2
```

!!! warning "A misspelled input is an attribute"
    `vertex_indx: int`, or an argument missing from `arguments`, compiles as a
    vertex attribute the host never feeds. If a vertex stage draws nothing,
    look at the printed attributes first.

A host whose locations are fixed lists them, and then `vertex` may take those
and no others:

```swift
var interface = GraphicsInterface.nucleantUI
interface.vertexAttributes = [
    ShaderVertexAttribute(name: "position", type: .float(3), location: 0),
    ShaderVertexAttribute(name: "texcoord", type: .float(2), location: 5),
]
let shader = try PySpirv.compile(source, target: .graphics(interface))
```

## Writing the depth

A fragment has the depth of its triangle. To give it another, `fragment`
returns a `class`: the pixel color first, then `depth`:

```py
class Placement:
    view_projection: float4x4

class Seen:
    position: float4
    uv: float2
    world: float3

class Painted:
    color: float4
    depth: float

def vertex(position: float3, texcoord: float2, placement: Placement) -> Seen:
    return Seen(placement.view_projection * float4(position, 1.0), uv=texcoord, world=position)

def fragment(s: Seen, height: Texture, placement: Placement) -> Painted:
    under = s.world - float3(0.0, 0.0, height(s.uv).x * 0.1)
    clip = placement.view_projection * float4(under, 1.0)
    return Painted(float4(s.uv, 0.0, 1.0), depth=clip.z / clip.w)
```

It is the value the depth test compares and the depth buffer keeps, Vulkan's: 0
at the near plane, 1 at the far one. In the module it is `BuiltIn FragDepth`,
with the execution mode `DepthReplacing`. A stage that returns a `float4` has
neither, and the depth of its triangle is `position.z` of the vertex stage's
class.

A stage that writes its depth runs for hidden fragments too, since the GPU
cannot know the depth before. If it only ever moves one way, say so with the
field's name, and the GPU can drop them first:

| field | the depth written is |
|---|---|
| `depth` | anything |
| `depth_greater` | the triangle's or greater, as for a surface seen below its mesh |
| `depth_less` | the triangle's or less |

Writing a depth on the other side of what the name says is undefined in Vulkan.

## Points

Drawn as a point list, each vertex is a square of `point_size` pixels, a
`float` field of the class `vertex` returns. In `fragment`, `point_coord` says
where in the square a pixel is, from 0 to 1 and y-up as `uv` is:

```py
class Star:
    position: float4
    point_size: float
    color: float4

def vertex(position: float3, color: float4, size: float) -> Star:
    return Star(float4(position, 1.0), point_size=size, color=color)

def fragment(s: Star, point_coord: float2) -> float4:
    if distance(point_coord, float2(0.5)) > 0.5:
        discard()
    return s.color
```

In the module they are `BuiltIn PointSize` and `BuiltIn PointCoord`.
`point_size` is a varying as well, so `fragment` can read it. Vulkan leaves the
size of a point undefined if the vertex stage gives none, and needs the
device's `largePoints` feature for any size but 1.

!!! note "Previews on this site"
    WebGPU has no point size and no point coordinate, so a preview that uses
    them shows the translation error instead of a picture.

## In Swift

```swift
let touches: [(name: String, kind: ShaderArgumentKind)] = [("touches", .floatArray), ("glowSeconds", .float)]
let shader = try PySpirv.compile(source, target: .graphics(.nucleantUI(arguments: touches)))
// shader.vertexEntryPoint == "vertex_main", shader.entryPoint == "fragment_main"
```

```swift
VertexShader(VertexShaderFunction(pyspirv: source), vertices: 6, instances: touches.count, arguments: [
    .floatArray("touches", values), .float("glowSeconds", 2.0),
])
```

The [Instanced glow](../examples/graphics.md) example is the whole module,
drawn live. A module with both stages needs nothing said about it: the docs'
previews and the [Playground](../playground.md) compile it as a graphics
target on sight, draw the vertices its `vertex_index` list holds, and take
its arguments from what the two stages ask for. What no source can say — how
many instances to draw, and what the arguments hold — the Playground's
toolbar asks for.

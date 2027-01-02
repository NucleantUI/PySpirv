//
//  GraphicsInterface.swift
//  PySpirv
//
//  The vertex + fragment contract of NucleantVulkan's `VertFragShaderNode` /
//  NucleantUI's `VertexShader` view. One Python module defines both
//  stages and compiles to one SPIR-V module with two entry points:
//
//      class Varyings:
//          position: float4      # clip space, y-up; the first member is the position
//          uv: float2            # everything after it is interpolated into `fragment`
//
//      def vertex(vertex_index: int, instance_index: int) -> Varyings: ...
//      def fragment(uv: float2, time: float) -> float4: ...
//
//  A field `point_size` is also the size of the point a vertex draws, and
//  `fragment` may return a class to write its depth (`StageOutputs`).
//
//  The vertex stage reads the host's vertex buffers through its attributes,
//  the parameters that are nothing else (`ShaderVertexAttribute`); one that
//  has none is driven by `vertex_index` / `instance_index` alone. Everything
//  else comes from the same `Uniforms` block and argument buffer the compute
//  target uses. Shader space stays y-up as in the compute target — the
//  wrapper flips the position into Vulkan's y-down clip space, and
//  `frag_coord` / `uv` are flipped back.
//

public struct GraphicsInterface: Sendable {

    /// What the entry points may take as parameters, and which stage has it.
    public enum Input: Sendable, Hashable {
        // Vertex stage only.
        /// `int` — `gl_VertexIndex`.
        case vertexIndex
        /// `int` — `gl_InstanceIndex`.
        case instanceIndex
        /// `float2`, `float3` or `float4` (`size` floats) — the attribute
        /// OpenGL ES 2 output reads `position` from, under the name
        /// `GLES2Options` gives. In SPIR-V `position`, `texcoord` and `color`
        /// are `vertexAttributes` like any other.
        case positionAttribute(size: Int)
        /// `float2` — the vertex's texture coordinate attribute (OpenGL ES 2).
        case texcoordAttribute
        /// `float4` — the vertex's color attribute (OpenGL ES 2), or the
        /// uniform `GLES2Options.colorUniform` names instead.
        case colorAttribute

        // Fragment stage only.
        /// `float2` in [0, 1], y-up.
        case uv
        /// `float2` pixel centre, y-up.
        case fragCoord
        /// `int2` pixel, y-down as the image is laid out.
        case pixel
        /// `bool` — `gl_FrontFacing`.
        case frontFacing
        /// `float2` in [0, 1] across the point drawn (`gl_PointCoord`), y-up.
        case pointCoord

        // Either stage, from the `Uniforms` block.
        /// `float` seconds.
        case time
        /// `float` seconds since the previous frame.
        case timeDelta
        /// `int` frame counter.
        case frame
        /// `float2` output size in pixels.
        case resolution
        /// `float2` pointer position, y-up.
        case mouse
        /// `float2` pointer position while pressed, y-up.
        case mouseClick

        var type: ShaderType {
            switch self {
            case .uv, .fragCoord, .pointCoord, .resolution, .mouse, .mouseClick, .texcoordAttribute: return .float(2)
            case .positionAttribute(let size): return .float(size)
            case .colorAttribute: return .float(4)
            case .pixel: return .int(2)
            case .time, .timeDelta: return .float
            case .frame, .vertexIndex, .instanceIndex: return .int
            case .frontFacing: return .bool
            }
        }

        var inVertex: Bool {
            switch self {
            case .uv, .fragCoord, .pixel, .frontFacing, .pointCoord: return false
            default: return true
            }
        }

        var inFragment: Bool {
            switch self {
            case .vertexIndex, .instanceIndex, .positionAttribute, .texcoordAttribute, .colorAttribute: return false
            default: return true
            }
        }

    }

    public var vertexEntryPoint: String
    public var fragmentEntryPoint: String
    public var descriptorSet: Int
    /// `Uniforms { vec4 timeInfo; vec4 res; vec4 mouseInfo; }`, std140, read by both stages.
    public var uniformBinding: Int
    /// `sampler2D` of the view the effect is applied to; enables `layer(uv)`,
    /// as in the compute target. Set for a `.shader(_:)` effect whose
    /// function is a vertex + fragment pair.
    public var contentBinding: Int?
    /// The content image is stored top-down, so `layer(p)` reads it at
    /// `(p.x, 1 - p.y)` — as in the compute target.
    public var contentIsTopDown: Bool
    /// `readonly buffer { float data[]; }` holding the shader arguments, as the compute
    /// target has it. Needed when `arguments` is non-empty.
    public var argumentsBinding: Int?
    /// Values handed in from the host, in buffer order. Each may be a parameter of either stage.
    public var arguments: [(name: String, kind: ShaderArgumentKind)]
    /// `readonly buffer { <class> value; }`, std430: where either stage's
    /// parameter typed as one of the module's classes is read from, whole —
    /// the host writes the class's fields at their std430 offsets. It shares
    /// no binding with `arguments`. This is the first class's binding; see
    /// `ShaderClassInput.binding` for the others'.
    public var inputBinding: Int
    /// `sampler2D` per named texture, at its own binding, readable from
    /// either stage — `a(uv)` and `a_size` in the body, as in the compute
    /// target.
    public var textures: [ShaderTexture]
    /// Whether the textures taken from the entry points' `Texture` parameters, when
    /// `textures` lists none, are stored top-down, as `contentIsTopDown` says
    /// for the content image. A listed `ShaderTexture` says it itself.
    public var texturesAreTopDown: Bool
    /// Where the first texture taken from the `Texture` parameters is bound;
    /// the others follow it, in the order the parameters are declared.
    public var firstTextureBinding: Int
    /// What the vertex stage reads from the host's vertex buffers. Empty, they
    /// are taken from the parameters of the vertex stage that are nothing
    /// else, at locations 0, 1, 2… in the order it declares them; listed, for
    /// a host with fixed locations, they are these and no others.
    public var vertexAttributes: [ShaderVertexAttribute]
    /// Parameter name -> source. Names that are also arguments, or varyings, are an error.
    public var inputs: [String: Input]

    public init(
        vertexEntryPoint: String = "vertex",
        fragmentEntryPoint: String = "fragment",
        descriptorSet: Int = 0,
        uniformBinding: Int = 1,
        contentBinding: Int? = nil,
        contentIsTopDown: Bool = false,
        argumentsBinding: Int? = nil,
        arguments: [(name: String, kind: ShaderArgumentKind)] = [],
        inputBinding: Int = 3,
        textures: [ShaderTexture] = [],
        texturesAreTopDown: Bool = false,
        firstTextureBinding: Int = 4,
        vertexAttributes: [ShaderVertexAttribute] = [],
        inputs: [String: Input] = GraphicsInterface.defaultInputs
    ) {
        self.vertexEntryPoint = vertexEntryPoint
        self.fragmentEntryPoint = fragmentEntryPoint
        self.descriptorSet = descriptorSet
        self.uniformBinding = uniformBinding
        self.contentBinding = contentBinding
        self.contentIsTopDown = contentIsTopDown
        self.argumentsBinding = argumentsBinding
        self.arguments = arguments
        self.inputBinding = inputBinding
        self.textures = textures
        self.texturesAreTopDown = texturesAreTopDown
        self.firstTextureBinding = firstTextureBinding
        self.vertexAttributes = vertexAttributes
        self.inputs = inputs
    }

    public static let defaultInputs: [String: Input] = [
        "vertex_index": .vertexIndex,
        "instance_index": .instanceIndex,
        "uv": .uv,
        "frag_coord": .fragCoord,
        "pixel": .pixel,
        "front_facing": .frontFacing,
        "point_coord": .pointCoord,
        "time": .time,
        "time_delta": .timeDelta,
        "frame": .frame,
        "resolution": .resolution,
        "mouse": .mouse,
        "mouse_click": .mouseClick,
    ]

    /// NucleantUI's `VertexShader` view without content or arguments.
    /// Use `nucleantUI(samplesContent:arguments:)` for a `.shader(_:)`
    /// effect or a shader with `ShaderArgument`s.
    public static let nucleantUI = GraphicsInterface()

    /// The vertex stage's entry point as the module names it — `vertex_main`
    /// for `def vertex`. Not the Python name: `vertex` and `fragment` are
    /// keywords in Metal, and MoltenVK keeps a module's entry-point names
    /// when it translates the module for it, so a stage called `vertex`
    /// never compiles there.
    public var vertexStageName: String { vertexEntryPoint + "_main" }

    /// The fragment stage's entry point as the module names it — see
    /// `vertexStageName`.
    public var fragmentStageName: String { fragmentEntryPoint + "_main" }

    public static func nucleantUI(
        samplesContent: Bool = false,
        contentIsTopDown: Bool = false,
        arguments: [(name: String, kind: ShaderArgumentKind)],
        textures: [ShaderTexture] = [],
        texturesAreTopDown: Bool = false
    ) -> GraphicsInterface {
        GraphicsInterface(
            contentBinding: samplesContent ? 2 : nil,
            contentIsTopDown: contentIsTopDown,
            argumentsBinding: arguments.isEmpty ? nil : 3,
            arguments: arguments,
            textures: textures,
            texturesAreTopDown: texturesAreTopDown
        )
    }

    /// Textures are in both stages' lists: the image is one module-level
    /// uniform, and either entry point may declare it.
    func parameterNames(vertex: Bool) -> [String] {
        let attributes = vertex ? vertexAttributes.map(\.name) : []
        return inputs.filter { vertex ? $0.value.inVertex : $0.value.inFragment }.keys.sorted()
            + arguments.map(\.name) + textures.map(\.name).filter { !attributes.contains($0) } + attributes
    }
}

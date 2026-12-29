import Foundation
import Testing
@testable import PySpirv

@Suite("Vertex attributes")
struct VertexAttributeTests {
    /// A mesh out of a vertex buffer: attributes, the class input, a texture.
    static let mesh = """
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
        color = albedo(uv)
        if color.a < 0.5:
            discard()
        return float4(color.rgb * max(normalize(normal).z, 0.0), color.a)
    """

    /// The `Input` variables of the vertex entry point with a location: what
    /// a host reflecting the module sees.
    private func reflected(_ shader: CompiledShader) -> [ShaderVertexAttribute] {
        let all = SpirvWords(words: shader.spirv).instructions
        func operands(_ op: SpirvOp) -> [[UInt32]] { all.filter { $0.opcode == op.rawValue }.map(\.operands) }
        let entry = operands(.opEntryPoint).first { $0[0] == SpirvExecutionModel.vertex.rawValue }!
        // model, function, name, then the interface variables.
        let interface = Swift.Set(entry.dropFirst(2))
        var types: [UInt32: ShaderType] = [:]
        for o in operands(.opTypeFloat) where o[1] == 32 { types[o[0]] = .float }
        for o in operands(.opTypeInt) where o[1] == 32 { types[o[0]] = o[2] == 1 ? .int : .uint }
        for o in operands(.opTypeVector) {
            if case .scalar(let kind)? = types[o[1]] { types[o[0]] = .vector(kind, Int(o[2])) }
        }
        var pointees: [UInt32: UInt32] = [:]
        for o in operands(.opTypePointer) { pointees[o[0]] = o[2] }
        var out: [ShaderVertexAttribute] = []
        for v in operands(.opVariable) where v[2] == SpirvStorageClass.input.rawValue && interface.contains(v[1]) {
            guard let location = operands(.opDecorate).first(where: { $0[0] == v[1] && $0[1] == SpirvDecoration.location.rawValue }) else { continue }
            let name = operands(.opName).first { $0[0] == v[1] }!
            out.append(ShaderVertexAttribute(
                name: SpirvInstruction.decode(string: name, from: 1).string,
                type: types[pointees[v[0]]!]!, location: Int(location[2])
            ))
        }
        return out.sorted { $0.location < $1.location }
    }

    @Test("each is an Input of the vertex entry point, by its name, at its place among them")
    func layout() throws {
        let shader = try PySpirv.compile(Self.mesh, target: .nucleantUIGraphics)
        #expect(try Tools.validate(shader) ?? "" == "")
        let expected = [
            ShaderVertexAttribute(name: "position", type: .float(3), location: 0),
            ShaderVertexAttribute(name: "normal", type: .float(3), location: 1),
            ShaderVertexAttribute(name: "texcoord", type: .float(2), location: 2),
        ]
        #expect(shader.vertexAttributes == expected)
        #expect(reflected(shader) == expected, "the module says what `vertexAttributes` does")
        let words = SpirvWords(words: shader.spirv)
        let bindings = words.instructions
            .filter { $0.opcode == SpirvOp.opDecorate.rawValue && $0.operands[1] == SpirvDecoration.binding.rawValue }
            .map { $0.operands[2] }
        #expect(bindings.sorted() == [1, 3, 4], "Uniforms, the class input and the texture where they were")
    }

    @Test("beside the vertex and instance index, uniforms and arguments, wherever they are declared")
    func besideOtherInputs() throws {
        let shader = try PySpirv.compile("""
        class V:
            position: float4

        def vertex(vertex_index: int, position: float3, time: float, gain: float, instance_index: int, size: float, joints: uint4, offset: int2) -> V:
            p = position * size * gain + float3(float(vertex_index + instance_index), time, float(joints.x))
            return V(float4(p.xy + float2(offset), p.z, 1.0))

        def fragment() -> float4:
            return float4(1.0)
        """, target: .graphics(.nucleantUI(arguments: [("gain", .float)])))
        #expect(try Tools.validate(shader) ?? "" == "")
        #expect(reflected(shader) == [
            ShaderVertexAttribute(name: "position", type: .float(3), location: 0),
            ShaderVertexAttribute(name: "size", type: .float, location: 1),
            ShaderVertexAttribute(name: "joints", type: .uint(4), location: 2),
            ShaderVertexAttribute(name: "offset", type: .int(2), location: 3),
        ])
        #expect(shader.vertexAttributes == reflected(shader))
        // Vulkan does not allow Flat on a vertex stage's inputs.
        #expect(!SpirvWords(words: shader.spirv).instructions.contains { $0.opcode == SpirvOp.opDecorate.rawValue && $0.operands[1] == SpirvDecoration.flat.rawValue })
    }

    @Test("one may be called what a fragment input is, which the fragment stage keeps")
    func fragmentInputName() throws {
        let shader = try PySpirv.compile("""
        class V:
            position: float4
            st: float2

        def vertex(position: float3, uv: float2) -> V:
            return V(float4(position, 1.0), uv)

        def fragment(st: float2, uv: float2) -> float4:
            return float4(st, uv)
        """, target: .nucleantUIGraphics)
        #expect(try Tools.validate(shader) ?? "" == "")
        #expect(reflected(shader).map(\.name) == ["position", "uv"])
        let builtIns = SpirvWords(words: shader.spirv).instructions
            .filter { $0.opcode == SpirvOp.opDecorate.rawValue && $0.operands[1] == SpirvDecoration.builtIn.rawValue }
            .map { $0.operands[2] }
        #expect(builtIns.contains(SpirvBuiltIn.fragCoord.rawValue), "the fragment's `uv` is still the screen's")
    }

    @Test("a host with fixed locations lists them")
    func listed() throws {
        var interface = GraphicsInterface.nucleantUI
        interface.vertexAttributes = [
            ShaderVertexAttribute(name: "texcoord", type: .float(2), location: 5),
            ShaderVertexAttribute(name: "tangent", type: .float(4), location: 3),
            ShaderVertexAttribute(name: "normal", type: .float(3), location: 2),
            ShaderVertexAttribute(name: "position", type: .float(3), location: 0),
        ]
        let shader = try PySpirv.compile(Self.mesh, target: .graphics(interface))
        #expect(try Tools.validate(shader) ?? "" == "")
        #expect(reflected(shader).map(\.location) == [0, 2, 5], "`tangent` is not taken")
        #expect(shader.vertexAttributes == reflected(shader))
        interface.vertexAttributes.removeLast()
        expectError(Self.mesh, .graphics(interface), "`vertex` parameter `position` is not a shader input", line: 10)
        interface.vertexAttributes = [ShaderVertexAttribute(name: "time", type: .float, location: 0)]
        expectError(Self.mesh, .graphics(interface), "vertex attribute `time` clashes")
        interface.vertexAttributes = [ShaderVertexAttribute(name: "m", type: .matrix(.float(bits: 32), columns: 4, rows: 4), location: 0)]
        expectError(Self.mesh, .graphics(interface), "vertex attribute `m` is a")
    }

    @Test("a vertex stage without any has none")
    func none() throws {
        let shader = try PySpirv.compile(GraphicsTargetTests.glow, target: .graphics(.nucleantUI(arguments: GraphicsTargetTests.touches)))
        #expect(shader.vertexAttributes.isEmpty)
        #expect(reflected(shader).isEmpty)
    }

    @Test("a type no vertex format feeds, or none at all, is not an attribute; nor is a fragment parameter")
    func mistakes() {
        func module(vertex: String = "", fragment: String = "") -> String {
            "class V:\n    position: float4\n\ndef vertex(\(vertex)) -> V:\n    return V(float4(0.0))\n\ndef fragment(\(fragment)) -> float4:\n    return float4(1.0)\n"
        }
        for parameter in ["x: bool", "x: half3", "x: float4x4", "x: FloatArray", "x: list[float]", "x"] {
            expectError(module(vertex: parameter), .nucleantUIGraphics, "any other parameter is a vertex attribute, annotated as a float, int or uint", line: 4)
        }
        expectError(module(vertex: "normal: float3", fragment: "normal: float3"), .nucleantUIGraphics, "`fragment` parameter `normal` is not a shader input", line: 7)
    }

    // MARK: What only the fragment stage has

    @Test("discard and derivatives in the fragment stage, directly, in a helper and in a lambda")
    func fragmentOnly() throws {
        let words = try compileValid("""
        class V:
            position: float4
            uv: float2

        edge = lambda x: fwidth(x)

        def cut(a: float) -> float:
            if a < 0.5:
                discard()
            return a

        def shared(x: float) -> float:
            return x * 2.0

        def vertex(position: float3, uv: float2) -> V:
            return V(float4(position, shared(0.5)), uv)

        def fragment(uv: float2) -> float4:
            return float4(cut(shared(uv.x)), edge(uv.y), dfdx(uv.x), 1.0)
        """, target: .nucleantUIGraphics)
        #expect(words.count(.opKill) == 1)
        #expect(words.count(.opFwidth) == 1)
        #expect(words.count(.opDPdx) == 1)
    }

    @Test("refused wherever the vertex stage reaches, at the line that uses it")
    func fragmentOnlyInVertex() {
        func module(_ helpers: String, _ value: String) -> String {
            "\(helpers)\n\nclass V:\n    position: float4\n\ndef vertex(p: float3) -> V:\n    return V(float4(p, \(value)))\n\ndef fragment() -> float4:\n    return float4(1.0)\n"
        }
        expectError(module("", "fwidth(p.x)"), .nucleantUIGraphics, "fwidth() is only available in the fragment stage, and `vertex` runs this too", line: 7)
        expectError(module("def cut(a: float) -> float:\n    if a < 0.5:\n        discard()\n    return a\n\ndef outer(a: float) -> float:\n    return cut(a)", "outer(p.x)"), .nucleantUIGraphics, "discard() is only", line: 3)
        expectError(module("edge = lambda x: dfdy(x)", "edge(p.x)"), .nucleantUIGraphics, "dfdy() is only", line: 1)
    }

    private func expectError(_ source: String, _ target: ShaderTarget, _ needle: String, line: Int? = nil, sourceLocation: SourceLocation = #_sourceLocation) {
        do {
            _ = try PySpirv.compile(source, target: target)
            Issue.record("expected an error containing \"\(needle)\"", sourceLocation: sourceLocation)
        } catch let error as PySpirvError {
            #expect(error.message.contains(needle), "got: \(error)", sourceLocation: sourceLocation)
            if let line { #expect(error.line == line, "got: \(error)", sourceLocation: sourceLocation) }
        } catch {
            Issue.record("unexpected \(error)", sourceLocation: sourceLocation)
        }
    }

    // MARK: Names shared with textures

    @Test("a texture may have the name of an attribute, a varying or both")
    func sharedNames() throws {
        let source = { (field: String) in
            """
            class Seen:
                position: float4
                uv: float2
                \(field): float3

            def vertex(position: float3, normal: float3, uv: float2) -> Seen:
                return Seen(float4(position, 1.0), uv, normal * 2.0)

            def bumped(t: Texture, p: float2) -> float3:
                return t(p).rgb * 2.0 - 1.0

            def fragment(s: Seen, normal: Texture) -> float4:
                return float4(bumped(normal, s.uv) + normal(s.uv).rgb * s.\(field), 1.0)
            """
        }
        for field in ["lean", "normal"] {
            let shader = try PySpirv.compile(source(field), target: .nucleantUIGraphics)
            #expect(try Tools.validate(shader) ?? "" == "")
            #expect(shader.vertexAttributes.map(\.name) == ["position", "normal", "uv"])
            #expect(reflected(shader).map(\.name) == ["position", "normal", "uv"])
            #expect(SpirvWords(words: shader.spirv).count(.opImageSampleExplicitLod) == 2)
        }
        // By name, the varying is still what an annotation that is no texture asks for.
        let byName = source("normal").replacingOccurrences(of: "s: Seen, normal: Texture", with: "s: Seen, normal: float3")
            .replacingOccurrences(of: "bumped(normal, s.uv) + normal(s.uv).rgb * s.normal", with: "normal")
        #expect(try Tools.validate(PySpirv.compile(byName, target: .nucleantUIGraphics)) ?? "" == "")
    }

    @Test("a texture both stages take is one, and an attribute of its name is refused only where it is not")
    func sharedTexture() throws {
        let shader = try PySpirv.compile("""
        class Seen:
            position: float4
            uv: float2

        def vertex(position: float3, uv: float2, height: Texture) -> Seen:
            return Seen(float4(position + float3(0.0, 0.0, height(uv).x), 1.0), uv)

        def fragment(s: Seen, height: Texture) -> float4:
            return height(s.uv)
        """, target: .nucleantUIGraphics)
        #expect(try Tools.validate(shader) ?? "" == "")
        #expect(shader.vertexAttributes.map(\.name) == ["position", "uv"])
    }

    @Test("OpenGL ES 2 has one name for both")
    func gles2SharedNames() {
        let source = """
        class Seen:
            position: float4
            uv: float2

        def vertex(position: float2, texcoord: float2, normal: float3) -> Seen:
            return Seen(float4(position, normal.x, 1.0), texcoord)

        def fragment(s: Seen, normal: Texture) -> float4:
            return normal(s.uv)
        """
        #expect { try PySpirv.compileGLES2(source, target: .nucleantUIGraphics) } throws: { "\($0)".contains("is a vertex attribute and a texture") }
    }
}

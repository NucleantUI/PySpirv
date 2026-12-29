import Testing
@testable import PySpirv

/// An entry point's parameter typed as a module class: read whole from one
/// std430 buffer, the host writing the fields at their offsets.
@Suite("Class input")
struct ClassInputTests {

    static let glow = """
    class Glow:
        intensity: float
        tint: float4

    def main(uv: float2, glow: Glow) -> float4:
        d = distance(uv, float2(0.5))
        return float4(glow.tint.xyz * glow.intensity * smoothstep(0.5, 0.0, d), 1.0)
    """

    private func validate(_ shader: CompiledShader, sourceLocation: SourceLocation = #_sourceLocation) throws {
        if let result = try Tools.validate(shader) {
            #expect(result.isEmpty, "spirv-val: \(result)", sourceLocation: sourceLocation)
        }
    }

    /// `(decoration operand, value)` of every `OpMemberDecorate … Offset`.
    private func offsets(_ words: SpirvWords) -> [UInt32] {
        words.instructions
            .filter { $0.opcode == SpirvOp.opMemberDecorate.rawValue && $0.operands[2] == SpirvDecoration.offset.rawValue }
            .map { $0.operands[3] }
    }

    private func bindings(_ words: SpirvWords) -> [UInt32] {
        words.instructions
            .filter { $0.opcode == SpirvOp.opDecorate.rawValue && $0.operands[1] == SpirvDecoration.binding.rawValue }
            .map { $0.operands[2] }
            .sorted()
    }

    @Test("a compute shader reads its class from binding 3, at std430 offsets")
    func compute() throws {
        let shader = try PySpirv.compile(Self.glow, target: .nucleantUI)
        try validate(shader)
        let words = SpirvWords(words: shader.spirv)
        #expect(bindings(words) == [0, 1, 3], "output, uniforms, input")
        #expect(words.instructions.contains {
            $0.opcode == SpirvOp.opDecorate.rawValue && $0.operands[1] == SpirvDecoration.bufferBlock.rawValue
        })
        // Uniforms 0/16/32, then — in either order — the input block's one
        // member at 0, and Glow: intensity at 0, the float4 on the next 16.
        #expect(offsets(words).suffix(3).sorted() == [0, 0, 16])
    }

    @Test("the binding is the interface's")
    func binding() throws {
        let shader = try PySpirv.compile(Self.glow, target: .computeImage(ComputeImageInterface(inputBinding: 7)))
        try validate(shader)
        #expect(bindings(SpirvWords(words: shader.spirv)) == [0, 1, 7])
    }

    @Test("std430: a float3 is 16-aligned and 12 long; a class aligns to its widest field")
    func layout() {
        let v = ShaderType.structure(name: "V", members: [("a", .float), ("b", .float(3)), ("c", .float)])
        #expect(v.std430Offsets == [0, 16, 28])
        #expect(v.std430?.size == 32 && v.std430?.alignment == 16)

        let pair = ShaderType.structure(name: "P", members: [("x", .float), ("y", .float(2))])
        #expect(pair.std430Offsets == [0, 8])
        #expect(pair.std430?.size == 16 && pair.std430?.alignment == 8)

        #expect(ShaderType.array(.float(3), 4).std430?.size == 64, "a float3 list has a 16 stride")
        #expect(ShaderType.array(.float, 4).std430?.size == 16)
        #expect(ShaderType.matrix(.float(bits: 32), columns: 3, rows: 3).std430?.size == 48)

        let outer = ShaderType.structure(name: "O", members: [("s", .float), ("inner", pair)])
        #expect(outer.std430Offsets == [0, 8])

        #expect(ShaderType.bool.std430 == nil)
        #expect(ShaderType.half.std430 == nil)
        #expect(ShaderType.array(.matrix(.float(bits: 32), columns: 4, rows: 4), 2).std430 == nil)
    }

    @Test("a nested class is laid out too")
    func nested() throws {
        let shader = try PySpirv.compile("""
        class Light:
            position: float2
            color: float3

        class Scene:
            count: float
            light: Light

        def main(uv: float2, scene: Scene) -> float4:
            return float4(scene.light.color * scene.count, 1.0)
        """, target: .nucleantUI)
        try validate(shader)
        // Scene: count 0, light 16 (Light aligns to its float3); Light:
        // position 0, color 16.
        let all = offsets(SpirvWords(words: shader.spirv))
        #expect(all.contains(16))
        #expect(all.count == 3 + 1 + 2 + 2)
    }

    @Test("both stages of a pair read the same input")
    func graphics() throws {
        let shader = try PySpirv.compile("""
        class Glow:
            size: float
            tint: float4

        class V:
            position: float4
            uv: float2

        def vertex(vertex_index: int, glow: Glow) -> V:
            corner = float2(float((vertex_index << 1) & 2), float(vertex_index & 2))
            return V(position=float4(corner * glow.size - 1.0, 0.0, 1.0), uv=corner * 0.5)

        def fragment(uv: float2, glow: Glow) -> float4:
            return glow.tint * uv.x
        """, target: .nucleantUIGraphics)
        try validate(shader)
        #expect(bindings(SpirvWords(words: shader.spirv)) == [1, 3])
    }

    /// The vertex stage's class, taken whole instead of field by field —
    /// its position the fragment's own.
    @Test("the fragment stage takes the vertex stage's class")
    func varyingsWhole() throws {
        let shader = try PySpirv.compile("""
        class V:
            position: float4
            uv: float2
            seed: float

        def vertex(vertex_index: int) -> V:
            corner = float2(float((vertex_index << 1) & 2), float(vertex_index & 2))
            return V(position=float4(corner - 1.0, 0.0, 1.0), uv=corner * 0.5, seed=0.25)

        def fragment(v: V) -> float4:
            return float4(v.uv, v.seed, 1.0)
        """, target: .nucleantUIGraphics)
        try validate(shader)
        let words = SpirvWords(words: shader.spirv)
        let builtIns = words.instructions
            .filter { $0.opcode == SpirvOp.opDecorate.rawValue && $0.operands[1] == SpirvDecoration.builtIn.rawValue }
            .map { $0.operands[2] }
        #expect(builtIns.contains(SpirvBuiltIn.fragCoord.rawValue))
        let locations = words.instructions
            .filter { $0.opcode == SpirvOp.opDecorate.rawValue && $0.operands[1] == SpirvDecoration.location.rawValue }
            .map { $0.operands[2] }
        // Output colour 0; the two varyings out of the vertex stage and into
        // the fragment one at 0 and 1.
        #expect(locations.sorted() == [0, 0, 0, 1, 1])
    }

    @Test("what a class input refuses")
    func errors() {
        func refuses(_ source: String, target: ShaderTarget = .nucleantUI, _ needle: String, sourceLocation: SourceLocation = #_sourceLocation) {
            do {
                _ = try PySpirv.compile(source, target: target)
                Issue.record("expected an error containing \"\(needle)\"", sourceLocation: sourceLocation)
            } catch let error as PySpirvError {
                #expect(error.message.contains(needle), "got: \(error)", sourceLocation: sourceLocation)
            } catch {
                Issue.record("unexpected error type: \(error)", sourceLocation: sourceLocation)
            }
        }
        refuses("""
        class Flags:
            on: bool

        def main(uv: float2, flags: Flags) -> float4:
            return float4(1.0)
        """, "cannot be read from a buffer")

        refuses(Self.glow, target: .computeImage(.nucleantUI(samplesContent: false, arguments: [("gain", .float)])),
                "both at binding 3")

        refuses(Self.glow, target: .nucleant, "needs the compute or graphics target")
    }

    @Test("arguments at another binding go beside it")
    func besideArguments() throws {
        var interface = ComputeImageInterface.nucleantUI(samplesContent: false, arguments: [("gain", .float)])
        interface.inputBinding = 5
        let shader = try PySpirv.compile("""
        class Glow:
            tint: float4

        def main(uv: float2, gain: float, glow: Glow) -> float4:
            return glow.tint * gain
        """, target: .computeImage(interface))
        try validate(shader)
        #expect(bindings(SpirvWords(words: shader.spirv)) == [0, 1, 3, 5])
    }

    // MARK: Several

    /// What a host reflecting the module sees of its class inputs: the
    /// buffer's name, the class inside it and its binding, by binding.
    private func reflected(_ shader: CompiledShader) -> [String] {
        let all = SpirvWords(words: shader.spirv).instructions
        func operands(_ op: SpirvOp) -> [[UInt32]] { all.filter { $0.opcode == op.rawValue }.map(\.operands) }
        var names: [UInt32: String] = [:]
        for o in operands(.opName) { names[o[0]] = SpirvInstruction.decode(string: o, from: 1).string }
        var pointees: [UInt32: UInt32] = [:]
        for o in operands(.opTypePointer) { pointees[o[0]] = o[2] }
        var members: [UInt32: [UInt32]] = [:]
        for o in operands(.opTypeStruct) { members[o[0]] = Array(o.dropFirst()) }
        var elements: [UInt32: UInt32] = [:]
        for o in operands(.opTypeRuntimeArray) { elements[o[0]] = o[1] }
        var out: [(UInt32, String)] = []
        for v in operands(.opVariable) {
            guard let block = pointees[v[0]], names[block] == "ShaderInput", let value = members[block]?.first else { continue }
            let binding = operands(.opDecorate).first { $0[0] == v[1] && $0[1] == SpirvDecoration.binding.rawValue }![2]
            let held = elements[value].map { "list[\(names[$0]!)]" } ?? names[value]!
            out.append((binding, "\(binding) \(names[v[1]]!): \(held)"))
        }
        return out.sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// A mesh draw: the scene's matrices, written per draw, and the
    /// material's values, in buffers of their own.
    static let mesh = """
    class Look:
        tint: float4
        cutoff: float

    class Placement:
        view_projection: float4x4
        model: float4x4

    class Seen:
        position: float4
        uv: float2

    def fragment(s: Seen, look: Look, albedo: Texture, detail: Texture) -> float4:
        color = albedo(s.uv) * detail(s.uv) * look.tint
        if color.a < look.cutoff:
            discard()
        return color

    def vertex(position: float3, texcoord: float2, placement: Placement) -> Seen:
        return Seen(placement.view_projection * placement.model * float4(position, 1.0), texcoord)
    """

    @Test("each stage its own class: the vertex stage's at 3, the other above the textures")
    func several() throws {
        let shader = try PySpirv.compile(Self.mesh, target: .nucleantUIGraphics)
        try validate(shader)
        #expect(bindings(SpirvWords(words: shader.spirv)) == [1, 3, 4, 5, 6], "uniforms, Placement, two textures, Look")
        // The vertex stage's first, though `fragment` and `Look` come first in the file.
        #expect(reflected(shader) == ["3 uInput: Placement", "6 uInput_Look: Look"])
        #expect(shader.classInputs.map(\.className) == ["Placement", "Look"])
        #expect(shader.classInputs.map(\.binding) == [3, 6])
        #expect(shader.classInputs.map(\.isList) == [false, false])
        #expect(shader.textures.map(\.name) == ["albedo", "detail"])
        #expect(shader.textures.map(\.binding) == [4, 5])
    }

    @Test("one class is one buffer, whatever its parameters are called and however many inputs there are")
    func sharedAmongSeveral() throws {
        let shader = try PySpirv.compile("""
        class A:
            x: float

        class B:
            y: float

        class V:
            position: float4

        def vertex(a: A, b: B) -> V:
            return V(float4(a.x, b.y, 0.0, 1.0))

        def fragment(other: B, same: A) -> float4:
            return float4(other.y, same.x, 0.0, 1.0)
        """, target: .nucleantUIGraphics)
        try validate(shader)
        #expect(reflected(shader) == ["3 uInput: A", "4 uInput_B: B"])
    }

    @Test("a class, a list of it and a list of another, each read from its own buffer")
    func lists() throws {
        let shader = try PySpirv.compile("""
        class Light:
            color: float3
            at: float3

        class Step:
            level: float

        def total(steps: list[Step]) -> float:
            t = 0.0
            for i in range(len(steps)):
                t += steps[i].level
            return t

        def main(uv: float2, key: Light, lights: list[Light], steps: list[Step]) -> float4:
            c = key.color
            for i in range(len(lights)):
                c += lights[i].color
            return float4(c * total(steps), 1.0)
        """, target: .nucleantUI)
        try validate(shader)
        #expect(reflected(shader) == ["3 uInput: Light", "4 uInput_list_Light: list[Light]", "5 uInput_list_Step: list[Step]"])
        // Each `len` measures the buffer of the list it is given.
        let words = SpirvWords(words: shader.spirv).instructions
        let measured = Set(words.filter { $0.opcode == SpirvOp.opArrayLength.rawValue }.map { $0.operands[2] })
        #expect(measured.count == 2)
    }

    @Test("an interface's own bindings: the first at `inputBinding`, the others above everything")
    func interfaceBindings() throws {
        var interface = GraphicsInterface.nucleantUI(samplesContent: true, arguments: [("gain", .float)])
        interface.inputBinding = 9
        interface.textures = [ShaderTexture(name: "albedo", binding: 20), ShaderTexture(name: "detail", binding: 5)]
        let shader = try PySpirv.compile(Self.mesh, target: .graphics(interface))
        try validate(shader)
        #expect(reflected(shader) == ["9 uInput: Placement", "21 uInput_Look: Look"])
    }

    @Test("classes sharing a nested class lay it out once")
    func sharedNested() throws {
        let shader = try PySpirv.compile("""
        class Pair:
            a: float
            b: float2

        class P:
            pair: Pair

        class Q:
            scale: float
            pair: Pair

        def main(p: P, q: Q) -> float4:
            return float4(p.pair.b * q.scale, q.pair.b)
        """, target: .nucleantUI)
        try validate(shader)
        #expect(reflected(shader) == ["3 uInput: P", "4 uInput_Q: Q"])
    }

    @Test("an imported class is named after its module, however it is imported", arguments: [
        ("from scene import Placement, Seen, place", "Placement", "Seen", "place"),
        ("from scene import Placement as P, Seen, place", "P", "Seen", "place"),
        ("import scene", "scene.Placement", "scene.Seen", "scene.place"),
    ])
    func imported(_ names: (statement: String, placement: String, seen: String, place: String)) throws {
        let scene = """
        class Placement:
            model: float4x4

        class Seen:
            position: float4
            uv: float2

        def place(position: float3, uv: float2, placement: Placement) -> Seen:
            return Seen(placement.model * float4(position, 1.0), uv)

        """
        let shader = try PySpirv.compile("""
        \(names.statement)

        class Look:
            tint: float4

        def vertex(position: float3, uv: float2, placement: \(names.placement)) -> \(names.seen):
            return \(names.place)(position, uv, placement)

        def fragment(s: \(names.seen), look: Look) -> float4:
            return look.tint * s.uv.x
        """, target: .nucleantUIGraphics, modules: ["scene": scene])
        try validate(shader)
        #expect(reflected(shader) == ["3 uInput: scene.Placement", "4 uInput_Look: Look"])
        #expect(shader.classInputs.map(\.className) == ["scene.Placement", "Look"])
        #expect(shader.vertexAttributes.map(\.name) == ["position", "uv"])
    }
}

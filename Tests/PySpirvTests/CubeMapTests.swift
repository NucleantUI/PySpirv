import Testing
@testable import PySpirv

/// Cube maps: `TextureCube` parameters, bound with the other textures and
/// sampled in a direction.
@Suite("Cube maps")
struct CubeMapTests {

    /// With the `reflection` of docs/targets/compute.md: a sky, and its reflection in a
    /// surface, blurred by how rough it is.
    static let sky = """
    class Seen:
        position: float4
        normal: float3
        view: float3
        uv: float2

    class Camera:
        view_projection: float4x4
        eye: float3

    def vertex(position: float3, normal: float3, uv: float2, camera: Camera) -> Seen:
        return Seen(camera.view_projection * float4(position, 1.0), normal, position - camera.eye, uv)

    def reflection(environment: TextureCube, view: float3, normal: float3, roughness: float) -> float3:
        levels = log2(float(environment_size.x))
        return environment(reflect(view, normal), roughness * levels).rgb

    def fragment(s: Seen, sky: TextureCube, roughness_map: Texture) -> float4:
        n = normalize(s.normal)
        d = s.view
        light = sky(n, 4.0).rgb
        behind = sky(d, dfdx(d), dfdy(d)).rgb
        return float4(light + behind + sky(n).rgb + reflection(sky, d, n, roughness_map(s.uv).x), 1.0)
    """

    private func images(_ words: SpirvWords) -> [UInt32] {
        words.instructions.filter { $0.opcode == SpirvOp.opTypeImage.rawValue }.map { $0.operands[2] }.sorted()
    }

    /// For each sample: the level operands, `Lod` or `Grad` first.
    private func levels(_ words: SpirvWords) -> [[UInt32]] {
        words.instructions
            .filter { $0.opcode == SpirvOp.opImageSampleExplicitLod.rawValue }
            .map { Array($0.operands.dropFirst(4)) }
    }

    private func refuses(
        _ source: String, _ needle: String, line: Int, target: ShaderTarget = .nucleantUI,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        do {
            _ = try PySpirv.compile(source, target: target)
            Issue.record("expected an error", sourceLocation: sourceLocation)
        } catch let error as PySpirvError {
            #expect(error.message.contains(needle), "got: \(error)", sourceLocation: sourceLocation)
            #expect(error.line == line, "got: \(error)", sourceLocation: sourceLocation)
        } catch {
            Issue.record("unexpected \(error)", sourceLocation: sourceLocation)
        }
    }

    @Test("a cube map is a texture among the others, read by a direction in every form")
    func inEveryForm() throws {
        let words = try compileValid(Self.sky, target: .nucleantUIGraphics)
        #expect(images(words) == [SpirvDim.dim2D.rawValue, SpirvDim.cube.rawValue])
        let lod = SpirvImageOperands.lod.rawValue, grad = SpirvImageOperands.grad.rawValue
        // Four of the cube, one of the 2D image.
        #expect(levels(words).map { $0[0] }.sorted() == [lod, lod, lod, lod, grad])
        #expect(words.count(.opImageQuerySizeLod) == 1)
    }

    @Test("it takes the next binding, and the host learns which view to bind")
    func binding() throws {
        let shader = try PySpirv.compile(Self.sky, target: .nucleantUIGraphics)
        #expect(shader.textures == [
            ShaderTexture(name: "sky", binding: 4, isTopDown: false, kind: .cube),
            ShaderTexture(name: "roughness_map", binding: 5, isTopDown: false),
        ])
        #expect(shader.textures.map(\.kind.description) == ["TextureCube", "Texture"])
        #expect(shader.classInputs.map(\.binding) == [3])
    }

    @Test("a compute stage and a vertex stage sample one too")
    func otherStages() throws {
        let compute = try compileValid("""
        import pyspirv

        def main(uv: float2, sky: pyspirv.TextureCube) -> float4:
            d = float3(uv * 2.0 - 1.0, 1.0)
            return sky(d) + sky(d, 2) + sky(d, float3(0.1, 0.0, 0.0), float3(0.0, 0.1, 0.0)) * float(sky_size.y)
        """, target: .nucleantUI)
        #expect(levels(compute).count == 3)
        let vertex = try compileValid("""
        class Seen:
            position: float4
            light: float4

        def vertex(position: float3, normal: float3, sky: TextureCube) -> Seen:
            return Seen(float4(position, 1.0), sky(normal, 5.0))

        def fragment(light: float4, sky: TextureCube) -> float4:
            return light + sky(light.xyz)
        """, target: .nucleantUIGraphics)
        // One image for both.
        #expect(images(vertex) == [SpirvDim.cube.rawValue])
        let bindings = vertex.instructions
            .filter { $0.opcode == SpirvOp.opDecorate.rawValue && $0.operands[1] == SpirvDecoration.binding.rawValue }
            .map { $0.operands[2] }
        #expect(bindings.filter { $0 == 4 }.count == 1)
    }

    @Test("a direction has no way up: images stored top-down change nothing")
    func topDown() throws {
        func compiled(_ isTopDown: Bool) throws -> [UInt32] {
            try PySpirv.compile("""
            def main(uv: float2, sky: TextureCube) -> float4:
                d = float3(uv, 1.0)
                return sky(d) + sky(d, d, d)
            """, target: .computeImage(.nucleantUI(samplesContent: false, texturesAreTopDown: isTopDown))).spirv
        }
        #expect(try compiled(true) == compiled(false))
    }

    @Test("a host with bindings of its own says which are cubes")
    func listed() throws {
        let source = "def main(uv: float2, sky: TextureCube) -> float4:\n    return sky(float3(uv, 1.0))\n"
        func target(_ kind: ShaderTextureKind) -> ShaderTarget {
            .computeImage(.nucleantUI(samplesContent: false, textures: [ShaderTexture(name: "sky", binding: 9, kind: kind)]))
        }
        let words = try compileValid(source, target: target(.cube))
        #expect(images(words).contains(SpirvDim.cube.rawValue))
        refuses(source, "`sky` is a `Texture` input, not `TextureCube`", line: 1, target: target(.image))
    }

    @Test("functions and lambdas take the kind they say")
    func handedOver() throws {
        let words = try compileValid("""
        blurred = lambda t, d: t(d, 3.0)

        def twice(t: TextureCube, d: float3) -> float4:
            return t(d) + blurred(t, d)

        def main(uv: float2, day: TextureCube, night: TextureCube) -> float4:
            d = float3(uv, 1.0)
            return mix(twice(day, d), twice(night, d), uv.x)
        """, target: .nucleantUI)
        #expect(levels(words).count == 4)
        for (parameter, image, given) in [("Texture", "TextureCube", "TextureCube"), ("TextureCube", "Texture", "Texture")] {
            refuses("""
            def read(t: \(parameter), d: float3) -> int2:
                return t_size

            def main(uv: float2, a: \(image)) -> float4:
                return float4(float(read(a, float3(uv, 1.0)).x))
            """, given, line: 5)
        }
    }

    @Test("what a cube map is not sampled with", arguments: [
        ("sky(uv)", "sampled in a direction, a `float3`, got `float2`"),
        ("sky(1.0)", "sampled in a direction, a `float3`, got `float`"),
        ("sky()", "sample it with one `float3`"),
        ("sky(d, d)", "float"),
        ("sky(d, uv, uv)", "takes two `float3` gradients, as `dfdx(p)` and `dfdy(p)` are, got `float2`"),
        ("sky * 2.0", "is a cube map; sample it as `sky(direction)`"),
    ])
    func mistakes(_ call: String, _ needle: String) {
        refuses("""
        def main(uv: float2, sky: TextureCube) -> float4:
            d = float3(uv, 1.0)
            return \(call)
        """, needle, line: 3)
    }

    @Test("one name is one image: the stages cannot take it as two kinds")
    func twoKinds() {
        refuses("""
        class Seen:
            position: float4

        def vertex(position: float3, sky: Texture) -> Seen:
            return Seen(sky(position.xy))

        def fragment(sky: TextureCube) -> float4:
            return sky(float3(1.0))
        """, "`sky` is a `Texture` input, not `TextureCube`", line: 7, target: .nucleantUIGraphics)
    }

    @Test("a module's own class called TextureCube is that class")
    func ownClass() throws {
        let shader = try PySpirv.compile("""
        class TextureCube:
            tint: float4

        def main(uv: float2, sky: TextureCube) -> float4:
            return sky.tint
        """, target: .nucleantUI)
        #expect(shader.textures.isEmpty && shader.classInputs.count == 1)
    }

    @Test("OpenGL ES 2 has cube maps too, at the level it picks")
    func gles2() throws {
        let source = "def main(uv: float2, sky: TextureCube) -> float4:\n    return sky(float3(uv, 1.0)"
        let fragment = try PySpirv.compileGLES2(source + ")\n", target: .nucleantUI).fragment
        #expect(fragment.contains("uniform samplerCube sky;"))
        #expect(fragment.contains("textureCube(sky, "))
        #expect(throws: PySpirvError.self) { try PySpirv.compileGLES2(source + ", 2.0)\n", target: .nucleantUI) }
    }
}

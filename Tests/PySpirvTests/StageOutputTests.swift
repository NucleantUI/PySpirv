import Foundation
import Testing
@testable import PySpirv

@Suite("What a graphics stage writes besides its color and varyings")
struct StageOutputTests {
    private func operands(_ words: SpirvWords, _ op: SpirvOp) -> [[UInt32]] {
        words.instructions.filter { $0.opcode == op.rawValue }.map(\.operands)
    }

    /// The variables decorated with a built-in, and whether the entry point of
    /// `model` lists each in its interface.
    private func builtIn(_ words: SpirvWords, _ b: SpirvBuiltIn, in model: SpirvExecutionModel) -> [Bool] {
        let entry = operands(words, .opEntryPoint).first { $0[0] == model.rawValue }!
        return operands(words, .opDecorate)
            .filter { $0.count == 3 && $0[1] == SpirvDecoration.builtIn.rawValue && $0[2] == b.rawValue }
            .map { entry.contains($0[0]) }
    }

    private func modes(_ words: SpirvWords) -> [UInt32] { operands(words, .opExecutionMode).map { $0[1] } }

    private func expectError(_ source: String, _ needle: String, line: Int, sourceLocation: SourceLocation = #_sourceLocation) {
        do {
            _ = try PySpirv.compile(source, target: .nucleantUIGraphics)
            Issue.record("expected an error containing \"\(needle)\"", sourceLocation: sourceLocation)
        } catch let error as PySpirvError {
            #expect(error.message.contains(needle), "got: \(error)", sourceLocation: sourceLocation)
            #expect(error.line == line, "got: \(error)", sourceLocation: sourceLocation)
        } catch {
            Issue.record("unexpected \(error)", sourceLocation: sourceLocation)
        }
    }

    // MARK: Depth

    private static func painted(_ fields: String, _ body: String) -> String {
        """
        class Seen:
            position: float4
            uv: float2

        class Painted:
            color: float4
            \(fields)

        def vertex(position: float3, uv: float2) -> Seen:
            return Seen(float4(position, 1.0), uv)

        def fragment(s: Seen, height: Texture) -> Painted:
            \(body)
        """
    }

    @Test("a fragment returning a class writes its depth, on every path", arguments: [
        ("depth", [SpirvExecutionMode.depthReplacing]),
        ("depth_greater", [.depthReplacing, .depthGreater]),
        ("depth_less", [.depthReplacing, .depthLess]),
    ])
    func depth(_ field: String, _ expected: [SpirvExecutionMode]) throws {
        let words = try compileValid(Self.painted("\(field): float", """
        h = height(s.uv).x
            if h > 0.5:
                return Painted(float4(1.0), \(field)=h)
            if h < 0.1:
                discard()
            return Painted(float4(0.0, 0.0, 0.0, 1.0), s.position.z)
        """), target: .nucleantUIGraphics)
        #expect(builtIn(words, .fragDepth, in: .fragment) == [true])
        #expect(modes(words) == ([.originUpperLeft] + expected).map(\.rawValue))
        // The one place that stores it is after the call, whichever `return` it took.
        let depth = operands(words, .opDecorate).first { $0.count == 3 && $0[2] == SpirvBuiltIn.fragDepth.rawValue && $0[1] == SpirvDecoration.builtIn.rawValue }![0]
        #expect(operands(words, .opStore).filter { $0[0] == depth }.count == 1)
    }

    @Test("a fragment that gives no depth has none of it in the module")
    func noDepth() throws {
        for source in [
            Self.painted("pass", "return Painted(height(s.uv))"),
            "class V:\n    position: float4\n\ndef vertex(vertex_index: int) -> V:\n    return V(float4(1.0))\n\ndef fragment(uv: float2) -> float4:\n    return float4(uv, 0.0, 1.0)\n",
        ] {
            let words = try compileValid(source, target: .nucleantUIGraphics)
            #expect(builtIn(words, .fragDepth, in: .fragment).isEmpty)
            #expect(modes(words) == [SpirvExecutionMode.originUpperLeft.rawValue])
        }
    }

    @Test("what a fragment's class may hold")
    func depthMistakes() {
        expectError(Self.painted("glow: float4", "return Painted(float4(1.0), float4(1.0))"), "cannot write `glow` of `Painted`: after the pixel color, the class it returns holds one of `depth`, `depth_greater`, `depth_less`", line: 12)
        expectError(Self.painted("depth: float2", "return Painted(float4(1.0), s.uv)"), "`depth` of `Painted` is the fragment's depth and must be a `float`, not `float2`", line: 12)
        expectError(Self.painted("depth: float\n    depth_less: float", "return Painted(float4(1.0), 0.0, 0.0)"), "twice, as `depth` and `depth_less`", line: 13)
        expectError(Self.painted("depth: float", "h = 1.0"), "must return a `Painted` on every path", line: 12)
        expectError(Self.painted("depth: float", "return Painted(float4(1.0), 0.5)").replacingOccurrences(of: "color: float4", with: "color: float3"), "a class whose first field is that", line: 12)
        expectError(Self.painted("depth: float", "return s.uv").replacingOccurrences(of: "-> Painted", with: "-> float2"), "must return a `float4`, the pixel color", line: 12)
    }

    @Test("OpenGL ES 2 has no depth to write")
    func gles2Depth() {
        do {
            _ = try PySpirv.compileGLES2(Self.painted("depth: float", "return Painted(float4(1.0), 0.5)"), target: .nucleantUIGraphics, options: GLES2Options(positionSize: 3))
            Issue.record("expected an error")
        } catch {
            #expect("\(error)".contains("OpenGL ES 2 cannot write a fragment's depth"), "got: \(error)")
            #expect((error as? PySpirvError)?.line == 12)
        }
    }

    // MARK: Points

    static let points = """
    class Star:
        position: float4
        color: float4
        point_size: float

    def vertex(position: float3, color: float4, size: float) -> Star:
        return Star(float4(position, 1.0), color, point_size=size * 2.0)

    def fragment(s: Star, point_coord: float2) -> float4:
        edge = 1.0 / s.point_size
        return s.color * smoothstep(0.5, 0.5 - edge, distance(point_coord, float2(0.5)))
    """

    @Test("point_size is the size of the point, and a varying like the others")
    func pointSize() throws {
        let words = try compileValid(Self.points, target: .nucleantUIGraphics)
        #expect(builtIn(words, .pointSize, in: .vertex) == [true])
        #expect(builtIn(words, .pointSize, in: .fragment) == [false])
        #expect(builtIn(words, .pointCoord, in: .fragment) == [true])
        let locations = operands(words, .opDecorate).filter { $0[1] == SpirvDecoration.location.rawValue }.map { $0[2] }
        // color and point_size out and in, three attributes, fragColor.
        #expect(locations.sorted() == [0, 0, 0, 0, 1, 1, 1, 2])
    }

    @Test("a vertex stage that gives no size writes none")
    func noPointSize() throws {
        let words = try compileValid(VertexAttributeTests.mesh, target: .nucleantUIGraphics)
        #expect(builtIn(words, .pointSize, in: .vertex).isEmpty)
        #expect(builtIn(words, .pointCoord, in: .fragment).isEmpty)
    }

    @Test("a point's size is a float, and its coordinate the fragment's")
    func pointMistakes() {
        expectError(Self.points.replacingOccurrences(of: "point_size: float", with: "point_size: int").replacingOccurrences(of: "size * 2.0", with: "2"),
                    "must be a `float`, not `int`", line: 6)
        // In a vertex stage it is a name like any other: an attribute.
        let shader = try? PySpirv.compile(Self.points.replacingOccurrences(of: "size: float) ->", with: "size: float, point_coord: float2) ->"), target: .nucleantUIGraphics)
        #expect(shader?.vertexAttributes.last?.name == "point_coord")
    }

    @Test("OpenGL ES 2 has both under its own names")
    func gles2Points() throws {
        let shader = try PySpirv.compileGLES2(Self.points, target: .nucleantUIGraphics, options: GLES2Options(positionSize: 3))
        #expect(shader.vertex.contains("gl_PointSize = "))
        #expect(shader.fragment.contains("gl_PointCoord"))
    }
}

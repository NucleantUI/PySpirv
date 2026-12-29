import Foundation
import Testing
@testable import PySpirv

/// Default values, keyword arguments, and functions handed to functions.
@Suite("Calling the module's functions")
struct FunctionArgumentTests {
    private func names(_ words: SpirvWords) -> [String] {
        words.instructions.filter { $0.opcode == SpirvOp.opName.rawValue }
            .map { SpirvInstruction.decode(string: $0.operands, from: 1).string }
    }

    private func expectError(_ source: String, _ needle: String, line: Int? = nil, target: ShaderTarget = .nucleantUI, sourceLocation: SourceLocation = #_sourceLocation) {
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

    /// `expression` as the whole image, after `defs`; what `spirv-opt` folds it to.
    private func folded(_ defs: String, _ expression: String) throws -> [UInt32]? {
        let shader = try PySpirv.compile("\(defs)\n\ndef main(uv: float2) -> float4:\n    return float4(\(expression))\n", target: .nucleantUI)
        #expect(try Tools.validate(shader) ?? "" == "")
        return try Tools.optimize(shader)?.scalarConstants
    }

    // MARK: Default values and keywords

    static let light = "K = 0.25\n\ndef light(n: float, least: float = K, most: float = 1.0) -> float:\n    return n * 100.0 + least * 10.0 + most\n"

    @Test("arguments by place, by name, or left out", arguments: [
        ("light(1.0)", Float(103.5)), ("light(1.0, 0.5)", 106), ("light(1.0, 0.5, 2.0)", 107),
        ("light(1.0, most=3.0)", 105.5), ("light(most=0.0, n=2.0)", 202.5), ("light(1.0, least=0)", 101),
    ])
    func defaults(_ call: String, _ expected: Float) throws {
        guard let constants = try folded(Self.light, call) else { return }
        #expect(constants.contains(expected.bitPattern), "\(call): \(constants.map(Float.init(bitPattern:)))")
    }

    @Test("a default reads the module's names, not the caller's")
    func defaultScope() throws {
        let constants = try folded("K = 7.0\n\ndef f(x: float, k: float = K) -> float:\n    return x * k\n\ndef g(x: float) -> float:\n    K = 100.0\n    return f(x) + K * 0.0\n", "g(3.0)")
        if let constants { #expect(constants.contains(Float(21).bitPattern)) }
    }

    @Test("a constant reads the module's names, not those of the function using it")
    func constantScope() throws {
        let constants = try folded("A = 2.0\nB = A * 3.0\n\ndef g(x: float) -> float:\n    A = 50.0\n    return x * B + A * 0.0\n", "g(1.5)")
        if let constants { #expect(constants.contains(Float(9).bitPattern), "\(constants.map(Float.init(bitPattern:)))") }
    }

    @Test("what a call may leave out and name")
    func argumentMistakes() {
        func call(_ expression: String) -> String { "\(Self.light)\ndef main(uv: float2) -> float4:\n    return float4(\(expression))\n" }
        expectError(call("light()"), "takes 1 to 3 argument(s), got 0", line: 7)
        expectError(call("light(1.0, 2.0, 3.0, 4.0)"), "takes 1 to 3 argument(s), got 4", line: 7)
        expectError(call("light(least=1.0)"), "missing argument `n`", line: 7)
        expectError(call("light(1.0, n=1.0)"), "parameter `n` given twice", line: 7)
        expectError(call("light(1.0, lest=1.0)"), "has no parameter `lest`", line: 7)
        expectError(call("sin(x=1.0)"), "`sin` takes no keyword arguments", line: 7)
        for list in ["a: float = 1.0, b: float", "a: float = -1.0, b: float, c: float = 2.0", "a: float = K * 2.0,\n      b: float", "a: float2 = float2(1.0), b: tuple[float, float]"] {
            expectError("K = 1.0\n\ndef f(\(list)) -> float:\n    return 1.0\n\ndef main(uv: float2) -> float4:\n    return float4(1.0)\n", "parameter `b` has no default value and follows one that has", line: 3)
        }
        #expect(throws: Never.self) {
            try PySpirv.compile("K = 1.0\n\ndef f(z: float,\n      a: float2 = float2(K), b: float = -K,\n      c: float = K * 2.0, d: Callable[[float], float] = lambda x: x) -> float:\n    return d(z) + a.x + b + c\n\ndef main(uv: float2) -> float4:\n    return float4(f(1.0))\n", target: .nucleantUI)
        }
        expectError("n = 1.0\n\ndef f(x: float = n) -> float:\n    global n\n    n += 1.0\n    return x\n\ndef main(uv: float2) -> float4:\n    return float4(f())\n",
                    "must be a constant, and `n` is a variable", line: 3)
        expectError("def main(uv: float2, time: float = 1.0) -> float4:\n    return float4(time)\n", "is an entry point: the host gives its parameters", line: 1)
        expectError("def f(x: float2 = float3(1.0)) -> float2:\n    return x\n\ndef main(uv: float2) -> float4:\n    return float4(f(), 0.0, 1.0)\n", "float3", line: 1)
    }

    @Test("a name is one function: a second is an error where it stands")
    func definedTwice() {
        expectError("def f(x: float) -> float:\n    return x\n\ndef f(x: float, y: float) -> float:\n    return y\n\ndef main(uv: float2) -> float4:\n    return float4(f(1.0, 2.0))\n",
                    "`f` is already defined on line 1", line: 4)
        expectError(VertexAttributeTests.mesh + "\n\ndef vertex(position: float3) -> Seen:\n    return Seen(float4(position, 1.0), float2(0.0), position)\n", "`vertex` is already defined on line 10", line: 21, target: .nucleantUIGraphics)
    }

    // MARK: Functions as arguments

    static let walked = """
    def dents(at: float2) -> float:
        return 0.5 + 0.5 * sin(at.x * 40.0)

    def flat(at: float2) -> float:
        return 0.25

    def walked(height: Callable[[float2], float], uv: float2, way: float2) -> float2:
        at = uv
        under = 0.0
        for taken in range(16):
            if 1.0 - height(at) <= under:
                break
            at += way / 16.0
            under += 1.0 / 16.0
        return at

    """

    private func walk(_ calls: String, parameters: String = "", defs: String = "") -> String {
        "\(Self.walked)\n\(defs)\ndef main(uv: float2\(parameters)) -> float4:\n    return float4(\(calls), 0.0, 1.0)\n"
    }

    @Test("a function taking a function is compiled once per function handed to it")
    func functionParameters() throws {
        let words = try compileValid(walk("walked(dents, uv, float2(0.1)) + walked(flat, uv, float2(0.1)) + walked(dents, uv, float2(0.2))"), target: .nucleantUI)
        #expect(names(words).filter { $0.hasPrefix("walked") } == ["walked", "walked_2"])
        // The handed-over function is not passed: `uv` and `way` alone are parameters.
        #expect(names(words).filter { $0 == "height" }.isEmpty)
    }

    @Test("a lambda, one with a name, and one reading a texture")
    func lambdas() throws {
        try compileValid(walk("walked(lambda p: fract(p.x), uv, float2(0.1))"), target: .nucleantUI)
        try compileValid(walk("walked(waves, uv, float2(0.1))", defs: "waves = lambda p: sin(p.x)\n"), target: .nucleantUI)
        try compileValid(walk("walked(lambda p: 1.0 - heights(p).x, uv, float2(0.1))", parameters: ", heights: Texture"), target: .nucleantUI)
        // Its result is converted, as a `return` is.
        try compileValid(walk("walked(lambda p: 1, uv, float2(0.1))"), target: .nucleantUI)
        let two = try compileValid(walk("walked(lambda p: p.x, uv, float2(0.1)) + walked(lambda p: p.y, uv, float2(0.1))"), target: .nucleantUI)
        #expect(names(two).filter { $0.hasPrefix("walked") }.count == 2)
    }

    @Test("a function handed on, as a default value, returning nothing, and with more parameters than it is asked for")
    func more() throws {
        try compileValid(walk("steeper(dents, uv)", defs: "def steeper(f: Callable[[float2], float], p: float2) -> float2:\n    return walked(f, p * 2.0, float2(0.1))\n"), target: .nucleantUI)
        try compileValid(walk("d(uv)", defs: "def d(p: float2, f: Callable[[float2], float] = dents) -> float2:\n    return walked(f, p, float2(0.1))\n"), target: .nucleantUI)
        try compileValid(walk("walked(bumps, uv, float2(0.1))", defs: "def bumps(p: float2, k: float = 2.0) -> float:\n    return p.x * k\n"), target: .nucleantUI)
        try compileValid("n = 0.0\n\ndef add():\n    global n\n    n += 1.0\n\ndef twice(f: Callable[[], None]):\n    f()\n    f()\n\ndef main(uv: float2) -> float4:\n    twice(add)\n    return float4(n)\n", target: .nucleantUI)
        // A texture is a parameter's type there as anywhere.
        try compileValid("def read(t: Texture, p: float2) -> float4:\n    return t(p)\n\ndef both(f: Callable[[Texture, float2], float4], a: Texture, p: float2) -> float4:\n    return f(a, p)\n\ndef main(uv: float2, a: Texture) -> float4:\n    return both(read, a, uv)\n", target: .nucleantUI)
        // Unannotated, a lambda's own parameter takes one too.
        try compileValid(walk("apply(dents, uv)", defs: "apply = lambda f, p: float2(f(p), f(p * 2.0))\n"), target: .nucleantUI)
    }

    @Test("a function that itself uses the function it is handed to is no recursion")
    func composed() throws {
        try compileValid(walk("walked(twice, uv, float2(0.1))", defs: "def twice(p: float2) -> float:\n    return walked(dents, p, float2(0.1)).x\n"), target: .nucleantUI)
        expectError(walk("walked(again, uv, float2(0.1))", defs: "def again(p: float2) -> float:\n    return walked(again, p, float2(0.1)).x\n"),
                    "recursion is not allowed in shader code: ")
    }

    @Test("derivatives are the fragment stage's wherever they are handed to")
    func fragmentOnly() throws {
        let source = { (stage: String) in
            """
            class V:
                position: float4
                x: float

            def slope(p: float2) -> float:
                return dfdx(p).x

            def apply(f: Callable[[float2], float], p: float2) -> float:
                return f(p)

            def one(p: float2) -> float:
                return 1.0

            def vertex(position: float2) -> V:
                return V(float4(position, 0.0, 1.0), apply(\(stage), position))

            def fragment(uv: float2) -> float4:
                return float4(apply(slope, uv))
            """
        }
        try compileValid(source("one"), target: .nucleantUIGraphics)
        expectError(source("slope"), "dfdx() is only available in the fragment stage", line: 6, target: .nucleantUIGraphics)
    }

    @Test("what a parameter that takes a function refuses")
    func functionMistakes() {
        let line = Self.walked.split(separator: "\n", omittingEmptySubsequences: false).count + 3
        expectError(walk("walked(uv, uv, uv)"), "`walked` parameter `height` takes a `Callable[[float2], float]`, got `float2`", line: line)
        expectError(walk("walked(other, uv, uv)", defs: "def other(p: float3) -> float:\n    return p.x\n"), "takes a `Callable[[float2], float]`, and `other` is a `Callable[[float3], float]`")
        expectError(walk("walked(lambda: 1.0, uv, uv)"), "the lambda has 0 parameter(s)", line: line)
        expectError(walk("walked(sin, uv, uv)"), "`sin`")
        expectError(walk("walked(main, uv, uv)"), "is the entry point")
        expectError(walk("walked(walked, uv, uv)"), "takes a `Callable[[float2], float]`")
        expectError(walk("f(dents, uv)", defs: "def f(h: Callable[[float2], float], p: float2) -> float2:\n    return p * h\n"), "`h` is a function; call it")
        expectError(walk("f(dents, uv)", defs: "def f(h: Callable[[float2], float], p: float2) -> float2:\n    return float2(h(p, p))\n"), "`h` takes 1 argument(s), got 2")
        expectError(walk("f(dents, uv)", defs: "def f(h: Callable[[float2], float], p: float2) -> float2:\n    return float2(h(at=p))\n"), "pass its arguments by position")
        expectError(walk("f(dents, uv)", defs: "def f(h: Callable, p: float2) -> float2:\n    return p\n"), "`Callable[[float2], float]`")
        expectError(walk("sin(dents)"), "`dents` is a function; call it", line: line)
        expectError("def main(uv: float2) -> float4:\n    k = 2.0\n    return float4(f(lambda p: p.x * k, uv))\n\ndef f(h: Callable[[float2], float], p: float2) -> float:\n    return h(p)\n",
                    "a lambda handed over cannot read `k` of the function it is written in", line: 3)
        expectError("class C:\n    f: Callable[[float2], float]\n\ndef main(uv: float2) -> float4:\n    return float4(1.0)\n", "cannot be a `Callable[[float2], float]`")
        expectError("def main(uv: float2) -> float4:\n    f = g\n    return float4(f(uv))\n\ndef g(p: float2) -> float:\n    return p.x\n", "`g` is a function; call it", line: 2)
        expectError("def main(uv: float2, f: Callable[[float2], float]) -> float4:\n    return float4(f(uv))\n", "is not a shader input", line: 1)
        expectError("def g() -> Callable[[float2], float]:\n    return g\n\ndef main(uv: float2) -> float4:\n    return float4(1.0)\n", "cannot return a `Callable", line: 1)
    }

    @Test("OpenGL ES 2 output has all of it")
    func gles2() throws {
        _ = try PySpirv.compileGLES2(walk("walked(lambda p: fract(p.x), uv, way=float2(0.1)) + walked(dents, uv, float2(0.1))"), target: .nucleantUI)
    }
}

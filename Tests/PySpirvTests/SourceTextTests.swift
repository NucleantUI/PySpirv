import Foundation
import Testing
@testable import PySpirv

@Suite("Source text")
struct SourceTextTests {
    /// The words of the scalar constants of a shader returning `float4(<expression>)`.
    private func constants(_ expression: String, sourceLocation: SourceLocation = #_sourceLocation) throws -> [UInt32] {
        let shader = try PySpirv.compile("def main(uv: float2) -> float4:\n    k = int(uv.x)\n    return float4(\(expression))\n")
        if let result = try Tools.validate(shader) {
            #expect(result.isEmpty, "spirv-val: \(result)", sourceLocation: sourceLocation)
        }
        return SpirvWords(words: shader.spirv).scalarConstants
    }

    @Test("an integer in any base, as a whole argument", arguments: [
        ("0xFF", 255), ("0XaB", 171), ("0x1e", 30), ("0b101", 5), ("0B1_1", 3), ("0o17", 15), ("1_000", 1000), ("0x0", 0), ("255", 255),
        ("2_147_483_647", 2_147_483_647),
    ] as [(String, Int)])
    func bases(literal: String, value: Int) throws {
        #expect(try constants("float(\(literal))").contains(Float(value).bitPattern))
        #expect(try constants("float(k & \(literal))") == [UInt32(value)])
    }

    @Test("an integer only a uint holds keeps its bits, and its value as a float", arguments: [
        ("0x9E3779B9", 0x9E37_79B9), ("2654435761", 2_654_435_761), ("4_294_967_295", UInt32.max), ("0x80000000", 0x8000_0000),
    ] as [(String, UInt32)])
    func wide(literal: String, value: UInt32) throws {
        #expect(try constants("float(uint(\(literal)) >> uint(1))").contains(value))
        #expect(try constants("float(uint(k) * \(literal))").contains(value))
        #expect(try constants("float(k * \(literal))") == [value])
        #expect(try constants("uv.x * \(literal)").contains(Float(value).bitPattern))
    }

    @Test("the smallest int")
    func smallest() throws {
        #expect(try constants("float(max(k, -2147483648))").contains(0x8000_0000))
        #expect(try constants("uv.x + float(-2147483648)").contains(Float(-2_147_483_648).bitPattern))
    }

    @Test("bits read as a float")
    func bits() throws {
        #expect(try constants("uv.x * uintBitsToFloat(0x3F800000)").contains(0x3F80_0000))
    }

    @Test("floats as Python writes them", arguments: [
        ("1.", 1), (".5", 0.5), ("1.e3", 1000), ("1.5e-3", 0.0015), ("1E3", 1000), (".5e+1", 5), ("1_0.2_5", 10.25), ("5000000000.0", 5e9), ("0.", 0),
    ] as [(String, Float)])
    func floats(literal: String, value: Float) throws {
        #expect(try constants("uv.x * \(literal)").contains(value.bitPattern))
        #expect(try constants("max(uv.x, \(literal))").contains(value.bitPattern))
    }

    @Test("wide integers as constants of the module, in a match, and in a list")
    func elsewhere() throws {
        let shader = try PySpirv.compile("""
            GOLDEN = 0x9E3779B9

            def main(uv: float2) -> float4:
                seeds = [uint(GOLDEN), uint(3000000000)]
                h = uint(uv.x) * GOLDEN
                match h:
                    case 0xFFFFFFFF | 4000000000:
                        return float4(1.)
                    case _:
                        return float4(float(h ^ seeds[1]))
            """)
        if let result = try Tools.validate(shader) { #expect(result.isEmpty, "spirv-val: \(result)") }
        let words = SpirvWords(words: shader.spirv)
        #expect(words.scalarConstants.contains(0x9E37_79B9))
        #expect(words.scalarConstants.contains(3_000_000_000))
        let cases = try #require(words.instructions.first { $0.opcode == SpirvOp.opSwitch.rawValue }).operands
        #expect(cases.contains(0xFFFF_FFFF) && cases.contains(4_000_000_000))
    }

    @Test("what is not a number of the text is left alone, and lines stay")
    func otherText() throws {
        for text in [
            "x0xFF = a1 + _2 + v.x3\n", "s = \"0xFF .5\"  # 0xFF 1.\nt = '''\n0b1 a b\n'''\n", "x = f[1:2]\n", "s = 'it\\'s 0x1' + \"\\\\\"\n",
            "naïve0x1 = 1\n", "x = 'unterminated 0x1\ny = 2\n", "s = '''open 0x1\n", "s = 'end\\", "",
        ] {
            #expect(try SourceText.prepared(text) == text)
        }
        #expect(try SourceText.prepared("a = 0x10+.5*-1.\nb = (0b1,0o7)[0x0]\n") == "a = 16+0.5*-1.0\nb = (1,7)[0]\n")
        #expect(try SourceText.prepared("1.if x else 2.") == "1.0if x else 2.0")
        #expect(try SourceText.prepared("m[0].x") == "m[0].x")
    }

    @Test("a file with Windows line endings compiles, and its errors are at the right line")
    func windowsLines() throws {
        let source = "    def main(uv: float2) -> float4:\r\n        a = 0xFF\r\n\r\n        return float4(a)\r\n"
        #expect(try PySpirv.compile(source).spirv == PySpirv.compile(source.replacingOccurrences(of: "\r\n", with: "\n")).spirv)
        do {
            _ = try PySpirv.compile(source.replacingOccurrences(of: "float4(a)", with: "float4(nope)"))
            Issue.record("expected an error")
        } catch let error as PySpirvError {
            #expect(error.line == 4)
        }
    }

    @Test("what no 32 bits hold, complex numbers and malformed ones are errors at their line")
    func errors() {
        for (literal, message) in [
            ("5000000000", "`5000000000` does not fit in 32 bits; as a float it is `5000000000.0`"),
            ("0x1_0000_0000", "`0x1_0000_0000` does not fit in 32 bits"),
            ("99999999999999999999", "does not fit in 32 bits"),
            ("1j", "complex numbers"), ("2.5J", "complex numbers"), ("0b12", "`0b12` is not a number"), ("0xG", "`0xG` is not a number"),
            ("012", "`012` starts with a zero"),
        ] {
            do {
                _ = try constants("max(uv.x, \(literal))")
                Issue.record("\(literal) compiled")
            } catch let error as PySpirvError {
                #expect(error.message.contains(message), "got: \(error)")
                #expect(error.line == 3)
            } catch {
                Issue.record("unexpected error type: \(error)")
            }
        }
    }

    private func error(_ lines: String, contains message: String, line: Int, sourceLocation: SourceLocation = #_sourceLocation) {
        do {
            _ = try PySpirv.compile("def main(uv: float2) -> float4:\n    a = uv.x\n    b = uv.y\n\(lines)    return float4(a, b, 0.0, 1.0)\n")
            Issue.record("compiled: \(lines)", sourceLocation: sourceLocation)
        } catch let error as PySpirvError {
            #expect(error.message.contains(message), "got: \(error)", sourceLocation: sourceLocation)
            #expect(error.line == line, "got: \(error)", sourceLocation: sourceLocation)
        } catch {
            Issue.record("unexpected error type: \(error)", sourceLocation: sourceLocation)
        }
    }

    @Test("a forgotten operator is an error, not the end of the statement")
    func forgottenOperator() {
        error("    a = a * 0.5 b\n", contains: "expected an operator or the end of the line before `b`", line: 4)
        error("    a = 3.0 uv.x\n", contains: "before `uv`", line: 4)
        error("    a = 1.0f\n", contains: "before `f`", line: 4)
        error("    a = (\n        b) sin(a)\n", contains: "before `sin`", line: 5)
        error("    if a > b: a = b 2.0\n", contains: "before `2.0`", line: 4)
        error("    a = 1__0\n", contains: "before `__0`", line: 4)
        error("    \"\"\"a\n    b\"\"\" a\n", contains: "before `a`", line: 5)
    }

    @Test("several statements in a block on one line are an error, not run after it", arguments: [
        "if a > b: a = 1.0; b = 2.0", "for i in range(3): a += 1.0; b += a", "while a > 1.0: a -= 1.0; b += a",
    ])
    func oneLineBlock(source: String) {
        error("    \(source)\n", contains: "a block on one line holds one statement here", line: 4)
    }

    @Test("Python that looks like either and is neither")
    func lookalikes() throws {
        let shader = try PySpirv.compile("""
            from pyspirv import *
            half = lambda x: x * 0.5; TWO = 2.0
            @inline
            def f(x: float) -> float: return x if x > 0.0 else -x
            class Ray:
                at: float2; way: float2

            def main(uv: float2) -> float4:
                "a " 'docstring'
                match = 1; case = 2; type = uv.x; a = 0.0
                if uv.x > 0.5: a = 1.0;
                if not uv.x < 0.5 and uv.y != 0.0: a = 2.0  # one; two
                r = Ray(uv,
                        uv * TWO)
                match match:
                    case 1 | 2:
                        a = half(a)
                    case _:
                        pass
                return float4(f(a), r.at.x if a > 1. else type, float(case), 1.0)
            """)
        if let result = try Tools.validate(shader) { #expect(result.isEmpty, "spirv-val: \(result)") }
        for text in ["from .a import b as c\n", "x = a is not b\n", "x = f'a' rb'b'\n", "x = a[1:2, b]; y = {a: b}\n", "for a in b: c\nelse:\n    d\n",
                     "type X = int\n", "x: int = 1; y = 2\n", "def f(a: b = 1, *, c) -> d: ...\n", "x = a if b else c; y = 1\n", "x = [a\n     for a in b]\n", "async def f():\n    await a\n"] {
            #expect(try SourceText.prepared(text) == text)
        }
    }
}

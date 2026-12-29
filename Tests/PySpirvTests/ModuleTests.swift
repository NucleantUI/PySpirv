import Foundation
import Testing
@testable import PySpirv

/// The `OpName` strings of a module.
private func names(_ words: SpirvWords) -> [String] {
    words.instructions.filter { $0.opcode == SpirvOp.opName.rawValue }.map { string(Array($0.operands.dropFirst())) }
}

/// The `OpString` strings of a module.
private func strings(_ words: SpirvWords) -> [String] {
    words.instructions.filter { $0.opcode == SpirvOp.opString.rawValue }.map { string(Array($0.operands.dropFirst())) }
}

private func string(_ operands: [UInt32]) -> String {
    var bytes: [UInt8] = []
    for word in operands {
        for k in 0..<4 {
            let b = UInt8((word >> (8 * k)) & 0xFF)
            if b == 0 { return String(decoding: bytes, as: UTF8.self) }
            bytes.append(b)
        }
    }
    return String(decoding: bytes, as: UTF8.self)
}

@discardableResult
private func compileModules(_ source: String, _ sources: [String: String], sourceFile: String? = nil, sourceLocation: SourceLocation = #_sourceLocation) throws -> SpirvWords {
    let shader = try PySpirv.compile(source, target: .nucleant, sourceFile: sourceFile, searching: ShaderModules(sources: sources))
    if let result = try Tools.validate(shader) {
        #expect(result.isEmpty, "spirv-val: \(result)", sourceLocation: sourceLocation)
    }
    return SpirvWords(words: shader.spirv)
}

private func moduleError(_ source: String, _ sources: [String: String], contains needle: String, line: Int? = nil, file: String? = nil, sourceLocation: SourceLocation = #_sourceLocation) {
    do {
        _ = try PySpirv.compile(source, target: .nucleant, sourceFile: nil, searching: ShaderModules(sources: sources))
        Issue.record("expected an error containing \"\(needle)\"", sourceLocation: sourceLocation)
    } catch let error as PySpirvError {
        #expect(error.message.contains(needle), "got: \(error)", sourceLocation: sourceLocation)
        if let line { #expect(error.line == line, "got line \(String(describing: error.line))", sourceLocation: sourceLocation) }
        #expect(error.file == file, "got file \(String(describing: error.file))", sourceLocation: sourceLocation)
    } catch {
        Issue.record("unexpected error type: \(error)", sourceLocation: sourceLocation)
    }
}

private let noise = """
    from pyspirv import *

    SCALE = 2.0

    def hash(p: float2) -> float:
        return fract(sin(dot(p, float2(12.9898, 78.233))) * 43758.5453)

    def fbm(p: float2) -> float:
        return hash(p * SCALE) * 0.5 + hash(p) * 0.25

    def unused(p: float2) -> float:
        return no_such_function(p)
    """

@Suite("Modules")
struct ModuleTests {
    @Test("from x import name pulls in the function and what it uses, nothing else")
    func fromImport() throws {
        let words = try compileModules("""
            from pyspirv import *
            from noise import fbm

            def hash(x: float) -> float:
                return x * 2.0

            def main(uv: float2) -> float4:
                return float4(fbm(uv), hash(uv.x), 0.0, 1.0)
            """, ["noise": noise])
        let n = names(words)
        #expect(n.contains("noise.fbm"))
        #expect(n.contains("noise.hash"))
        #expect(n.contains("hash"), "the shader's own `hash` is a different function")
        #expect(!n.contains("noise.unused"))
    }

    @Test("import x, import x as y and x.name reach functions, constants and classes")
    func moduleAccess() throws {
        let geometry = """
            class Ray:
                origin: float3
                direction: float3

            UP = float3(0.0, 1.0, 0.0)

            def at(r: Ray, t: float) -> float3:
                return r.origin + r.direction * t
            """
        let words = try compileModules("""
            import geometry
            import noise as n

            def main(uv: float2) -> float4:
                r: geometry.Ray = geometry.Ray(float3(uv, 0.0), geometry.UP)
                p = geometry.at(r, n.SCALE)
                return float4(p.xy, n.fbm(uv), geometry.UP.y)
            """, ["geometry": geometry, "noise": noise])
        let n = names(words)
        #expect(n.contains("geometry.Ray"))
        #expect(n.contains("geometry.at"))
        #expect(n.contains("noise.fbm"))
    }

    @Test("import * brings in only the names the code uses")
    func star() throws {
        let words = try compileModules("""
            from noise import *

            def main(uv: float2) -> float4:
                return float4(fbm(uv))
            """, ["noise": noise])
        let n = names(words)
        #expect(n.contains("noise.fbm"))
        #expect(!n.contains("noise.unused"))
    }

    @Test("__all__ limits import *; underscored names are private")
    func exports() {
        let lib = """
            __all__ = ["a"]
            def a() -> float:
                return 1.0
            def b() -> float:
                return 2.0
            """
        moduleError("from lib import *\ndef main(uv: float2) -> float4:\n    return float4(b())\n", ["lib": lib], contains: "unknown function `b`")
        moduleError("from lib import *\ndef main(uv: float2) -> float4:\n    return float4(_c())\n",
                    ["lib": "def _c() -> float:\n    return 1.0\n"], contains: "unknown function `_c`")
    }

    @Test("the shader's own names win over import *, and locals over globals")
    func scoping() throws {
        let words = try compileModules("""
            from noise import *

            def fbm(p: float2) -> float:
                return p.x

            def main(uv: float2) -> float4:
                hash = uv.y
                return float4(fbm(uv), hash, 0.0, 1.0)
            """, ["noise": noise])
        let n = names(words)
        #expect(!n.contains("noise.fbm"))
        #expect(!n.contains("noise.hash"))
    }

    @Test("packages: dotted imports, from-package imports, relative imports and re-exports")
    func packages() throws {
        let sources = [
            "shaderlib": "from .noise import fbm\n",
            "shaderlib.noise": "from .util import lerp\n\ndef fbm(p: float2) -> float:\n    return lerp(p.x, p.y, 0.5)\n",
            "shaderlib.util": "def lerp(a: float, b: float, t: float) -> float:\n    return a + (b - a) * t\n",
        ]
        for main in [
            "import shaderlib.noise\ndef main(uv: float2) -> float4:\n    return float4(shaderlib.noise.fbm(uv))\n",
            "from shaderlib import noise\ndef main(uv: float2) -> float4:\n    return float4(noise.fbm(uv))\n",
            "from shaderlib import fbm\ndef main(uv: float2) -> float4:\n    return float4(fbm(uv))\n",
            "from shaderlib.noise import fbm as f\ndef main(uv: float2) -> float4:\n    return float4(f(uv))\n",
        ] {
            let n = names(try compileModules(main, sources))
            #expect(n.contains("shaderlib.noise.fbm"), "\(main)")
            #expect(n.contains("shaderlib.util.lerp"), "\(main)")
        }
    }

    @Test("a module variable keeps its state across the module's functions")
    func moduleVariables() throws {
        let counter = """
            count = 0

            def tick() -> int:
                global count
                count += 1
                return count
            """
        let words = try compileModules("""
            import counter

            def main(uv: float2) -> float4:
                a = counter.tick()
                b = counter.tick()
                return float4(float(a + b + counter.count))
            """, ["counter": counter])
        #expect(names(words).contains("counter.count"))
        #expect(words.has(.opVariable))
    }

    @Test("a module's lambdas are instantiated per argument type")
    func lambdas() throws {
        let words = try compileModules("""
            from ops import sq

            def main(uv: float2) -> float4:
                return float4(sq(uv), sq(uv.x), 1.0)
            """, ["ops": "sq = lambda x: x * x\n"])
        #expect(names(words).filter { $0.hasPrefix("ops.sq") }.count == 2)
    }

    @Test("modules importing each other in a circle")
    func cycles() throws {
        try compileModules("""
            from a import f

            def main(uv: float2) -> float4:
                return float4(f(uv.x))
            """, [
                "a": "import b\n\ndef f(x: float) -> float:\n    return b.g(x) + 1.0\n\ndef h(x: float) -> float:\n    return x\n",
                "b": "import a\n\ndef g(x: float) -> float:\n    return a.h(x) * 2.0\n",
            ])
    }

    @Test("source lines: each imported file gets its OpString and OpLines")
    func sourceLines() throws {
        let words = try compileModules("""
            from noise import fbm

            def main(uv: float2) -> float4:
                return float4(fbm(uv))
            """, ["noise": noise], sourceFile: "main.py")
        #expect(strings(words) == ["main.py", "noise.py"])
        let noiseFile = words.instructions.first { $0.opcode == SpirvOp.opString.rawValue && string(Array($0.operands.dropFirst())) == "noise.py" }!.operands[0]
        let lines = words.instructions.filter { $0.opcode == SpirvOp.opLine.rawValue && $0.operands[0] == noiseFile }.map { $0.operands[1] }
        #expect(lines.contains(6), "hash's return")
        #expect(lines.contains(9), "fbm's return")
    }

    @Test("errors name the module file and its line")
    func errors() {
        let main = "from pyspirv import *\nfrom noise import fbm\ndef main(uv: float2) -> float4:\n    return float4(fbm(uv))\n"
        moduleError("import math\ndef main(uv: float2) -> float4:\n    return float4(1.0)\n", [:], contains: "cannot import `math`", line: 1)
        moduleError(main, [:], contains: "no PySpirv module named `noise`", line: 2)
        moduleError(main, ["noise": "def other() -> float:\n    return 1.0\n"], contains: "module `noise` has no `fbm`", line: 2)
        moduleError(main, ["noise": "import os\ndef fbm(p: float2) -> float:\n    return 1.0\n"], contains: "cannot import `os`", line: 1, file: "noise.py")
        moduleError(main, ["noise": "def fbm(p: float2) -> float:\n    x = 1.0\n    return nope(p)\n"], contains: "unknown function `nope`", line: 3, file: "noise.py")
        moduleError(main, ["noise": "print(1)\ndef fbm(p: float2) -> float:\n    return 1.0\n"], contains: "module-level expressions", line: 1, file: "noise.py")
        moduleError(main, ["noise": "def fbm(p: float2) -> float:\n    return 1.0\ndef fbm(p: float2) -> float:\n    return 2.0\n"], contains: "already defined", line: 3, file: "noise.py")
        moduleError("from a import *\nfrom b import *\ndef main(uv: float2) -> float4:\n    return float4(f())\n",
                    ["a": "def f() -> float:\n    return 1.0\n", "b": "def f() -> float:\n    return 2.0\n"], contains: "comes from both `a` and `b`", line: 4)
        moduleError("import noise\ndef main(uv: float2) -> float4:\n    return float4(noise)\n", ["noise": noise], contains: "not a value", line: 3)
        moduleError("from . import x\ndef main(uv: float2) -> float4:\n    return float4(1.0)\n", [:], contains: "relative import", line: 1)
        moduleError("from noise import fbm\ndef fbm(p: float2) -> float:\n    return 1.0\ndef main(uv: float2) -> float4:\n    return float4(1.0)\n",
                    ["noise": noise], contains: "both imported and defined", line: 1)
    }

    @Test("the modules example compiles from its folder and its library's source")
    func example() throws {
        let folder = examplesDirectory.appendingPathComponent("modules")
        let modules = ShaderModules(paths: [
            .init(directory: folder),
            .init(directory: folder.appendingPathComponent("packages/pyspirv-noise/src")),
        ])
        let file = folder.appendingPathComponent("clouds.py")
        let shader = try PySpirv.compile(String(contentsOf: file, encoding: .utf8), target: .nucleant, sourceFile: "clouds.py", searching: modules)
        if let result = try Tools.validate(shader) { #expect(result.isEmpty, "spirv-val: \(result)") }
        let words = SpirvWords(words: shader.spirv)
        let n = names(words)
        #expect(n.contains("noise.fbm.fbm"))
        #expect(n.contains("palettes.shade"))
        #expect(!n.contains("noise.hash.hash22"))
        #expect(!n.contains("palettes.unused_debug"))
        #expect(strings(words).contains("noise/fbm.py"))
    }

    @Test("the imports tutorial's example compiles: a module, named imports and a package's __all__")
    func importsExample() throws {
        let file = examplesDirectory.appendingPathComponent("imports/orbit.py")
        let shader = try PySpirv.compile(contentsOf: file, target: .nucleantUI)
        if let result = try Tools.validate(shader) { #expect(result.isEmpty, "spirv-val: \(result)") }
        let n = names(SpirvWords(words: shader.spirv))
        for name in ["palette.ramp", "lighting.glow", "lighting.halo", "shapes.star.star", "shapes.ring.ring", "shapes.polar.angle_of"] {
            #expect(n.contains(name), "\(name)")
        }
    }
}

@Suite("PySpirv modules inside an ordinary Python package")
struct OrdinaryPackageTests {
    /// What a library's own `__init__.py` holds, none of it PySpirv.
    static let ordinary = [
        "import os\n",
        "from .scene import Scene\nfrom . import shaders\n",
        "from .scene import *\n",
        "import numpy as np\nCACHE = {}\nprint(os.getcwd())\n",
        "try:\n    import fast\nexcept ImportError:\n    fast = None\n",
        "if True:\n    import os\n",
        "x = = 1\n",
    ]
    static let imports = [
        "from mylib.shaders import tint\n": "tint",
        "from mylib.shaders.shade import tint\n": "tint",
        "from mylib.shaders import shade\n": "shade.tint",
        "from mylib import shaders\n": "shaders.tint",
        "from mylib import shaders as s\n": "s.shade.tint",
        "import mylib.shaders\n": "mylib.shaders.tint",
        "import mylib.shaders.shade\n": "mylib.shaders.shade.tint",
        "import mylib.shaders.shade as s\n": "s.tint",
    ]
    static func sources(_ initializer: String) -> [String: String] {
        [
            "mylib": initializer,
            "mylib.scene": "import os\nclass Scene:\n    pass\n",
            "mylib.shaders": "from .shade import tint\n",
            "mylib.shaders.shade": "def tint(c: float) -> float:\n    return c * 0.5\n",
        ]
    }

    @Test("a package nothing is taken from is not read, in every form of import", arguments: ordinary, imports.keys.sorted())
    func above(initializer: String, form: String) throws {
        let call = Self.imports[form]!
        let n = names(try compileModules("\(form)def main(uv: float2) -> float4:\n    return float4(\(call)(uv.x))\n", Self.sources(initializer)))
        #expect(n.contains("mylib.shaders.shade.tint"))
    }

    @Test("what is taken from the package itself is read, and has to be PySpirv")
    func taken() throws {
        let main = "from mylib import gain\nfrom mylib.shaders import tint\ndef main(uv: float2) -> float4:\n    return float4(tint(uv.x) * gain(uv.y))\n"
        moduleError(main, Self.sources("import os\ndef gain(x: float) -> float:\n    return x\n"), contains: "cannot import `os`", line: 1, file: "mylib/__init__.py")
        moduleError(main, Self.sources("X = 1.0\n"), contains: "module `mylib` has no `gain`", line: 1)
        moduleError(main, Self.sources("x = = 1\n"), contains: "syntax error", file: "mylib/__init__.py")
        let n = names(try compileModules(main, Self.sources("def gain(x: float) -> float:\n    return x\n")))
        #expect(n.contains("mylib.gain"))
        moduleError("import mylib\ndef main(uv: float2) -> float4:\n    return float4(1.0)\n", Self.sources("import os\n"), contains: "cannot import `os`", line: 1, file: "mylib/__init__.py")
    }

    @Test("a package's own name comes before a submodule's, as before", arguments: [
        "from .fbm import fbm\n", "from .fbm import *\n", "from .again import *\n",
    ])
    func ownNameFirst(initializer: String) throws {
        let sources = [
            "noise": initializer,
            "noise.fbm": "def fbm(p: float2) -> float:\n    return p.x\n",
            "noise.again": "from .fbm import *\n",
        ]
        let n = names(try compileModules("from noise import fbm\ndef main(uv: float2) -> float4:\n    return float4(fbm(uv))\n", sources))
        #expect(n.contains("noise.fbm.fbm"))
    }

    @Test("a package that says so is one, alone too")
    func packageKey() throws {
        moduleError("from lib import f\ndef main(uv: float2) -> float4:\n    return float4(f(uv.x))\n",
                    ["lib.__init__": "from .missing import f\n"], contains: "no PySpirv module named `lib.missing`", line: 1, file: "lib/__init__.py")
    }

    @Test("modules that import each other through their package")
    func circles() throws {
        // p's names are looked up while p.d and p.e, which import p back, are being read.
        let sources = [
            "p": "from .x import a\nfrom .d import n\n",
            "p.x": "from . import n\n\ndef a(x: float) -> float:\n    return n(x)\n",
            "p.d": "from .e import g\n\ndef n(x: float) -> float:\n    return x\n\ndef m(x: float) -> float:\n    return g(x)\n",
            "p.e": "from . import n\n\ndef g(x: float) -> float:\n    return n(x) * 2.0\n",
        ]
        let n = names(try compileModules("from p import a\nfrom p.d import m\ndef main(uv: float2) -> float4:\n    return float4(a(uv.x) + m(uv.y))\n", sources))
        #expect(n.contains("p.d.n"))
        #expect(n.contains("p.e.g"))
    }
}

@Suite("Module discovery")
struct ModuleDiscoveryTests {
    /// A shader folder with a local module, inside a project whose `.venv`
    /// holds a declared shader library (installed, and one editable through
    /// a `.pth`) and an undeclared Python package.
    private func project() throws -> (root: URL, shader: URL) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("pyspirv-modules-\(UUID().uuidString)")
        func write(_ path: String, _ text: String) throws {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        let site = ".venv/lib/python3.13/site-packages"
        try write("\(site)/noise/__init__.py", "def fbm(p: float2) -> float:\n    return p.x\n")
        try write("\(site)/pyspirv_noise-0.1.0.dist-info/entry_points.txt", "[console_scripts]\nx = y:z\n\n[pyspirv.modules]\nnoise = noise\n")
        try write("\(site)/numpy/__init__.py", "import sys\n")
        try write("\(site)/numpy-2.0.dist-info/METADATA", "Name: numpy\n")
        try write("\(site)/_editable_impl_colors.pth", "\(root.path)/colors-src/src\nimport _virtualenv\n")
        try write("\(site)/colors-0.1.0.dist-info/entry_points.txt", "[pyspirv.modules]\ncolors = colors.palette:unused\n")
        try write("colors-src/src/colors/__init__.py", "RED = float3(1.0, 0.0, 0.0)\n")
        try write("shaders/local.py", "def half(x: float) -> float:\n    return x * 0.5\n")
        try write("shaders/main.py", "")
        return (root, root.appendingPathComponent("shaders/main.py"))
    }

    @Test("the script's folder, then the nearest .venv's declared packages, editable ones included")
    func discover() throws {
        let (root, shader) = try project()
        defer { try? FileManager.default.removeItem(at: root) }
        let modules = ShaderModules.discover(near: shader, environment: [:])
        #expect(modules.paths.first?.directory.lastPathComponent == "shaders")
        #expect(modules.paths.first?.allowed == nil)
        #expect(modules.paths.dropFirst().allSatisfy { $0.allowed == Swift.Set(["noise", "colors.palette"]) })

        try "from noise import fbm\nfrom colors import RED\nimport local\ndef main(uv: float2) -> float4:\n    return float4(RED * local.half(fbm(uv)), 1.0)\n"
            .write(to: shader, atomically: true, encoding: .utf8)
        let words = SpirvWords(words: try PySpirv.compile(contentsOf: shader, target: .nucleant).spirv)
        #expect(names(words).contains("noise.fbm"))
        #expect(names(words).contains("local.half"))
    }

    @Test("a shader with no .venv above it compiles: the search stops at the root")
    func noVenv() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pyspirv-novenv-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let shader = root.appendingPathComponent("main.py")
        try "def main(uv: float2) -> float4:\n    return float4(uv, 0.0, 1.0)\n".write(to: shader, atomically: true, encoding: .utf8)
        // A folder URL ends in `/`; walking up from one reaches `file:///`.
        #expect(ShaderModules.nearestVenv(from: root) == nil)
        #expect(ShaderModules.discover(near: shader, environment: [:]).paths.count == 1)
        _ = try PySpirv.compile(contentsOf: shader, target: .nucleant)
    }

    @Test("installed: PySpirv modules declared inside an ordinary Python package")
    func insideOrdinaryPackage() throws {
        let (root, shader) = try project()
        defer { try? FileManager.default.removeItem(at: root) }
        let site = root.appendingPathComponent(".venv/lib/python3.13/site-packages")
        for (path, text) in [
            "mylib/__init__.py": "import os\nfrom .scene import *\n",
            "mylib/scene.py": "import os\n",
            "mylib/shaders/__init__.py": "from .shade import tint\n",
            "mylib/shaders/shade.py": "def tint(c: float) -> float:\n    return c * 0.5\n",
            "mylib-1.0.dist-info/entry_points.txt": "[pyspirv.modules]\nmylib = mylib.shaders\n",
        ] {
            let url = site.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        for (form, call) in OrdinaryPackageTests.imports {
            try "\(form)def main(uv: float2) -> float4:\n    return float4(\(call)(uv.x))\n".write(to: shader, atomically: true, encoding: .utf8)
            let words = SpirvWords(words: try PySpirv.compile(contentsOf: shader, target: .nucleant).spirv)
            #expect(names(words).contains("mylib.shaders.shade.tint"), "\(form)")
        }
        // Beside the declared package nothing of it is PySpirv.
        try "from mylib.scene import x\ndef main(uv: float2) -> float4:\n    return float4(1.0)\n".write(to: shader, atomically: true, encoding: .utf8)
        #expect(throws: PySpirvError.self) { try PySpirv.compile(contentsOf: shader, target: .nucleant) }
    }

    @Test("an installed package that declares no pyspirv.modules entry point cannot be imported")
    func undeclared() throws {
        let (root, shader) = try project()
        defer { try? FileManager.default.removeItem(at: root) }
        try "import numpy\ndef main(uv: float2) -> float4:\n    return float4(1.0)\n".write(to: shader, atomically: true, encoding: .utf8)
        do {
            _ = try PySpirv.compile(contentsOf: shader, target: .nucleant)
            Issue.record("expected an error")
        } catch let error as PySpirvError {
            #expect(error.message.contains("`numpy/__init__.py` is installed but is not a PySpirv module"), "got: \(error)")
            #expect(error.line == 1)
        }
    }

    @Test("a library installed under pyspirv (pyspirv.stdlib): imported in every form, next to the builtins", arguments: [false, true])
    func underPyspirv(editable: Bool) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("pyspirv-stdlib-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        func write(_ path: String, _ text: String) throws {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        let site = ".venv/lib/python3.13/site-packages"
        // The editor stubs: never read by the compiler, and nothing beside `stdlib` under them is importable.
        try write("\(site)/pyspirv/__init__.py", "from typing import Any\n")
        try write("\(site)/pyspirv/secret.py", "X = 1.0\n")
        try write("\(site)/pyspirv-0.1.0.dist-info/METADATA", "Name: pyspirv\n")
        try write("\(site)/pyspirv_stdlib-0.1.0.dist-info/entry_points.txt", "[pyspirv.modules]\nstdlib = pyspirv.stdlib\n")
        // Installed, the library's files join the stubs' folder; editable, a `.pth` points at its source.
        let library = editable ? "stdlib-src/src" : site
        if editable { try write("\(site)/_pyspirv_stdlib.pth", "\(root.path)/stdlib-src/src\n") }
        try write("\(library)/pyspirv/stdlib/__init__.py", "\"\"\"The library.\"\"\"\n")
        try write("\(library)/pyspirv/stdlib/fragment/__init__.py", "")
        try write("\(library)/pyspirv/stdlib/fragment/shapes.py", "from pyspirv import *\nfrom .matrix import rotate2d\n\ndef circle(p: float2, r: float) -> float:\n    return step(length(rotate2d(PI) * p), r)\n")
        try write("\(library)/pyspirv/stdlib/fragment/matrix.py", "from pyspirv import *\n\ndef rotate2d(a: float) -> float2x2:\n    return float2x2(cos(a), sin(a), -sin(a), cos(a))\n")
        try write("shaders/main.py", "")
        let shader = root.appendingPathComponent("shaders/main.py")

        for source in [
            "from pyspirv import *\nfrom pyspirv.stdlib.fragment.shapes import circle\ndef main(uv: float2) -> float4:\n    return float4(circle(uv, 0.5))\n",
            "from pyspirv import *\nfrom pyspirv.stdlib.fragment import shapes\ndef main(uv: float2) -> float4:\n    return float4(shapes.circle(uv, 0.5))\n",
            "import pyspirv.stdlib.fragment.shapes as shapes\ndef main(uv: float2) -> float4:\n    return float4(shapes.circle(uv, 0.5))\n",
            "import pyspirv\nimport pyspirv.stdlib.fragment.shapes\ndef main(uv: pyspirv.float2) -> pyspirv.float4:\n    return pyspirv.float4(pyspirv.stdlib.fragment.shapes.circle(uv, pyspirv.sin(0.5)))\n",
        ] {
            try source.write(to: shader, atomically: true, encoding: .utf8)
            let compiled = try PySpirv.compile(contentsOf: shader, target: .nucleant)
            if let result = try Tools.validate(compiled) { #expect(result.isEmpty, "spirv-val: \(result)") }
            let n = names(SpirvWords(words: compiled.spirv))
            #expect(n.contains("pyspirv.stdlib.fragment.shapes.circle"), "\(source)")
            #expect(n.contains("pyspirv.stdlib.fragment.matrix.rotate2d"), "\(source)")
        }

        try "from pyspirv.secret import X\ndef main(uv: float2) -> float4:\n    return float4(X)\n".write(to: shader, atomically: true, encoding: .utf8)
        do {
            _ = try PySpirv.compile(contentsOf: shader, target: .nucleant)
            Issue.record("expected an error")
        } catch let error as PySpirvError {
            #expect(error.message.contains("`pyspirv/secret.py` is installed but is not a PySpirv module"), "got: \(error)")
        }
    }

    @Test("modules: handed over as sources, packages under pyspirv included")
    func moduleSources() throws {
        let sources = [
            "pyspirv.stdlib": "",
            "pyspirv.stdlib.fragment": "",
            "pyspirv.stdlib.fragment.sdf": "from pyspirv import *\n\ndef sd_circle(p: float2, r: float) -> float:\n    return length(p) - r\n",
            "palettes": "SUNSET = float3(1.0, 0.5, 0.2)\n",
        ]
        let shader = try PySpirv.compile("""
            from pyspirv import *
            from pyspirv.stdlib.fragment.sdf import sd_circle
            import palettes
            def main(uv: float2) -> float4:
                return float4(palettes.SUNSET * sd_circle(uv - 0.5, 0.3), 1.0)
            """, target: .nucleant, modules: sources)
        let n = names(SpirvWords(words: shader.spirv))
        #expect(n.contains("pyspirv.stdlib.fragment.sdf.sd_circle"))
        #expect(throws: PySpirvError.self) {
            try PySpirv.compile("import palettes\ndef main(uv: float2) -> float4:\n    return float4(1.0)\n", target: .nucleant, modules: [String: String]())
        }
    }

    @Test("modules: names the site-packages folder, as a URL or a path")
    func sitePackagesArgument() throws {
        let (root, shader) = try project()
        defer { try? FileManager.default.removeItem(at: root) }
        let site = root.appendingPathComponent(".venv/lib/python3.13/site-packages")
        let source = "from noise import fbm\nfrom colors import RED\ndef main(uv: float2) -> float4:\n    return float4(RED * fbm(uv), 1.0)\n"
        let byURL = try PySpirv.compile(source, target: .nucleant, modules: site)
        let byPath = try PySpirv.compile(source, target: .nucleant, modules: site.path)
        #expect(byURL.spirv == byPath.spirv)
        #expect(names(SpirvWords(words: byURL.spirv)).contains("noise.fbm"))

        // Without it, only `pyspirv` can be imported.
        #expect(throws: PySpirvError.self) { try PySpirv.compile(source, target: .nucleant) }

        // A file takes the given folder instead of its nearest .venv; its own folder still comes first.
        try "import local\n\(source)".write(to: shader, atomically: true, encoding: .utf8)
        let other = root.appendingPathComponent("empty-site")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        #expect(throws: PySpirvError.self) { try PySpirv.compile(contentsOf: shader, target: .nucleant, modules: other.path) }
        _ = try PySpirv.compile(contentsOf: shader, target: .nucleant, modules: site)
    }

    // MARK: A stage out of a module

    static let lib = """
    from pyspirv import *

    HALF = 0.5

    class Placement:
        view_projection: float4x4

    class Seen:
        position: float4
        uv: float2

    def scaled(p: float3) -> float3:
        return p * HALF

    def vertex(position: float3, texcoord: float2, placement: Placement) -> Seen:
        return Seen(placement.view_projection * float4(scaled(position), 1.0), texcoord)

    def fragment(s: Seen, tint: Texture) -> float4:
        return tint(s.uv)
    """

    private func compileStages(_ source: String, _ sources: [String: String] = ["lib": Self.lib]) throws -> CompiledShader {
        let shader = try PySpirv.compile(source, target: .nucleantUIGraphics, sourceFile: "mat.py", searching: ShaderModules(sources: sources))
        #expect(try Tools.validate(shader) ?? "" == "")
        return shader
    }

    @Test("a stage imported by name is the module's own", arguments: [
        "from lib import Seen, vertex\n",
        "from lib import *\n",
        "from lib import Seen, vertex as vertex\n",
        "import lib\nfrom lib import vertex\nfrom lib import Seen\n",
    ])
    func importedStage(_ imports: String) throws {
        let shader = try compileStages(imports + "\ndef fragment(s: Seen, albedo: Texture) -> float4:\n    return albedo(s.uv) * float4(0.5)\n")
        #expect(shader.vertexEntryPoint == "vertex_main")
        #expect(shader.vertexAttributes.map(\.name) == ["position", "texcoord"])
        #expect(shader.classInputs.map(\.className) == ["lib.Placement"])
        // `lib.fragment` stays out: the module has its own, also beside `*`.
        let all = names(SpirvWords(words: shader.spirv))
        #expect(all.contains("uTex_albedo") && !all.contains("uTex_tint"))
        #expect(strings(SpirvWords(words: shader.spirv)).contains("lib.py"), "its lines are the library's")
    }

    @Test("both stages, one under another name, one through a package, and a single-stage target's `main`")
    func importedStages() throws {
        let both = try compileStages("from lib import vertex, fragment\n")
        #expect(names(SpirvWords(words: both.spirv)).contains("uTex_tint"))
        _ = try compileStages("from lib import Seen, vertex_lit as vertex\n\ndef fragment(uv: float2) -> float4:\n    return float4(uv, 0.0, 1.0)\n",
                              ["lib": Self.lib.replacingOccurrences(of: "def vertex(", with: "def vertex_lit(")])
        _ = try compileStages("from kit import vertex, fragment\n", ["kit": "from .lib import vertex, fragment\n", "kit.lib": Self.lib])
        try compileModules("from lib import main\n", ["lib": "def main(uv: float2) -> float4:\n    return float4(uv, 0.0, 1.0)\n"])
    }

    @Test("an assignment makes no entry point, and says what does", arguments: [
        "import lib\nfrom lib import Seen\nvertex = lib.vertex\n",
        "from lib import Seen\n\nvertex = lambda position: Seen(position, position.xy)\n",
    ])
    func assignedStage(_ source: String) {
        do {
            _ = try compileStages(source + "\ndef fragment(uv: float2) -> float4:\n    return float4(uv, 0.0, 1.0)\n")
            Issue.record("expected an error")
        } catch let error as PySpirvError {
            #expect(error.message.contains("import one by that name, `from lib import vertex`") && error.line == 3, "got: \(error)")
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test("an error in an imported stage is at its line in its file")
    func importedStageErrors() {
        func expectError(_ lib: String, _ needle: String, line: Int, sourceLocation: SourceLocation = #_sourceLocation) {
            do {
                _ = try compileStages("from lib import vertex\n\ndef fragment(uv: float2) -> float4:\n    return float4(1.0)\n", ["lib": lib])
                Issue.record("expected an error", sourceLocation: sourceLocation)
            } catch let error as PySpirvError {
                #expect(error.message.contains(needle) && error.file == "lib.py" && error.line == line, "got: \(error)", sourceLocation: sourceLocation)
            } catch {
                Issue.record("unexpected \(error)", sourceLocation: sourceLocation)
            }
        }
        expectError(Self.lib.replacingOccurrences(of: "scaled(position)", with: "scaled(positoin)"), "`positoin` is not defined", line: 16)
        expectError(Self.lib.replacingOccurrences(of: "position: float4", with: "position: float3"), "is the position and must be a `float4`", line: 15)
        // Not a function, so not a stage.
        #expect(throws: PySpirvError.self) { try compileStages("from lib import HALF as vertex\n\ndef fragment(uv: float2) -> float4:\n    return float4(1.0)\n") }
    }

    @Test("a module's function takes its own names for default values, and functions of the shader")
    func importedCalls() throws {
        let words = try compileModules("""
        from lib import walked

        def dents(p: float2) -> float:
            return p.x

        def main(uv: float2) -> float4:
            return float4(walked(dents, uv) + walked(lambda p: p.y, uv, k=2.0))
        """, ["lib": """
        K = 0.125

        def walked(height: Callable[[float2], float], p: float2, k: float = K) -> float:
            return height(p) * k
        """])
        #expect(words.scalarConstants.contains(Float(0.125).bitPattern))
        #expect(names(words).contains("lib.walked") && names(words).contains("lib.walked_2"))
    }
}

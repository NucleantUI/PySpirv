//
//  ModuleLinker.swift
//  PySpirv
//
//  Resolves a shader's imports of other PySpirv modules and pulls the
//  definitions it uses into the shader, as if they were written there.
//
//  Every module an import names is found (`ShaderModules`), parsed and
//  scanned for its top-level definitions and imports. The packages above it
//  are only found: a package's own source is read when something is taken
//  from the package itself, so shader modules can live inside an ordinary
//  Python package, whose `__init__.py` is not PySpirv. Then the shader is
//  walked: a name that resolves to another module's definition — directly
//  (`from noise import fbm`), through the module (`noise.fbm`), through a
//  wildcard (`from noise import *`) or re-exported along a chain of modules —
//  is renamed to that definition's qualified name, `noise.fbm`, and the
//  definition joins the shader, itself walked the same way in its own
//  module. Only what is reached that way is included; a `*` brings in no
//  more than the names the code uses. Qualified names contain a `.`, so they
//  never clash with the shader's own names or another module's.
//

import PySwiftAST

final class ModuleLinker {
    /// A parsed module: what it defines at the top level and what its imports bind.
    final class LoadedModule {
        /// Dotted name; "" for the shader being compiled.
        let name: String
        /// For errors and `OpString`; nil for the shader being compiled.
        let file: String?
        let isPackage: Bool
        /// Its text, parsed when first asked for.
        private(set) lazy var body: Result<[Statement], any Error> = Result { try PySpirv.parse(source).body }
        private let source: String
        /// Scanned: what follows is filled in. See `ModuleLinker.read`.
        fileprivate(set) var isRead = false
        /// `def`, `class` and `NAME = ...` at the top level, by name.
        var definitions: [String: Statement] = [:]
        /// Names bound by `import` / `from ... import`.
        var bindings: [String: ImportBinding] = [:]
        /// `from x import *`, by module name.
        var stars: [(module: String, line: Int)] = []
        /// `__all__`: the names `*` exports, when declared.
        var exports: [String]?

        init(name: String, file: String?, isPackage: Bool, source: String) {
            self.name = name
            self.file = file
            self.isPackage = isPackage
            self.source = source
        }

        var isMain: Bool { name.isEmpty }
        /// `pyspirv`: the compiler's builtins, never read from a file. Only
        /// the modules installed under it (`pyspirv.stdlib`) are loaded.
        var isBuiltin: Bool { name == "pyspirv" }
    }

    enum ImportBinding {
        /// `import a.b` binds `a` to the module `a`; `import a.b as c` binds `c` to `a.b`.
        case module(String)
        /// `from a import x`: whatever `x` is in `a` (a definition, another import, a submodule).
        case member(module: String, name: String, line: Int)
    }

    enum Binding {
        case symbol(LoadedModule, String)
        case module(LoadedModule)
    }

    let modules: ShaderModules
    private var loaded: [String: LoadedModule] = [:]
    /// The modules read, in order, and how many of them have had their
    /// imports validated.
    private var readOrder: [LoadedModule] = []
    private var validated = 0
    /// Inside the outermost `read`, which validates for the ones within it.
    private var isReading = false
    /// Definitions pulled in so far, by qualified name (and ones being pulled in).
    private var included: Swift.Set<String> = []
    private var output: [Statement] = []
    /// Qualified name -> the file it came from.
    private(set) var origins: [String: String] = [:]
    private var resolving: Swift.Set<String> = []

    init(modules: ShaderModules) {
        self.modules = modules
    }

    /// The shader with every definition it uses from other modules added
    /// before its own statements and its module imports removed. An entry
    /// point it imports by name, and does not define, is that module's:
    /// `from lib import vertex`. A shader that imports nothing besides
    /// `pyspirv` comes back as it is.
    func link(_ module: Module, entryPoints: [String] = []) throws -> Module {
        let body = module.body
        guard body.contains(where: Self.importsOtherModule) else { return module }

        let main = LoadedModule(name: "", file: nil, isPackage: false, source: "")
        try read(main, body)

        let rewriter = ModuleRewriter(linker: self, module: main)
        for stmt in body {
            switch stmt {
            case .importStmt, .importFrom:
                if Self.importsOtherModule(stmt) { continue }
                output.append(stmt)
            default:
                // Rewritten first: what it pulls in goes ahead of it.
                let rewritten = try rewriter.topLevel(stmt, renamedTo: nil)
                output.append(rewritten)
            }
        }
        for name in entryPoints where main.definitions[name] == nil {
            guard case .symbol(let m, let original)? = try resolve(name, in: main, line: 1),
                  case .functionDef? = m.definitions[original] else { continue }
            origins[name] = m.file
            output.append(try PySpirvError.attributing(to: m.file) {
                try ModuleRewriter(linker: self, module: m).topLevel(m.definitions[original]!, renamedTo: name)
            })
        }
        return .module(output)
    }

    /// An import of something other than `pyspirv`.
    private static func importsOtherModule(_ stmt: Statement) -> Bool {
        switch stmt {
        case .importStmt(let i): return i.names.contains { !ShaderProgram.isShaderModule($0.name) }
        case .importFrom(let i): return i.level > 0 || !ShaderProgram.isShaderModule(i.module ?? "")
        default: return false
        }
    }

    // MARK: - Loading

    /// Finds `name`, which an import names.
    private func find(_ name: String, line: Int) throws -> LoadedModule {
        guard let module = try findIfPresent(name, line: line) else {
            throw PySpirvError("cannot import `\(name)`: no PySpirv module named `\(name)` (shader code can import `pyspirv` and PySpirv modules only)", line: line)
        }
        return module
    }

    /// Finds `name` and the packages above it, reading none of them.
    private func findIfPresent(_ name: String, line: Int) throws -> LoadedModule? {
        if let m = loaded[name] { return m }
        if ShaderProgram.isShaderModule(name) {
            let builtin = LoadedModule(name: name, file: nil, isPackage: true, source: "")
            builtin.isRead = true
            loaded[name] = builtin
            return builtin
        }
        let parts = name.split(separator: ".")
        if parts.count > 1 {
            let parent = parts.dropLast().joined(separator: ".")
            guard let p = try findIfPresent(parent, line: line), p.isPackage else { return nil }
        }
        switch modules.locate(name) {
        case .missing:
            return nil
        case .notShaderModule(let file):
            throw PySpirvError("cannot import `\(name)`: `\(file)` is installed but is not a PySpirv module (its package declares no `pyspirv.modules` entry point)", line: line)
        case .found(let located):
            let module = LoadedModule(name: name, file: located.file, isPackage: located.isPackage, source: located.source)
            loaded[name] = module
            return module
        }
    }

    /// Scans `m`, unless it has been: from here on it has to be a PySpirv
    /// module, its imports included.
    private func read(_ m: LoadedModule, _ body: [Statement]? = nil) throws {
        guard !m.isRead else { return }
        m.isRead = true
        readOrder.append(m)
        let isOutermost = !isReading
        isReading = true
        defer { if isOutermost { isReading = false } }
        try PySpirvError.attributing(to: m.file) { try scan(m, body ?? m.body.get()) }
        // Modules may import each other: a name is looked up once none is
        // halfway through being scanned, or being resolved.
        while isOutermost, validated < readOrder.count {
            let next = readOrder[validated]
            validated += 1
            try PySpirvError.attributing(to: next.file) { try validateImports(next) }
        }
    }

    /// Records the top-level definitions, then finds what the imports name.
    /// The shader's own other statements are left to `ShaderProgram`; a
    /// module may only define and import.
    private func scan(_ m: LoadedModule, _ body: [Statement]) throws {
        func define(_ name: String, _ stmt: Statement, line: Int) throws {
            if m.definitions[name] != nil {
                guard m.isMain else { throw PySpirvError("`\(name)` is already defined at module level", line: line) }
                return   // ShaderProgram reports it
            }
            m.definitions[name] = stmt
        }
        for stmt in body {
            switch stmt {
            case .functionDef(let d):
                try define(d.name, stmt, line: d.lineno)
            case .classDef(let c):
                try define(c.name, stmt, line: c.lineno)
            case .assign(let a):
                if a.targets.count == 1, case .name(let n) = a.targets[0] {
                    if n.id == "__all__" {
                        m.exports = try Self.exportList(a.value, line: a.lineno)
                    } else {
                        try define(n.id, stmt, line: a.lineno)
                    }
                } else if !m.isMain {
                    throw PySpirvError("module-level assignment must be `NAME = <constant expression>`", line: a.lineno)
                }
            case .annAssign(let a):
                if case .name(let n) = a.target, a.value != nil {
                    try define(n.id, stmt, line: a.lineno)
                } else if !m.isMain {
                    throw PySpirvError("module-level assignment must be `NAME: type = <constant expression>`", line: a.lineno)
                }
            case .importStmt, .importFrom, .pass, .blank:
                break
            case .expr(let e):
                if case .constant = e.value { break }
                if !m.isMain { throw PySpirvError("module-level expressions are not allowed", line: e.lineno) }
            default:
                if !m.isMain {
                    throw PySpirvError("a PySpirv module may only define functions, classes and constants, and import", line: stmt.lineno)
                }
            }
        }
        for stmt in body {
            switch stmt {
            case .importStmt(let imp):
                for alias in imp.names where !ShaderProgram.isShaderModule(alias.name) {
                    try read(find(alias.name, line: imp.lineno))
                    if let asName = alias.asName {
                        try bind(asName, .module(alias.name), in: m, line: imp.lineno)
                    } else {
                        let top = String(alias.name.split(separator: ".")[0])
                        try bind(top, .module(top), in: m, line: imp.lineno)
                    }
                }
            case .importFrom(let imp):
                if imp.level == 0, ShaderProgram.isShaderModule(imp.module ?? "") { continue }
                let source = try absoluteModule(imp, in: m)
                let found = try find(source, line: imp.lineno)
                for alias in imp.names {
                    if alias.name == "*" {
                        try read(found)
                        m.stars.append((source, imp.lineno))
                    } else {
                        try bind(alias.asName ?? alias.name, .member(module: source, name: alias.name, line: imp.lineno), in: m, line: imp.lineno)
                    }
                }
            default:
                break
            }
        }
    }

    private func bind(_ name: String, _ binding: ImportBinding, in m: LoadedModule, line: Int) throws {
        if m.definitions[name] != nil {
            throw PySpirvError("`\(name)` is both imported and defined at module level", line: line)
        }
        if let existing = m.bindings[name] {
            switch (existing, binding) {
            case (.module(let a), .module(let b)) where a == b: return
            case (.member(let a, let x, _), .member(let b, let y, _)) where a == b && x == y: return
            default: throw PySpirvError("`\(name)` is imported twice, as different things", line: line)
            }
        }
        m.bindings[name] = binding
    }

    /// `from .x import y` / `from .. import y` inside a package, made absolute.
    private func absoluteModule(_ imp: ImportFrom, in m: LoadedModule) throws -> String {
        guard imp.level > 0 else { return imp.module ?? "" }
        guard !m.isMain else {
            throw PySpirvError("relative import in the shader itself: it is not part of a package", line: imp.lineno)
        }
        var package = m.name.split(separator: ".").map(String.init)
        if !m.isPackage { package.removeLast() }
        guard imp.level - 1 < package.count else {
            throw PySpirvError("relative import goes above the top-level package", line: imp.lineno)
        }
        package.removeLast(imp.level - 1)
        if let module = imp.module { package.append(module) }
        return package.joined(separator: ".")
    }

    /// `__all__ = ["a", "b"]` (a list or tuple of strings).
    private static func exportList(_ value: Expression, line: Int) throws -> [String] {
        let elements: [Expression]
        switch value {
        case .list(let l): elements = l.elts
        case .tuple(let t): elements = t.elts
        default: throw PySpirvError("`__all__` must be a list of names", line: line)
        }
        return try elements.map {
            guard case .constant(let c) = $0, case .string(let s) = c.value else {
                throw PySpirvError("`__all__` must be a list of names", line: line)
            }
            return s
        }
    }

    /// Resolves every `from x import y` up front, so a name that does not
    /// exist is an error even when nothing uses it, as in Python.
    private func validateImports(_ m: LoadedModule) throws {
        for (_, binding) in m.bindings.sorted(by: { $0.key < $1.key }) {
            if case .member(let source, let name, let line) = binding {
                if case .module(let d) = try resolveMember(loaded[source]!, name, line: line) { try read(d) }
            }
        }
    }

    // MARK: - Resolution

    /// What `name` means at the top level of `m`; nil when `m` does not bind
    /// it (a builtin, an input, or simply undefined).
    func resolve(_ name: String, in m: LoadedModule, line: Int) throws -> Binding? {
        try read(m)
        if m.definitions[name] != nil { return .symbol(m, name) }
        let key = m.name + "|" + name
        guard !resolving.contains(key) else {
            throw PySpirvError("`\(name)` is imported in a circle", line: line)
        }
        resolving.insert(key)
        defer { resolving.remove(key) }

        if let binding = m.bindings[name] {
            switch binding {
            case .module(let d):
                return .module(loaded[d]!)
            case .member(let source, let member, let importLine):
                return try PySpirvError.attributing(to: m.file) {
                    try resolveMember(loaded[source]!, member, line: importLine)
                }
            }
        }
        var found: (binding: Binding, from: String)?
        for star in m.stars {
            guard let b = try exported(name, from: loaded[star.module]!, line: star.line) else { continue }
            if let previous = found, !Self.same(previous.binding, b) {
                throw PySpirvError("`\(name)` comes from both `\(previous.from)` and `\(star.module)` (`import *`); import it by name", line: line)
            }
            found = (b, star.module)
        }
        return found?.binding
    }

    /// `name` as `from s import *` sees it: public names, or `__all__`.
    private func exported(_ name: String, from s: LoadedModule, line: Int) throws -> Binding? {
        if let exports = s.exports {
            guard exports.contains(name) else { return nil }
        } else if name.hasPrefix("_") {
            return nil
        }
        return try PySpirvError.attributing(to: s.file) { try resolve(name, in: s, line: line) }
    }

    /// `d`'s submodule `name`, when there is one.
    func submodule(_ d: LoadedModule, _ name: String, line: Int) throws -> LoadedModule? {
        guard d.isPackage else { return nil }
        return try findIfPresent(d.name + "." + name, line: line)
    }

    /// `name` read from module `d` (`from d import name`, or `d.name` when
    /// `asAttribute`): what `d` binds it to, or its submodule of that name.
    /// A package not read so far stays so when it is only on the way to the
    /// submodule: when its own source does not bind the name.
    func resolveMember(_ d: LoadedModule, _ name: String, line: Int, asAttribute: Bool = false) throws -> Binding {
        if !d.isRead, let sub = try submodule(d, name, line: line) {
            // `import a.b` makes `b` an attribute of `a`, over what a `*` in `a` brings in.
            var seen: Swift.Set<String> = []
            if !binds(d, name, throughStars: !asAttribute, &seen) { return .module(sub) }
        }
        if let b = try resolve(name, in: d, line: line) { return b }
        if let sub = try submodule(d, name, line: line) {
            return .module(sub)
        }
        throw PySpirvError("module `\(d.name)` has no `\(name)`", line: line)
    }

    /// Whether the text of `m` has something at its top level that binds
    /// `name`, told without reading it as a PySpirv module, which it may not be.
    private func binds(_ m: LoadedModule, _ name: String, throughStars: Bool, _ seen: inout Swift.Set<String>) -> Bool {
        guard seen.insert(m.name).inserted, case .success(let body) = m.body else { return false }
        func isName(_ e: Expression) -> Bool {
            if case .name(let n) = e { return n.id == name }
            return false
        }
        for stmt in body {
            switch stmt {
            case .functionDef(let d) where d.name == name: return true
            case .classDef(let c) where c.name == name: return true
            case .assign(let a) where a.targets.contains(where: isName): return true
            case .annAssign(let a) where isName(a.target): return true
            case .importStmt(let i):
                if i.names.contains(where: { ($0.asName ?? String($0.name.prefix { $0 != "." })) == name }) { return true }
            case .importFrom(let i):
                guard let source = try? absoluteModule(i, in: m) else { continue }
                for alias in i.names {
                    if alias.name == "*" {
                        if throughStars, let from = try? findIfPresent(source, line: i.lineno),
                           binds(from, name, throughStars: true, &seen) { return true }
                    } else if (alias.asName ?? alias.name) == name, !(source == m.name && alias.name == name) {
                        // (`from . import name` is the submodule itself.)
                        return true
                    }
                }
            default: continue
            }
        }
        return false
    }

    private static func same(_ a: Binding, _ b: Binding) -> Bool {
        switch (a, b) {
        case (.symbol(let m, let x), .symbol(let n, let y)): return m === n && x == y
        case (.module(let m), .module(let n)): return m === n
        default: return false
        }
    }

    // MARK: - Inclusion

    /// The name a definition goes by in the shader: as it is for the shader's
    /// own, `module.name` for another module's — which is pulled in, after
    /// everything it uses, the first time it is asked for.
    func include(_ m: LoadedModule, _ name: String) throws -> String {
        if m.isMain { return name }
        let qualified = m.name + "." + name
        if included.contains(qualified) { return qualified }
        included.insert(qualified)
        origins[qualified] = m.file
        let stmt = m.definitions[name]!
        let rewritten = try PySpirvError.attributing(to: m.file) {
            try ModuleRewriter(linker: self, module: m).topLevel(stmt, renamedTo: qualified)
        }
        output.append(rewritten)
        return qualified
    }
}

//
//  ShaderProgram.swift
//  PySpirv
//
//  First pass over the parsed module: validates the global scope and
//  collects function signatures, module constants and lambda templates so
//  code generation can resolve forward references.
//

import SpirvCore
import PySwiftAST

struct ShaderFunctionSignature {
    let name: String
    let params: [(name: String, type: ShaderType)]
    /// Each parameter's default value, nil for one a call must give.
    let defaults: [Expression?]
    let returnType: ShaderType
    let def: FunctionDef
    /// `@inline` / `@noinline`.
    let control: SpirvFunctionControl
    var id: SpirvId = 0

    /// Takes a list of any length (`list[float2]`), an array argument
    /// (`Float2Array`), a texture or a function: compiled once per argument
    /// types it is called with, as those come from the call, not from the `def`.
    var isGeneric: Bool { params.contains { ShaderProgram.isOpen($0.type) } }
}

struct LambdaTemplate {
    let name: String
    let lambda: Lambda
    let line: Int
}

final class ShaderProgram {
    let target: ShaderTarget
    /// The entry points the target compiles, by Python name — one for a
    /// single-stage target, `vertex` and `fragment` for `.graphics`.
    private(set) var entries: [String: EntrySignature]
    private(set) var functions: [String: ShaderFunctionSignature] = [:]
    private(set) var functionOrder: [String] = []
    /// Module-level constant expressions, inlined at each use site.
    private(set) var globals: [String: (expr: Expression, line: Int)] = [:]
    /// Module-level variables: globals some function declares `global` and
    /// assigns. Each is a `Private` variable, set from its initializer before
    /// the entry point runs. In declaration order, as they are initialized.
    private(set) var variables: [String: (expr: Expression, annotation: Expression?, line: Int)] = [:]
    private(set) var variableOrder: [String] = []
    private var annotations: [String: Expression] = [:]
    private(set) var lambdas: [String: LambdaTemplate] = [:]
    /// `class` declarations: plain structs of annotated fields.
    private(set) var structs: [String: ShaderType] = [:]
    /// What the entry points read from the host's buffers: a class, read
    /// whole, or a list of one (`.inputList`), read an element at a time.
    /// One per type, in the order they are declared, the vertex stage's first.
    private(set) var classInputs: [ShaderClassInput] = []
    /// The class the vertex stage returns, which the fragment stage may take
    /// whole instead of field by field.
    private(set) var varyingsStruct: ShaderType?
    /// The depth the graphics target's fragment stage writes, if it returns one.
    private(set) var fragmentDepth: FragmentDepth?
    /// Module-level names in the order they are declared, which is the order
    /// module variables are initialized in.
    private var declarationOrder: [String] = []
    /// The imported module each definition pulled in from one came from, by
    /// its qualified name (`noise.fbm`); the shader's own are absent.
    private let origins: [String: String]

    init(module: Module, target: ShaderTarget, origins: [String: String] = [:]) throws {
        self.target = target
        self.origins = origins
        self.entries = try EntrySignature.all(for: target)
        // Classes first, so a function may return one declared below it;
        // then the vertex stage, whose varyings become the fragment stage's
        // parameters, before any other function.
        var defs: [FunctionDef] = []
        for stmt in module.body {
            if case .functionDef(let def) = stmt {
                defs.append(def)
            } else {
                try PySpirvError.attributing(to: origin(of: stmt)) { try collect(stmt) }
            }
        }
        if case .graphics(let i) = target, let vertex = defs.first(where: { $0.name == i.vertexEntryPoint }) {
            try PySpirvError.attributing(to: origin(of: vertex.name)) {
                try declare(vertex)
                try addVaryings(from: vertex, to: i.fragmentEntryPoint, arguments: i.arguments.map(\.name))
            }
        }
        var seen: [String: Int] = [:]
        for def in defs {
            if let first = seen.updateValue(def.lineno, forKey: def.name) {
                throw PySpirvError("`\(def.name)` is already defined on line \(first): a name is one function, which can leave arguments out with default values", line: def.lineno)
            }
            // The vertex stage is already declared, above.
            if functions[def.name] != nil { continue }
            try PySpirvError.attributing(to: origin(of: def.name)) { try declare(def) }
        }
        try promoteVariables(defs)
        for entry in entries.values.sorted(by: { $0.entryPoint < $1.entryPoint }) where functions[entry.entryPoint] == nil {
            let name = entry.entryPoint
            if let line = globals[name]?.line ?? lambdas[name]?.lambda.lineno {
                // `vertex = lib.vertex` names a value, not a function.
                throw PySpirvError("`\(name)` is an entry point, which an assignment does not make: write a `def \(name)`, or import one by that name, `from lib import \(name)`", line: line)
            }
            let returns = entry.outputType.map { "\($0)" } ?? "Varyings"
            throw PySpirvError("shader needs a global `def \(entry.entryPoint)(...) -> \(returns):` entry point")
        }
    }

    /// The file an imported definition came from; nil for the shader's own.
    func origin(of name: String) -> String? { origins[name] }

    private func origin(of stmt: Statement) -> String? {
        switch stmt {
        case .classDef(let c): return origin(of: c.name)
        case .assign(let a):
            if a.targets.count == 1, case .name(let n) = a.targets[0] { return origin(of: n.id) }
        case .annAssign(let a):
            if case .name(let n) = a.target { return origin(of: n.id) }
        default: break
        }
        return nil
    }

    /// The single-stage entry point; the fragment one for `.graphics`.
    var entryPoint: String { target.entryPoint }

    func entry(named name: String) -> EntrySignature? { entries[name] }
    func isEntry(_ name: String) -> Bool { entries[name] != nil }

    /// Every member of the vertex stage's returned struct after the first
    /// (the position) is interpolated into the fragment stage, where it is
    /// taken by name like any other input. A varying may shadow a built-in
    /// input — `uv` is the natural name for a quad's own coordinate, and the
    /// screen's is still `frag_coord / resolution` — but not an argument,
    /// which is one value in both stages.
    private func addVaryings(from vertex: FunctionDef, to fragmentName: String, arguments: [String]) throws {
        let signature = functions[vertex.name]!
        guard case .structure(_, let members) = signature.returnType, let first = members.first else {
            throw PySpirvError("`\(vertex.name)` must return a class whose first field is the `float4` position", line: vertex.lineno)
        }
        guard first.1 == .float(4) else {
            throw PySpirvError("the first field of `\(vertex.name)`'s return class is the position and must be a `float4`, not `\(first.1)`", line: vertex.lineno)
        }
        varyingsStruct = signature.returnType
        guard var fragment = entries[fragmentName] else { return }
        for (name, type) in members.dropFirst() {
            if arguments.contains(name) {
                throw PySpirvError("varying `\(name)` clashes with the shader argument of the same name", line: vertex.lineno)
            }
            guard type.isScalar || type.isVector else {
                throw PySpirvError("varying `\(name)` must be a scalar or vector, not `\(type)`", line: vertex.lineno)
            }
            if name == Self.pointSizeField, type != .float {
                throw PySpirvError("`\(name)` is the size of the point the vertex draws, in pixels, and must be a `float`, not `\(type)`", line: vertex.lineno)
            }
            fragment.parameterTypes[name] = type
            fragment.parameterNames.removeAll { $0 == name }
            fragment.parameterNames.insert(name, at: 0)
        }
        entries[fragmentName] = fragment
    }

    private func collect(_ stmt: Statement) throws {
        switch stmt {
        case .functionDef(let def):
            try declare(def)
        case .assign(let a):
            guard a.targets.count == 1, case .name(let target) = a.targets[0] else {
                throw PySpirvError("module-level assignment must be `NAME = <constant expression>`", line: a.lineno)
            }
            try bindGlobal(name: target.id, value: a.value, line: a.lineno)
        case .annAssign(let a):
            guard case .name(let target) = a.target else {
                throw PySpirvError("module-level assignment must be `NAME = <constant expression>`", line: a.lineno)
            }
            guard let value = a.value else {
                throw PySpirvError("module-level declaration `\(target.id)` needs a value", line: a.lineno)
            }
            try bindGlobal(name: target.id, value: value, line: a.lineno)
            annotations[target.id] = a.annotation
        case .pass, .blank:
            break
        case .expr(let e):
            // Docstrings and bare constants are harmless.
            if case .constant = e.value { return }
            throw PySpirvError("module-level expressions are not allowed", line: e.lineno)
        case .importStmt(let imp):
            for alias in imp.names where !Self.isShaderModule(alias.name) {
                throw PySpirvError("cannot import `\(alias.name)`: shader code has no access to Python modules", line: imp.lineno)
            }
        case .importFrom(let imp):
            let module = imp.module ?? ""
            guard Self.isShaderModule(module) else {
                throw PySpirvError("cannot import from `\(module)`: shader code has no access to Python modules", line: imp.lineno)
            }
        case .classDef(let c):
            try declareStruct(c)
        case .asyncFunctionDef(let f):
            throw PySpirvError("async functions are not supported in shader code", line: f.lineno)
        default:
            throw PySpirvError("only functions and constants are allowed at module level", line: stmt.lineno)
        }
    }

    /// The builtin module. What is installed under it (`pyspirv.stdlib`) is
    /// PySpirv modules, imported like any other.
    static func isShaderModule(_ name: String) -> Bool {
        name == "pyspirv"
    }

    private func bindGlobal(name: String, value: Expression, line: Int) throws {
        if functions[name] != nil || globals[name] != nil || lambdas[name] != nil {
            throw PySpirvError("`\(name)` is already defined at module level", line: line)
        }
        if case .lambda(let l) = value {
            try Self.validateArguments(l.args, owner: "lambda `\(name)`", line: line)
            lambdas[name] = LambdaTemplate(name: name, lambda: l, line: line)
        } else {
            globals[name] = (value, line)
        }
        declarationOrder.append(name)
    }

    /// A global a function declares `global` is assigned somewhere, so it is a
    /// variable rather than an inlined constant. Python's rule: without the
    /// declaration an assignment makes a local.
    private func promoteVariables(_ defs: [FunctionDef]) throws {
        func walk(_ statements: [Statement]) throws {
            for stmt in statements {
                switch stmt {
                case .global(let g):
                    for name in g.names {
                        if variables[name] != nil { continue }
                        guard let (expr, line) = globals[name] else {
                            if functions[name] != nil || lambdas[name] != nil {
                                throw PySpirvError("`\(name)` is a function, not a variable", line: g.lineno)
                            }
                            throw PySpirvError("`\(name)` is not assigned at module level", line: g.lineno)
                        }
                        globals[name] = nil
                        variables[name] = (expr, annotations[name], line)
                    }
                case .ifStmt(let i): try walk(i.body); try walk(i.orElse)
                case .whileStmt(let w): try walk(w.body); try walk(w.orElse)
                case .forStmt(let f): try walk(f.body); try walk(f.orElse)
                default: break
                }
            }
        }
        for def in defs {
            try PySpirvError.attributing(to: origin(of: def.name)) { try walk(def.body) }
        }
        variableOrder = declarationOrder.filter { variables[$0] != nil }
    }

    /// `class Name:` with one annotated field per line — a struct. No
    /// methods, bases, defaults or decorators: it is a shape, not behaviour.
    private func declareStruct(_ c: ClassDef) throws {
        if functions[c.name] != nil || globals[c.name] != nil || lambdas[c.name] != nil || structs[c.name] != nil {
            throw PySpirvError("`\(c.name)` is already defined at module level", line: c.lineno)
        }
        if ShaderType.named(c.name) != nil || ShaderType.argumentArray(named: c.name) != nil {
            throw PySpirvError("`\(c.name)` is a built-in type name", line: c.lineno)
        }
        if !c.bases.isEmpty || !c.keywords.isEmpty {
            throw PySpirvError("class `\(c.name)` cannot have base classes", line: c.lineno)
        }
        if !c.decoratorList.isEmpty {
            throw PySpirvError("decorators are not supported", line: c.lineno)
        }
        var members: [(String, ShaderType)] = []
        for stmt in c.body {
            switch stmt {
            case .annAssign(let a):
                guard case .name(let field) = a.target else {
                    throw PySpirvError("class `\(c.name)`: a field is `name: type`", line: a.lineno)
                }
                guard a.value == nil else {
                    throw PySpirvError("class `\(c.name)`: field `\(field.id)` cannot have a default value", line: a.lineno)
                }
                guard !members.contains(where: { $0.0 == field.id }) else {
                    throw PySpirvError("class `\(c.name)`: field `\(field.id)` is declared twice", line: a.lineno)
                }
                let type = try resolveType(a.annotation, line: a.lineno)
                guard type.isStorable else {
                    throw PySpirvError("class `\(c.name)`: field `\(field.id)` cannot be a `\(type)`", line: a.lineno)
                }
                members.append((field.id, type))
            case .pass, .blank:
                break
            case .expr(let e):
                if case .constant = e.value { continue }
                throw PySpirvError("class `\(c.name)` may only declare fields (`name: type`)", line: e.lineno)
            case .functionDef(let f):
                throw PySpirvError("class `\(c.name)`: methods are not supported; write `\(f.name)` as a module-level function", line: f.lineno)
            default:
                throw PySpirvError("class `\(c.name)` may only declare fields (`name: type`)", line: stmt.lineno)
            }
        }
        guard !members.isEmpty else {
            throw PySpirvError("class `\(c.name)` needs at least one field", line: c.lineno)
        }
        structs[c.name] = .structure(name: c.name, members: members)
    }

    /// `@inline` / `@noinline` on a function: hints to the driver, `OpFunction`'s control.
    private static func functionControl(_ def: FunctionDef) throws -> SpirvFunctionControl {
        var control: SpirvFunctionControl = []
        for decorator in def.decoratorList {
            switch decorator {
            case .name(let n) where n.id == "inline": control.insert(.inline)
            case .name(let n) where n.id == "noinline": control.insert(.dontInline)
            default:
                throw PySpirvError("`\(def.name)`: the only decorators are `@inline` and `@noinline`", line: def.lineno)
            }
        }
        if control.contains(.inline), control.contains(.dontInline) {
            throw PySpirvError("`\(def.name)` cannot be both `@inline` and `@noinline`", line: def.lineno)
        }
        return control
    }

    private func declare(_ def: FunctionDef) throws {
        if functions[def.name] != nil || globals[def.name] != nil || lambdas[def.name] != nil || structs[def.name] != nil {
            throw PySpirvError("`\(def.name)` is already defined at module level", line: def.lineno)
        }
        let control = try Self.functionControl(def)
        try Self.validateArguments(def.args, owner: "`\(def.name)`", line: def.lineno, allowingDefaults: true)

        let entry = entries[def.name]
        if entry != nil, !def.args.defaults.isEmpty {
            throw PySpirvError("`\(def.name)` is an entry point: the host gives its parameters, which have no default values", line: def.lineno)
        }
        var params: [(String, ShaderType)] = []
        for arg in def.args.posonlyArgs + def.args.args {
            if let entry {
                // A texture is asked for by its annotation, so it may share its
                // name with the vertex stage's attribute or varying.
                guard let type = try textureParameter(arg, of: entry, line: def.lineno) ?? entry.parameterTypes[arg.arg]
                        ?? classParameter(arg.arg, annotation: arg.annotation, of: def) else {
                    let names = entry.parameterNames.joined(separator: ", ")
                    throw PySpirvError("`\(def.name)` parameter `\(arg.arg)` is not a shader input; available: \(names)" + attributeHint(arg.annotation, of: def), line: def.lineno)
                }
                if let ann = arg.annotation {
                    let declared = try resolveType(ann, line: def.lineno)
                    guard declared == type || Self.sameArgumentArray(declared, type) || Self.isInputList(declared, type)
                            || Self.isTexture(declared, type) else {
                        throw PySpirvError("`\(arg.arg)` is a `\(type)` input, not `\(declared)`", line: def.lineno)
                    }
                }
                params.append((arg.arg, type))
            } else {
                guard let ann = arg.annotation else {
                    throw PySpirvError("parameter `\(arg.arg)` of `\(def.name)` needs a type annotation", line: def.lineno)
                }
                params.append((arg.arg, try resolveType(ann, line: def.lineno)))
            }
        }

        let returnType: ShaderType
        if let r = def.returns {
            if case .constant(let c) = r, case .none = c.value {
                returnType = .void
            } else {
                returnType = try resolveType(r, line: def.lineno)
            }
        } else {
            returnType = entry?.outputType ?? .void
        }
        if Self.isOpen(returnType) {
            throw PySpirvError("`\(def.name)` cannot return a `\(returnType)`: a returned list needs a length the `def` itself fixes", line: def.lineno)
        }
        if let entry {
            if let expected = entry.outputType {
                if case .graphics = target {
                    if returnType != expected {
                        fragmentDepth = try Self.fragmentDepth(of: returnType, returnedBy: def.name, line: def.lineno)
                    }
                } else if returnType != expected {
                    throw PySpirvError("`\(def.name)` must return `\(expected)` (the pixel color)", line: def.lineno)
                }
            } else if case .structure = returnType {
                // A vertex stage: checked by `addVaryings`.
            } else {
                throw PySpirvError("`\(def.name)` must return a class whose first field is the `float4` position", line: def.lineno)
            }
        }

        // They belong to the last parameters. The parser takes one before a
        // parameter that has none, where Python has a syntax error: it then
        // stands before the annotation of the parameter it would go to.
        for (arg, value) in zip((def.args.posonlyArgs + def.args.args).suffix(def.args.defaults.count), def.args.defaults) {
            if let annotation = arg.annotation.flatMap(Self.start), let start = Self.start(value), start < annotation {
                throw PySpirvError("`\(def.name)`: parameter `\(arg.arg)` has no default value and follows one that has", line: def.lineno)
            }
        }
        let defaults = Array(repeating: nil, count: params.count - def.args.defaults.count) + def.args.defaults.map(Optional.some)
        functions[def.name] = ShaderFunctionSignature(name: def.name, params: params, defaults: defaults, returnType: returnType, def: def, control: control)
        functionOrder.append(def.name)
    }

    /// Where an expression begins, line and column.
    private static func start(_ e: Expression) -> (Int, Int)? {
        switch e {
        case .name(let n): return (n.lineno, n.colOffset)
        case .constant(let c): return (c.lineno, c.colOffset)
        case .unaryOp(let u): return (u.lineno, u.colOffset)
        case .lambda(let l): return (l.lineno, l.colOffset)
        case .binOp(let b): return start(b.left)
        case .call(let c): return start(c.fun)
        case .attribute(let a): return start(a.value)
        case .subscriptExpr(let s): return start(s.value)
        default: return nil
        }
    }

    /// The target's texture an entry point's parameter annotated `Texture` or
    /// `TextureCube` names.
    private func textureParameter(_ arg: Arg, of entry: EntrySignature, line: Int) throws -> ShaderType? {
        guard let annotation = arg.annotation, let index = target.textures.firstIndex(where: { $0.name == arg.arg }),
              try resolveType(annotation, line: line).isTexture else { return nil }
        return .texture(target.textures[index].kind, index: index)
    }

    /// Why a vertex stage's unknown parameter is no vertex attribute either:
    /// its annotation is missing, or not a type an attribute can have.
    private func attributeHint(_ annotation: Expression?, of def: FunctionDef) -> String {
        guard case .graphics(let i) = target, def.name == i.vertexEntryPoint else { return "" }
        if let annotation, let type = try? resolveType(annotation, line: def.lineno), ShaderVertexAttribute.canBe(type) { return "" }
        return "; any other parameter is a vertex attribute, annotated as a float, int or uint, or a vector of them"
    }

    /// An entry point's parameter typed as one of the module's classes, or as
    /// a list of one, by any name: in the fragment stage, the class the vertex
    /// stage returns — its varyings, whole, with the fragment's own position
    /// first — and otherwise the shader's input, read from the target's input
    /// buffer. nil for any other parameter, which is then not a shader input.
    private func classParameter(_ name: String, annotation: Expression?, of def: FunctionDef) throws -> ShaderType? {
        guard let annotation else { return nil }
        let className: String
        let type: ShaderType
        switch annotation {
        case .name(let n):
            guard let s = structs[n.id] else { return nil }
            if case .graphics(let i) = target, def.name == i.fragmentEntryPoint, s == varyingsStruct {
                return s
            }
            (className, type) = (n.id, s)
        case .subscriptExpr(let sub):
            // `list[Step]`: the buffer is the host's elements, one after another.
            guard case .name(let generic) = sub.value, generic.id == "list",
                  case .name(let n) = sub.slice, let s = structs[n.id] else { return nil }
            (className, type) = (n.id, .inputList(s))
        default:
            return nil
        }
        guard let binding = target.inputBinding else {
            throw PySpirvError("`\(name)`: a class input needs the compute or graphics target, which have a buffer to read it from", line: def.lineno)
        }
        if classInputs.contains(where: { $0.type == type }) { return type }
        if !target.arguments.isEmpty, target.argumentsBinding?.binding == binding.binding {
            throw PySpirvError("`\(name)`: the class input and the shader arguments are both at binding \(binding.binding)", line: def.lineno)
        }
        guard structs[className]!.std430 != nil else {
            throw PySpirvError("`\(name)`: class `\(className)` cannot be read from a buffer — its fields must be 32-bit numbers, vectors, matrices, fixed-size lists or classes of them (no `bool`)", line: def.lineno)
        }
        var isList = false
        if case .inputList = type { isList = true }
        classInputs.append(ShaderClassInput(
            className: className, isList: isList,
            binding: classInputs.isEmpty ? binding.binding : target.highestBinding + classInputs.count, type: type
        ))
        return type
    }

    func assignFunctionId(_ name: String, _ id: SpirvId) {
        functions[name]?.id = id
    }

    static func validateArguments(_ args: Arguments, owner: String, line: Int, allowingDefaults: Bool = false) throws {
        if args.vararg != nil || args.kwarg != nil {
            throw PySpirvError("\(owner): *args / **kwargs are not supported", line: line)
        }
        if !args.kwonlyArgs.isEmpty {
            throw PySpirvError("\(owner): keyword-only parameters are not supported", line: line)
        }
        if !args.defaults.isEmpty, !allowingDefaults {
            throw PySpirvError("\(owner): default parameter values are not supported", line: line)
        }
    }

    /// Resolves a type annotation expression (`float3`, `pyspirv.float3`, a
    /// `class` declared in the module, a list of one) to a shader type.
    func resolveType(_ expr: Expression, line: Int) throws -> ShaderType {
        try Self.resolveType(expr, line: line, classes: structs)
    }

    /// A parameter type whose length (or array, or texture) comes from the
    /// argument: `list[T]`, at any depth, the array argument types
    /// (`Float2Array`), `Texture`, `TextureCube` and `Callable`.
    static func isOpen(_ type: ShaderType) -> Bool {
        switch type {
        case .array(let e, let n): return n < 0 || isOpen(e)
        case .floatArray(let argument, _): return argument < 0
        case .texture(_, let index): return index < 0
        case .callable(let to, _, _): return to == nil
        case .tuple(let members): return members.contains(where: isOpen)
        default: return false
        }
    }

    /// The type a parameter declared `declared` takes for an argument of type
    /// `actual`; nil when the argument does not fit. A `list[T]` takes the
    /// length of the list handed to it, or is that array argument when handed
    /// one of `T`s, or the list input when handed that; an array argument type
    /// is the argument handed to it, or takes a list of its elements; a
    /// `Texture` is the texture handed to it. A closed type stays as declared;
    /// the argument is converted to it at the call.
    static func bind(_ declared: ShaderType, to actual: ShaderType) -> ShaderType? {
        guard isOpen(declared) else { return declared }
        switch (declared, actual) {
        case (.array(let e, let n), .array(let a, let m)) where n < 0 || n == m:
            return bind(e, to: a).map { .array($0, m) }
        case (.array(let e, let n), .floatArray(let argument, let a)) where n < 0 && e == a && argument >= 0:
            return actual
        case (.array(let e, let n), .inputList(let a)) where n < 0 && e == a:
            return actual
        case (.floatArray(_, let e), .floatArray(let argument, let a)) where e == a && argument >= 0:
            return actual
        case (.floatArray(_, let e), .array(let a, let m)) where bind(e, to: a) != nil:
            return .array(e, m)
        case (.texture(let d, _), .texture(let a, let index)) where d == a && index >= 0:
            return actual
        case (.tuple(let ds), .tuple(let as_)) where ds.count == as_.count:
            var bound: [ShaderType] = []
            for (d, a) in zip(ds, as_) {
                guard let b = bind(d, to: a) else { return nil }
                bound.append(b)
            }
            return .tuple(bound)
        default:
            return nil
        }
    }

    /// An annotation's array type (bound to no argument) against the input's
    /// (bound to one): the same when their elements match.
    private static func sameArgumentArray(_ declared: ShaderType, _ input: ShaderType) -> Bool {
        if case .floatArray(_, let a) = declared, case .floatArray(_, let b) = input { return a == b }
        return false
    }

    /// An annotation's `Texture` (bound to none) against the input's (bound to one).
    private static func isTexture(_ declared: ShaderType, _ input: ShaderType) -> Bool {
        if case .texture(let a, _) = declared, case .texture(let b, _) = input { return a == b }
        return false
    }

    /// An annotation's `list[T]` against the list input of `T`s it names.
    private static func isInputList(_ declared: ShaderType, _ input: ShaderType) -> Bool {
        if case .array(let a, let n) = declared, n < 0, case .inputList(let b) = input { return a == b }
        return false
    }

    /// Resolves a built-in type annotation (`float3`, `pyspirv.float3`,
    /// `tuple[...]`), or one of `classes` by name, at any depth (`list[Step]`).
    static func resolveType(_ expr: Expression, line: Int, classes: [String: ShaderType] = [:]) throws -> ShaderType {
        switch expr {
        case .name(let n):
            if let t = classes[n.id] { return t }
            if let t = ShaderType.named(n.id) { return t }
            if let t = ShaderType.argumentArray(named: n.id) { return t }
            if let t = ShaderType.texture(named: n.id) { return t }
            if n.id == "Callable" {
                throw PySpirvError("`Callable` says what the function takes and returns: `Callable[[float2], float]`", line: line)
            }
            throw PySpirvError("unknown type `\(n.id)`", line: line)
        case .attribute(let a):
            if let t = ShaderType.named(a.attr) { return t }
            if let t = ShaderType.argumentArray(named: a.attr) { return t }
            if let t = ShaderType.texture(named: a.attr) { return t }
            throw PySpirvError("unknown type `\(a.attr)`", line: line)
        case .constant(let c):
            if case .string(let s) = c.value, let t = ShaderType.named(s) { return t }
            throw PySpirvError("unsupported type annotation", line: line)
        case .subscriptExpr(let sub):
            // tuple[float, float3] / list[float4] / Callable[[float2], float]
            let generic: String
            switch sub.value {
            case .name(let n): generic = n.id
            case .attribute(let a) where a.attr == "Callable": generic = a.attr
            default: throw PySpirvError("unsupported type annotation", line: line)
            }
            switch generic {
            case "tuple":
                let elements: [Expression]
                if case .tuple(let t) = sub.slice { elements = t.elts } else { elements = [sub.slice] }
                return .tuple(try elements.map { try resolveType($0, line: line, classes: classes) })
            case "list":
                // The length comes from the value; -1 marks "any length" until then.
                return .array(try resolveType(sub.slice, line: line, classes: classes), -1)
            case "Callable":
                guard case .tuple(let t) = sub.slice, t.elts.count == 2, case .list(let parameters) = t.elts[0] else {
                    throw PySpirvError("`Callable` says what the function takes and returns: `Callable[[float2], float]`", line: line)
                }
                var returns = ShaderType.void
                if case .constant(let c) = t.elts[1], case .none = c.value {} else {
                    returns = try resolveType(t.elts[1], line: line, classes: classes)
                }
                return .callable(to: nil, parameters: try parameters.elts.map { try resolveType($0, line: line, classes: classes) }, returns: returns)
            default:
                throw PySpirvError("unknown generic type `\(generic)`; use tuple[...], list[...] or Callable[[...], ...]", line: line)
            }
        default:
            throw PySpirvError("unsupported type annotation", line: line)
        }
    }
}

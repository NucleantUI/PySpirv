//
//  CallArguments.swift
//  PySpirv
//
//  What a call hands a function of the module: its positional and keyword
//  arguments, the default values of the parameters left out, and functions
//  handed on to be called there (`Callable[[float2], float]`).
//
//      def walked(height: Callable[[float2], float], uv: float2, steps: int = 16) -> float2: ...
//
//      walked(dents, uv)                                   # a function of the module
//      walked(lambda p: heights(p).x, uv, steps=32)        # or a lambda, written there
//
//  SPIR-V has no function values, so a function taking one is compiled once
//  per function it is handed, as one taking a texture is per texture.
//

import PySwiftAST

extension FunctionEmitter {
    /// `fn`'s parameters filled from a call, in their order.
    func arguments(for fn: ShaderFunctionSignature, _ c: Call) throws -> [Value] {
        let params = fn.params
        let required = fn.defaults.filter { $0 == nil }.count
        guard c.args.count <= params.count, !c.keywords.isEmpty || c.args.count >= required else {
            let takes = required == params.count ? "\(params.count)" : "\(required) to \(params.count)"
            throw PySpirvError("`\(fn.name)` takes \(takes) argument(s), got \(c.args.count)", line: c.lineno)
        }
        var values: [Value?] = Array(repeating: nil, count: params.count)
        for (i, arg) in c.args.enumerated() {
            values[i] = try emitArgument(arg, for: params[i].type)
        }
        for keyword in c.keywords {
            guard let name = keyword.arg, let i = params.firstIndex(where: { $0.name == name }) else {
                throw PySpirvError("`\(fn.name)` has no parameter `\(keyword.arg ?? "**")`", line: c.lineno)
            }
            guard values[i] == nil else {
                throw PySpirvError("`\(fn.name)`: parameter `\(name)` given twice", line: c.lineno)
            }
            values[i] = try emitArgument(keyword.value, for: params[i].type)
        }
        return try params.indices.map { i in
            if let value = values[i] { return value }
            guard let expression = fn.defaults[i] else {
                throw PySpirvError("`\(fn.name)`: missing argument `\(params[i].name)`", line: c.lineno)
            }
            return try defaultValue(expression, of: params[i], in: fn)
        }
    }

    /// A default value, worked out where the `def` stands: it reads the
    /// module's names, not the caller's. Python does so once, when the module
    /// is loaded; on constants the result is the same.
    private func defaultValue(_ expression: Expression, of param: (name: String, type: ShaderType), in fn: ShaderFunctionSignature) throws -> Value {
        try PySpirvError.attributing(to: program.origin(of: fn.name)) {
            try inModuleScope {
                if case .name(let n) = expression, program.variables[n.id] != nil {
                    throw PySpirvError("`\(fn.name)`: the default value of `\(param.name)` must be a constant, and `\(n.id)` is a variable", line: fn.def.lineno)
                }
                let value = try emitArgument(expression, for: param.type)
                return param.type.isHandle || ShaderProgram.isOpen(param.type) ? value : try coerce(value, to: param.type, line: fn.def.lineno)
            }
        }
    }

    /// An argument for a parameter of type `parameter` (nil: a lambda's, which
    /// has none): any value, or what only a parameter can hold — a texture by
    /// name, and, where one is asked for, a function. The callee is compiled
    /// for that texture or function; nothing is passed.
    func emitArgument(_ e: Expression, for parameter: ShaderType? = nil) throws -> Value {
        if case .name(let n) = e, lookupLocal(n.id) == nil {
            switch lookupHandle(n.id) {
            case let texture? where texture.isTexture: return Value(id: 0, type: texture)
            case let function? where function.isCallable: return Value(id: 0, type: function)
            default: break
            }
        }
        switch parameter {
        case .callable?, nil:
            if let function = functionNamed(by: e, orLambda: parameter != nil) { return Value(id: 0, type: function) }
        default: break
        }
        return try emitExpression(e)
    }

    /// The function `e` names, or the lambda it is; nil for anything else.
    private func functionNamed(by e: Expression, orLambda: Bool) -> ShaderType? {
        switch e {
        case .name(let n) where lookupLocal(n.id) == nil && lookupHandle(n.id) == nil:
            guard program.functions[n.id] != nil || program.lambdas[n.id] != nil else { return nil }
            return .callable(to: n.id, parameters: [], returns: .void)
        case .lambda(let l) where orLambda:
            return .callable(to: compiler.register(l, writtenIn: self), parameters: [], returns: .void)
        default:
            return nil
        }
    }

    /// The type parameter `param` of `fn` has in the instance compiled for
    /// `arg`: the texture, list length or function it is handed.
    func bind(_ param: (name: String, type: ShaderType), of fn: ShaderFunctionSignature, to arg: Value, line: Int) throws -> ShaderType {
        if case .callable(_, let parameters, let returns) = param.type, case .callable(let name?, _, _) = arg.type {
            try checkCallable(name, takes: parameters, returns: returns, for: "`\(fn.name)` parameter `\(param.name)`", line: line)
            return .callable(to: name, parameters: parameters, returns: returns)
        }
        guard let bound = ShaderProgram.bind(param.type, to: arg.type) else {
            throw PySpirvError("`\(fn.name)` parameter `\(param.name)` takes a `\(param.type)`, got `\(arg.type)`", line: line)
        }
        return bound
    }

    /// A function handed over must take and return exactly what the parameter
    /// says, apart from parameters of its own it has defaults for. A lambda
    /// declares no types: it is compiled for the parameter's, and its result
    /// is converted.
    private func checkCallable(_ name: String, takes parameters: [ShaderType], returns: ShaderType, for parameter: String, line: Int) throws {
        let expected = ShaderType.callable(to: nil, parameters: parameters, returns: returns)
        if let fn = program.functions[name] {
            guard !program.isEntry(name) else {
                throw PySpirvError("`\(name)` is the entry point and cannot be called", line: line)
            }
            let own = fn.params.map(\.type)
            guard fn.returnType == returns, own.count >= parameters.count, Array(own.prefix(parameters.count)) == parameters,
                  fn.defaults.dropFirst(parameters.count).allSatisfy({ $0 != nil }) else {
                throw PySpirvError("\(parameter) takes a `\(expected)`, and `\(name)` is a `\(ShaderType.callable(to: nil, parameters: own, returns: fn.returnType))`", line: line)
            }
        } else if let lambda = compiler.lambda(named: name) {
            let count = lambda.lambda.args.posonlyArgs.count + lambda.lambda.args.args.count
            guard count == parameters.count else {
                throw PySpirvError("\(parameter) takes a `\(expected)`, and the lambda has \(count) parameter(s)", line: line)
            }
        }
    }

    /// `height(at)` for a parameter `height` holding the function `name`.
    func callCallable(_ parameter: String, holding name: String, takes parameters: [ShaderType], returns: ShaderType, _ c: Call) throws -> Value {
        guard c.keywords.isEmpty else {
            throw PySpirvError("`\(parameter)` is a function handed over, whose parameters have no names here; pass its arguments by position", line: c.lineno)
        }
        // A lambda's own parameter says nothing of what it holds: the function itself does.
        let declared = returns != .void || !parameters.isEmpty
        if declared, c.args.count != parameters.count {
            throw PySpirvError("`\(parameter)` takes \(parameters.count) argument(s), got \(c.args.count)", line: c.lineno)
        }
        if let fn = program.functions[name] {
            return try callUser(fn, try arguments(for: fn, c), line: c.lineno)
        }
        let lambda = compiler.lambda(named: name)!
        var args = try c.args.enumerated().map { try emitArgument($1, for: declared ? parameters[$0] : nil) }
        if declared {
            args = try zip(args, parameters).map { arg, type in
                type.isHandle || ShaderProgram.isOpen(type) ? arg : try coerce(arg, to: type, line: c.lineno)
            }
        }
        let result = try compiler.callLambda(lambda, args: args, from: self, line: c.lineno)
        guard declared, result.type != returns else { return result }
        guard returns != .void else { return result }
        return try PySpirvError.attributing(to: program.origin(of: name)) { try coerce(result, to: returns, line: lambda.line) }
    }
}

//
//  ShaderCompiler+GLES2.swift
//  PySpirv
//
//  The entry points of a module compiled for OpenGL ES 2. The functions are
//  the same SPIR-V as for Vulkan; only the wrappers that call the Python
//  entry points differ, taking OpenGL ES 2's interface: attributes and
//  varyings under the names `GLES2Options` gives, the inputs and arguments
//  as plain uniforms of their own names (OpenGL SPIR-V's UniformConstant
//  values), gl_FragCoord lower-left as GL has it, and the color written to
//  the one fragment output, gl_FragColor. Spirv2GLSL writes the result as
//  GLSL ES 1.00.
//
//      fragment target   a fragment stage: uv and color the varyings the
//                        generated vertex stage passes on, the push
//                        constants uniforms
//      compute target    one fragment per pixel of the quad drawn: uv the
//                        varying, frag_coord uv * resolution, pixel from it
//      graphics target   both stages: the vertex stage's attributes, its
//                        position through the matrices to gl_Position, the
//                        other fields `v_<field>` varyings
//
//  An attribute, a uniform and a sampler are the app's names and are kept. A
//  varying is the shader's own, and gets a number (`v_color_2`) when the
//  program has one of the app's names already.
//
//  A list input is a storage buffer, which OpenGL ES 2 lacks. What a vertex
//  stage reads of one for the instance it draws, `rects[instance_index]`, is
//  what vertex attributes hold there: `main` builds that element from an
//  attribute for each field of the class, named as the field, and hands it
//  to `py_vertex` in the list's place. The app gives every vertex of an
//  instance the same values, or one set an instance where it can.
//

import SpirvCore

extension ShaderCompiler {
    func emitGLES2EntryPoints(_ options: GLES2Options) throws {
        switch program.target {
        case .fragment(let interface): try emitGLES2Fragment(interface, options)
        case .computeImage(let interface): try emitGLES2Compute(interface, options)
        case .graphics(let interface): try emitGLES2Graphics(interface, options)
        }
    }

    // MARK: List inputs

    /// Whether `function` is the vertex stage of an OpenGL ES 2 module that
    /// takes a list input: it is handed the instance's element of each, and
    /// no instance index.
    func glFeedsInstances(_ function: String) -> Bool {
        guard gles2 != nil, case .graphics(let i) = program.target, function == i.vertexEntryPoint else { return false }
        return program.functions[function]!.params.contains { $0.type.isInputList }
    }

    /// Whether the parameter `name` is the target's instance index.
    func glIsInstanceIndex(_ name: String) -> Bool {
        guard case .graphics(let i) = program.target, case .instanceIndex? = i.inputs[name] else { return false }
        return true
    }

    /// Any other read of a list input than the instance's element in the
    /// vertex stage. `list` is its name where it is read, when it has one.
    func glListInputError(_ list: String?, of element: ShaderType, line: Int) -> PySpirvError {
        var stage = "the vertex stage", index = "instance_index", name = list
        if case .graphics(let i) = program.target {
            stage = "`\(i.vertexEntryPoint)`"
            index = i.inputs.first { if case .instanceIndex = $0.value { return true } else { return false } }?.key ?? index
            name = name ?? program.functions[i.vertexEntryPoint]?.params.first { $0.type == .inputList(element) }?.name
        }
        return PySpirvError("OpenGL ES 2 has no storage buffer to read a `list[\(element)]` from: only \(stage) reads one, and only as `\(name ?? "list")[\(index)]`, the element of the instance it draws, which is then a vertex attribute for each field", line: line)
    }

    // MARK: Interface variables

    /// The module variable `name` of `storage`, made once; one name is one
    /// variable. `key` is what it is known by when that is not its name: a
    /// fragment stage's varying, which the vertex stage names.
    private func glVariable(_ name: String, key: String? = nil, _ type: ShaderType, _ storage: SpirvStorageClass, line: Int,
                            decorate: (SpirvId) -> Void = { _ in }) throws -> SpirvId {
        if let known = glVariables[key ?? name] {
            guard known.type == type, known.storage == storage else {
                throw PySpirvError("`\(name)` is both \(Self.glKind(known.storage)) (`\(known.type)`) and \(Self.glKind(storage)) (`\(type)`): an OpenGL ES 2 program holds one of a name", line: line)
            }
            return known.id
        }
        let v = builder.globalVariable(type: type, storage: storage, name: name)
        decorate(v)
        glVariables[key ?? name] = (v, type, storage)
        return v
    }

    /// What a variable of the OpenGL ES 2 interface is, for a message. Under
    /// its own name an `Input` is the vertex stage's.
    private static func glKind(_ storage: SpirvStorageClass) -> String {
        switch storage {
        case .input: return "a vertex attribute"
        case .output: return "a varying"
        default: return "a uniform"
        }
    }

    private func glUniform(_ name: String, _ type: ShaderType, line: Int) throws -> SpirvId {
        try glVariable(name, type, .uniformConstant, line: line)
    }

    private func glInput(_ name: String, key: String? = nil, _ type: ShaderType, location: Int, line: Int) throws -> SpirvId {
        try glVariable(name, key: key, type, .input, line: line) { self.builder.decorate($0, .location, [UInt32(location)]) }
    }

    private func glOutput(_ name: String, _ type: ShaderType, location: Int, line: Int) throws -> SpirvId {
        try glVariable(name, type, .output, line: line) { self.builder.decorate($0, .location, [UInt32(location)]) }
    }

    private func glBuiltIn(_ b: SpirvBuiltIn, _ name: String, _ type: ShaderType, _ storage: SpirvStorageClass, line: Int) throws -> SpirvId {
        try glVariable(name, type, storage, line: line) { self.builder.decorate($0, .builtIn, [b.rawValue]) }
    }

    /// The entry point `main` of `model`, its body written by `body` after
    /// the line of the Python `def`, which errors about the interface name.
    private func glEntryPoint(_ model: SpirvExecutionModel, def line: Int, file: String?, _ body: (FunctionEmitter) throws -> Void) throws {
        let id = builder.allocate()
        builder.name(id, "main")
        let wrapper = FunctionEmitter(compiler: self, name: "main", returnType: .void)
        try wrapper.emitWrapper(id: id) { e in
            if let marker = self.builder.line(line, in: file) { e.emit(marker) }
            try body(e)
        }
        // SPIR-V 1.0 lists the Input and Output variables the entry point uses.
        let interface = glVariables.values.filter { $0.storage == .input || $0.storage == .output }.map(\.id)
        builder.addEntryPoint(model: model, function: id, name: "main", interface: interface)
        if model == .fragment { builder.addExecutionMode(function: id, mode: .originLowerLeft) }
    }

    // MARK: Fragment target

    private func emitGLES2Fragment(_ interface: FragmentInterface, _ options: GLES2Options) throws {
        let main = program.functions[interface.entryPoint]!
        let line = main.def.lineno
        let file = program.origin(of: interface.entryPoint)
        guard interface.output.type == .float(4) else {
            throw PySpirvError("OpenGL ES 2 writes a `float4` color (`gl_FragColor`), not a `\(interface.output.type)`", line: line)
        }
        let output = try glOutput("gl_FragColor", .float(4), location: 0, line: line)
        var loads: [(FunctionEmitter) throws -> Value] = []
        for param in main.params {
            if let input = interface.inputs.first(where: { $0.name == param.name }) {
                switch input.binding {
                case .builtIn(let b):
                    switch b.spirv {
                    case .fragCoord:
                        let v = try glBuiltIn(.fragCoord, "gl_FragCoord", .float(4), .input, line: line)
                        loads.append { e in
                            let c = e.load(v, type: .float(4))
                            return input.type == .float(2) ? e.swizzle(c, [0, 1]) : c
                        }
                    case .pointCoord:
                        let v = try glBuiltIn(.pointCoord, "gl_PointCoord", .float(2), .input, line: line)
                        loads.append { $0.load(v, type: .float(2)) }
                    case .frontFacing:
                        let v = try glBuiltIn(.frontFacing, "gl_FrontFacing", .bool, .input, line: line)
                        loads.append { $0.load(v, type: .bool) }
                    default:
                        throw PySpirvError("`\(param.name)` has no OpenGL ES 2 counterpart", line: line)
                    }
                case .location(let l):
                    let name: String
                    if param.name == "uv" { name = options.uvVarying; glReadsUV = true }
                    else if param.name == "color" { name = options.colorVarying; glReadsColor = true }
                    else { name = param.name }
                    let v = try glInput(name, input.type, location: l, line: line)
                    loads.append { $0.load(v, type: input.type) }
                }
            } else if let constant = interface.pushConstants.first(where: { $0.name == param.name }) {
                let v = try glUniform(constant.name, constant.type, line: line)
                loads.append { $0.load(v, type: constant.type) }
            } else {
                throw PySpirvError("`\(param.name)` is not a shader input", line: line)
            }
        }
        try glEntryPoint(.fragment, def: line, file: file) { e in
            let args = try loads.map { try $0(e) }
            let result = e.emit(.opFunctionCall, type: main.returnType, [main.id] + args.map(\.id))
            e.store(output, result.id)
        }
    }

    // MARK: Compute target

    private func emitGLES2Compute(_ interface: ComputeImageInterface, _ options: GLES2Options) throws {
        let main = program.functions[interface.entryPoint]!
        let line = main.def.lineno
        let file = program.origin(of: interface.entryPoint)
        let output = try glOutput("gl_FragColor", .float(4), location: 0, line: line)
        try glEntryPoint(.fragment, def: line, file: file) { e in
            var uv: Value?
            func readUV() throws -> Value {
                if let uv { return uv }
                let v = try self.glInput(options.uvVarying, .float(2), location: 0, line: line)
                self.glReadsUV = true
                uv = e.load(v, type: .float(2))
                return uv!
            }
            var resolution: Value?
            func readResolution() throws -> Value {
                if let resolution { return resolution }
                resolution = e.load(try self.glUniform("resolution", .float(2), line: line), type: .float(2))
                return resolution!
            }
            var fragCoord: Value?
            func readFragCoord() throws -> Value {
                if let fragCoord { return fragCoord }
                fragCoord = e.emit(.opFMul, type: .float(2), [try readUV().id, try readResolution().id])
                return fragCoord!
            }
            var args: [SpirvId] = []
            for param in main.params {
                if let input = interface.inputs[param.name] {
                    switch input {
                    case .uv:
                        args.append(try readUV().id)
                    case .fragCoord:
                        args.append(try readFragCoord().id)
                    case .pixel:
                        // y-down, as the compute target's store location is.
                        let c = try readFragCoord()
                        let h = e.swizzle(try readResolution(), [1])
                        let y = e.emit(.opFSub, type: .float, [h.id, e.swizzle(c, [1]).id])
                        let p = e.emit(.opCompositeConstruct, type: .float(2), [e.swizzle(c, [0]).id, y.id])
                        args.append(try e.convert(p, to: .int(2), line: line).id)
                    case .resolution:
                        args.append(try readResolution().id)
                    default:
                        args.append(e.load(try self.glUniform(param.name, input.type, line: line), type: input.type).id)
                    }
                } else if let argument = interface.arguments.first(where: { $0.name == param.name }) {
                    args.append(e.load(try self.glUniform(argument.name, argument.kind.type, line: line), type: argument.kind.type).id)
                } else if interface.textures.contains(where: { $0.name == param.name }) {
                    continue   // a handle: the sampler is a uniform the body names
                } else {
                    throw PySpirvError("`\(param.name)` is not a shader input", line: line)
                }
            }
            let result = e.emit(.opFunctionCall, type: main.returnType, [main.id] + args)
            e.store(output, result.id)
        }
    }

    // MARK: Graphics target

    private func emitGLES2Graphics(_ interface: GraphicsInterface, _ options: GLES2Options) throws {
        let vertex = program.functions[interface.vertexEntryPoint]!
        let fragment = program.functions[interface.fragmentEntryPoint]!
        guard case .structure(_, let members) = vertex.returnType else { preconditionFailure() }
        let varyings = Array(members.dropFirst())
        let vertexLine = vertex.def.lineno
        let fragmentLine = fragment.def.lineno
        let mat4 = ShaderType.matrix(.float(bits: 32), columns: 4, rows: 4)

        // Vertex: the attributes in, gl_Position and the varyings out.
        let position = try glBuiltIn(.position, "gl_Position", .float(4), .output, line: vertexLine)
        let varyingNames = glVaryingNames(varyings.map(\.0), interface, options)
        var outputs: [SpirvId] = []
        for (k, (_, type)) in varyings.enumerated() {
            let v = try glOutput(varyingNames[k], type, location: k, line: vertexLine)
            outputs.append(v)
        }
        var pointSize: SpirvId?
        if varyings.contains(where: { $0.0 == ShaderProgram.pointSizeField }) {
            pointSize = try glBuiltIn(.pointSize, "gl_PointSize", .float, .output, line: vertexLine)
        }
        try glEntryPoint(.vertex, def: vertexLine, file: program.origin(of: interface.vertexEntryPoint)) { e in
            func attribute(_ name: String, _ type: ShaderType, location: Int) throws -> Value {
                let v = try self.glInput(name, type, location: location, line: vertexLine)
                return e.load(v, type: type)
            }
            var args: [SpirvId] = []
            let instances = self.glFeedsInstances(interface.vertexEntryPoint)
            // The fields of the list inputs, after every other attribute.
            var fieldLocation = 3 + (interface.vertexAttributes.map(\.location).max() ?? -1) + 1
            for param in vertex.params {
                if param.type.isTexture { continue }
                if case .inputList(let element) = param.type, case .structure(_, let fields) = element {
                    // The instance's element: a vertex attribute for each field.
                    var parts: [SpirvId] = []
                    for (field, type) in fields {
                        parts.append(try attribute(field, type, location: fieldLocation).id)
                        fieldLocation += 1
                    }
                    args.append(e.emit(.opCompositeConstruct, type: element, parts).id)
                    continue
                }
                // Which `py_vertex` then has no parameter for.
                if instances, self.glIsInstanceIndex(param.name) { continue }
                if let named = interface.vertexAttributes.first(where: { $0.name == param.name }) {
                    // After the three the options name.
                    args.append(try attribute(named.name, named.type, location: 3 + named.location).id)
                } else if let input = interface.inputs[param.name] {
                    switch input {
                    case .positionAttribute(let size):
                        args.append(try attribute(options.positionAttribute, .float(size), location: 0).id)
                    case .texcoordAttribute:
                        args.append(try attribute(options.texcoordAttribute, .float(2), location: 1).id)
                    case .colorAttribute:
                        // As the generated vertex stage has it: the uniform
                        // instead when the options name one, its alpha times
                        // the opacity's.
                        var color: Value
                        if let uniform = options.colorUniform {
                            color = e.load(try self.glUniform(uniform, .float(4), line: vertexLine), type: .float(4))
                        } else {
                            color = try attribute(options.colorAttribute, .float(4), location: 2)
                        }
                        if let uniform = options.opacityUniform {
                            let opacity = e.load(try self.glUniform(uniform, .float, line: vertexLine), type: .float)
                            let one = e.builder.constant(float: 1)
                            let scale = e.emit(.opCompositeConstruct, type: .float(4), [one, one, one, opacity.id])
                            color = e.emit(.opFMul, type: .float(4), [color.id, scale.id])
                        }
                        args.append(color.id)
                    case .vertexIndex:
                        let v = try self.glBuiltIn(.vertexIndex, "gl_VertexIndex", .int, .input, line: vertexLine)
                        args.append(e.load(v, type: .int).id)
                    case .instanceIndex:
                        let v = try self.glBuiltIn(.instanceIndex, "gl_InstanceIndex", .int, .input, line: vertexLine)
                        args.append(e.load(v, type: .int).id)
                    case .uv, .fragCoord, .pixel, .frontFacing, .pointCoord:
                        throw PySpirvError("`\(param.name)` is a fragment input, not available in `\(interface.vertexEntryPoint)`", line: vertexLine)
                    default:
                        args.append(e.load(try self.glUniform(param.name, input.type, line: vertexLine), type: input.type).id)
                    }
                } else if let argument = interface.arguments.first(where: { $0.name == param.name }) {
                    args.append(e.load(try self.glUniform(argument.name, argument.kind.type, line: vertexLine), type: argument.kind.type).id)
                } else {
                    throw PySpirvError("`\(param.name)` is not a shader input", line: vertexLine)
                }
            }
            let result = e.emit(.opFunctionCall, type: vertex.returnType, [vertex.id] + args)
            var clip = e.emit(.opCompositeExtract, type: .float(4), [result.id, 0])
            // p * m * position, left to right.
            let matrices = try options.positionMatrices.map { e.load(try self.glUniform($0, mat4, line: vertexLine), type: mat4) }
            if var combined = matrices.first {
                for m in matrices.dropFirst() { combined = e.emit(.opMatrixTimesMatrix, type: mat4, [combined.id, m.id]) }
                clip = e.emit(.opMatrixTimesVector, type: .float(4), [combined.id, clip.id])
            }
            e.store(position, clip.id)
            for (k, (name, type)) in varyings.enumerated() {
                let field = e.emit(.opCompositeExtract, type: type, [result.id, UInt32(k + 1)])
                e.store(outputs[k], field.id)
                if let pointSize, name == ShaderProgram.pointSizeField { e.store(pointSize, field.id) }
            }
        }

        // Fragment: the varyings and gl_FragCoord in, gl_FragColor out.
        let color = try glOutput("gl_FragColor", .float(4), location: 0, line: fragmentLine)
        try glEntryPoint(.fragment, def: fragmentLine, file: program.origin(of: interface.fragmentEntryPoint)) { e in
            func varying(_ k: Int) throws -> Value {
                // The vertex stage's output's location; its name is the vertex
                // stage's, which Spirv2GLSL hands on by the location.
                let v = try self.glInput(varyingNames[k], key: "varying \(k) of the fragment stage", varyings[k].1, location: k, line: fragmentLine)
                return e.load(v, type: varyings[k].1)
            }
            var coord: Value?
            func fragCoord() throws -> Value {
                if let coord { return coord }
                let v = try self.glBuiltIn(.fragCoord, "gl_FragCoord", .float(4), .input, line: fragmentLine)
                coord = e.load(v, type: .float(4))
                return coord!
            }
            var resolution: Value?
            func readResolution() throws -> Value {
                if let resolution { return resolution }
                resolution = e.load(try self.glUniform("resolution", .float(2), line: fragmentLine), type: .float(2))
                return resolution!
            }
            var args: [SpirvId] = []
            for param in fragment.params {
                if param.type.isTexture { continue }
                if param.type == vertex.returnType {
                    // The vertex stage's class again, its position the fragment's own.
                    let fields = try varyings.indices.map { try varying($0).id }
                    args.append(e.emit(.opCompositeConstruct, type: vertex.returnType, [try fragCoord().id] + fields).id)
                } else if let k = varyings.firstIndex(where: { $0.0 == param.name }) {
                    args.append(try varying(k).id)
                } else if let input = interface.inputs[param.name] {
                    switch input {
                    case .uv:
                        let xy = e.swizzle(try fragCoord(), [0, 1])
                        args.append(e.emit(.opFDiv, type: .float(2), [xy.id, try readResolution().id]).id)
                    case .fragCoord:
                        args.append(e.swizzle(try fragCoord(), [0, 1]).id)
                    case .pixel:
                        let c = try fragCoord()
                        let h = e.swizzle(try readResolution(), [1])
                        let y = e.emit(.opFSub, type: .float, [h.id, e.swizzle(c, [1]).id])
                        let p = e.emit(.opCompositeConstruct, type: .float(2), [e.swizzle(c, [0]).id, y.id])
                        args.append(try e.convert(p, to: .int(2), line: fragmentLine).id)
                    case .frontFacing:
                        let v = try self.glBuiltIn(.frontFacing, "gl_FrontFacing", .bool, .input, line: fragmentLine)
                        args.append(e.load(v, type: .bool).id)
                    case .pointCoord:
                        let v = try self.glBuiltIn(.pointCoord, "gl_PointCoord", .float(2), .input, line: fragmentLine)
                        args.append(self.pointCoord(v, e).id)
                    case .resolution:
                        args.append(try readResolution().id)
                    case .vertexIndex, .instanceIndex, .positionAttribute, .texcoordAttribute, .colorAttribute:
                        throw PySpirvError("`\(param.name)` is a vertex input, not available in `\(interface.fragmentEntryPoint)`", line: fragmentLine)
                    default:
                        args.append(e.load(try self.glUniform(param.name, input.type, line: fragmentLine), type: input.type).id)
                    }
                } else if let argument = interface.arguments.first(where: { $0.name == param.name }) {
                    args.append(e.load(try self.glUniform(argument.name, argument.kind.type, line: fragmentLine), type: argument.kind.type).id)
                } else {
                    throw PySpirvError("`\(param.name)` is not a shader input", line: fragmentLine)
                }
            }
            let result = e.emit(.opFunctionCall, type: fragment.returnType, [fragment.id] + args)
            self.storeFragment(result, color: color, depth: nil, e)
        }
    }

    /// The varyings' names, `v_<field>`. Every other name of the program is
    /// the app's (an attribute of its vertex format, a uniform it sets, a
    /// texture it binds), so a varying that would take one gets a number
    /// instead: the field `color` beside an attribute `v_color` is
    /// `v_color_2`. The fragment stage reads it by its location.
    private func glVaryingNames(_ fields: [String], _ interface: GraphicsInterface, _ options: GLES2Options) -> [String] {
        var taken = Swift.Set(options.names(for: program.target).map(\.name))
        taken.insert("resolution")
        for texture in interface.textures {
            taken.insert(texture.name)
            taken.insert(texture.name + "_size")
        }
        // Whatever else the stages take is declared under its parameter's
        // name, and a list input's element under its fields'.
        for stage in [interface.vertexEntryPoint, interface.fragmentEntryPoint] {
            for param in program.functions[stage]!.params {
                taken.insert(param.name)
                if case .inputList(.structure(_, let fields)) = param.type { taken.formUnion(fields.map(\.0)) }
            }
        }
        var names: [String] = []
        for field in fields {
            var name = "v_" + field
            var k = 2
            while taken.contains(name) {
                name = "v_\(field)_\(k)"
                k += 1
            }
            taken.insert(name)
            names.append(name)
        }
        return names
    }
}

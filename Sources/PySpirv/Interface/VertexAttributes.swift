//
//  VertexAttributes.swift
//  PySpirv
//
//  What the graphics target's vertex stage reads from the host's vertex
//  buffers, taken off its `def`: every parameter that is not something the
//  target already provides is an attribute, at the location its place among
//  them gives.
//
//      def vertex(position: float3, normal: float3, joints: uint4, scene: Scene) -> Seen:
//                 # location 0      1               2             the class input
//

import PySwiftAST

/// One vertex attribute: an `Input` variable of the vertex entry point, which
/// the pipeline's vertex input state (`VkVertexInputAttributeDescription`)
/// feeds from a vertex buffer.
///
/// In the Python module it is a parameter of the vertex stage. In the SPIR-V
/// it keeps its name (`OpName`) and has a `Location`, so a host can match its
/// buffers to it by either. Which binding, format, offset and input rate feed
/// it is the host's to say; the module does not depend on them.
public struct ShaderVertexAttribute: Sendable, Hashable {
    public let name: String
    /// A `float`, `int` or `uint`, or a vector of 2 to 4 of them. The format
    /// feeding it has the same numeric type: a `float4` is fed by any float,
    /// `UNORM` or `SNORM` format, a `uint4` by a `UINT` one.
    public let type: ShaderType
    public let location: Int

    public init(name: String, type: ShaderType, location: Int) {
        self.name = name
        self.type = type
        self.location = location
    }

    /// Whether one location can feed a `type`: a 32-bit number or a vector of them.
    static func canBe(_ type: ShaderType) -> Bool {
        switch type.scalarKind {
        case .float(32), .int(32, _): return true
        default: return false
        }
    }
}

extension ShaderTarget {
    /// The target with its `vertexAttributes` taken from the module's vertex
    /// stage, when the interface lists none: each parameter that is not a
    /// vertex input, an argument or a texture, annotated with a type an
    /// attribute can have, gets the next location from 0, in the order they
    /// are declared. An interface that lists its own, for a host with fixed
    /// locations, is kept as it is. A parameter of any other type is left for
    /// `ShaderProgram`, which knows the class inputs and reports the rest.
    func inferringVertexAttributes(from module: Module) -> ShaderTarget {
        guard case .graphics(var i) = self, i.vertexAttributes.isEmpty else { return self }
        let stage = module.body.lazy.compactMap { stmt -> FunctionDef? in
            if case .functionDef(let def) = stmt, def.name == i.vertexEntryPoint { return def }
            return nil
        }.first
        guard let stage else { return self }
        // A texture is no reason against an attribute of its name: the one is
        // sampled where a parameter is annotated `Texture`, and this one is not.
        let provided = Swift.Set(i.parameterNames(vertex: true)).subtracting(i.textures.map(\.name))
        for arg in stage.args.posonlyArgs + stage.args.args where !provided.contains(arg.arg) {
            guard let annotation = arg.annotation,
                  let type = try? ShaderProgram.resolveType(annotation, line: stage.lineno),
                  ShaderVertexAttribute.canBe(type)
            else { continue }
            i.vertexAttributes.append(ShaderVertexAttribute(name: arg.arg, type: type, location: i.vertexAttributes.count))
        }
        return .graphics(i)
    }
}

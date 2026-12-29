//
//  TextureInference.swift
//  PySpirv
//
//  The named textures a module samples, read off its entry points: every
//  parameter annotated `Texture` or `TextureCube` is one, so the host never
//  has to list them.
//

import PySwiftAST

extension ShaderTarget {
    /// The target with its `textures` taken from the module's entry points,
    /// when the interface lists none: each parameter annotated `Texture` or
    /// `TextureCube`, in the order the entry points declare them, gets the next
    /// binding from the interface's `firstTextureBinding`. For a vertex +
    /// fragment pair it is one set for both stages, in the order the names
    /// first appear, the vertex stage first. An interface that lists its own textures, for a host with
    /// its own bindings, is kept as it is, and so is a fragment target, which
    /// has no textures. They are read top-down when the interface's
    /// `texturesAreTopDown` says so, y-up otherwise.
    func inferringTextures(from module: Module) -> ShaderTarget {
        switch self {
        case .fragment:
            return self
        case .computeImage(var i):
            guard i.textures.isEmpty else { return self }
            i.textures = Self.textures(of: [i.entryPoint], in: module, first: i.firstTextureBinding, isTopDown: i.texturesAreTopDown)
            return .computeImage(i)
        case .graphics(var i):
            guard i.textures.isEmpty else { return self }
            i.textures = Self.textures(of: [i.vertexEntryPoint, i.fragmentEntryPoint], in: module, first: i.firstTextureBinding, isTopDown: i.texturesAreTopDown)
            return .graphics(i)
        }
    }

    private static func textures(of entryPoints: [String], in module: Module, first: Int, isTopDown: Bool) -> [ShaderTexture] {
        var defs: [String: FunctionDef] = [:]
        var classes: Swift.Set<String> = []
        for stmt in module.body {
            switch stmt {
            case .functionDef(let def): defs[def.name] = defs[def.name] ?? def
            case .classDef(let c): classes.insert(c.name)
            default: break
            }
        }
        var textures: [ShaderTexture] = []
        for entryPoint in entryPoints {
            guard let def = defs[entryPoint] else { continue }
            for arg in def.args.posonlyArgs + def.args.args {
                guard let kind = kind(of: arg.annotation, classes: classes), !textures.contains(where: { $0.name == arg.arg }) else { continue }
                textures.append(ShaderTexture(name: arg.arg, binding: first + textures.count, isTopDown: isTopDown, kind: kind))
            }
        }
        return textures
    }

    /// `Texture` or `pyspirv.Texture`, as `ShaderProgram.resolveType` reads
    /// it; a class of the module's own called `Texture` is that class.
    private static func kind(of annotation: Expression?, classes: Swift.Set<String>) -> ShaderTextureKind? {
        let type: ShaderType?
        switch annotation {
        case .name(let n): type = classes.contains(n.id) ? nil : ShaderType.texture(named: n.id)
        case .attribute(let a): type = ShaderType.texture(named: a.attr)
        default: type = nil
        }
        guard case .texture(let kind, _)? = type else { return nil }
        return kind
    }
}

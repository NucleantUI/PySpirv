//
//  ClassInputs.swift
//  PySpirv
//
//  The storage buffers an entry point reads its class parameters from: one
//  per class (or list of one), each at its own binding, so blocks the host
//  writes at different rates, a scene's matrices and a material's values,
//  are buffers of their own.
//

/// One class input: a `readonly buffer`, std430, holding a class of the
/// module's whole, or its elements one after another for a list.
///
/// It is known by its class. Parameters of the same type, in either stage and
/// under any name, read the same buffer.
public struct ShaderClassInput: Sendable, Hashable {
    /// The class's name, which is also the `OpName` of the struct inside the
    /// buffer's block. An imported class has its module's in front, however
    /// it was imported: `scene.Placement`.
    public let className: String
    /// A `list[…]` of the class, as many elements as the host binds.
    public let isList: Bool
    /// The first, in the order the entry points declare them, the vertex
    /// stage's before the fragment stage's, is at the interface's
    /// `inputBinding`. Each other one is at the next binding above everything
    /// the interface binds, its textures included.
    public let binding: Int
    /// The parameter type that reads it.
    let type: ShaderType

    /// The buffer's `OpName`: `uInput` for the first, `uInput_Look` for others.
    func variableName(isFirst: Bool) -> String {
        isFirst ? "uInput" : isList ? "uInput_list_\(className)" : "uInput_\(className)"
    }
}

extension ShaderTarget {
    /// The highest binding this target's own resources take, the first class
    /// input's included.
    var highestBinding: Int {
        switch self {
        case .fragment: return -1
        case .computeImage(let i):
            return ([i.outputBinding, i.uniformBinding, i.inputBinding] + [i.contentBinding, i.argumentsBinding].compactMap { $0 }
                    + i.textures.map(\.binding)).max()!
        case .graphics(let i):
            return ([i.uniformBinding, i.inputBinding] + [i.contentBinding, i.argumentsBinding].compactMap { $0 }
                    + i.textures.map(\.binding)).max()!
        }
    }
}

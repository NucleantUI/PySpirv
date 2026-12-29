//
//  StageOutputs.swift
//  PySpirv
//
//  What the graphics target's stages write besides a position, varyings and a
//  color: fields with a name of their own in the class a stage returns, after
//  its first.
//
//      class Seen:                       class Painted:
//          position: float4                  color: float4
//          point_size: float                 depth: float
//          uv: float2
//
//      def vertex(...) -> Seen:          def fragment(...) -> Painted:
//

import SpirvCore

/// The field of the fragment stage's returned class holding the depth it
/// writes instead of its triangle's (`BuiltIn FragDepth`), by its name.
/// `depth_greater` and `depth_less` promise which side of the triangle's own
/// depth it is on, so the GPU can still drop a hidden fragment before running
/// the stage.
enum FragmentDepth: String, CaseIterable {
    case any = "depth"
    case greater = "depth_greater"
    case less = "depth_less"

    /// Vulkan asks for `DepthReplacing` of every module that writes the depth,
    /// a promise beside it or not.
    var executionModes: [SpirvExecutionMode] {
        switch self {
        case .any: return [.depthReplacing]
        case .greater: return [.depthReplacing, .depthGreater]
        case .less: return [.depthReplacing, .depthLess]
        }
    }

    static let names = allCases.map { "`\($0.rawValue)`" }.joined(separator: ", ")
}

extension ShaderProgram {
    /// The varying whose value is also the size of the point a vertex draws
    /// (`BuiltIn PointSize`).
    static let pointSizeField = "point_size"

    /// Checks the class a fragment stage returns, the pixel's color and at
    /// most one depth, and says which depth that is.
    static func fragmentDepth(of type: ShaderType, returnedBy stage: String, line: Int) throws -> FragmentDepth? {
        guard case .structure(let name, let members) = type, let first = members.first, first.1 == .float(4) else {
            throw PySpirvError("`\(stage)` must return a `float4`, the pixel color, or a class whose first field is that", line: line)
        }
        var depth: FragmentDepth?
        for (field, type) in members.dropFirst() {
            guard let kind = FragmentDepth(rawValue: field) else {
                throw PySpirvError("`\(stage)` cannot write `\(field)` of `\(name)`: after the pixel color, the class it returns holds one of \(FragmentDepth.names)", line: line)
            }
            guard type == .float else {
                throw PySpirvError("`\(field)` of `\(name)` is the fragment's depth and must be a `float`, not `\(type)`", line: line)
            }
            if let depth {
                throw PySpirvError("`\(name)` holds the fragment's depth twice, as `\(depth.rawValue)` and `\(field)`", line: line)
            }
            depth = kind
        }
        return depth
    }
}

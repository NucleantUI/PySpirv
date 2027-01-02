//
//  GLES2Options.swift
//  PySpirv
//
//  What the OpenGL ES 2 stages call what the app hands them, and how the
//  vertex stage a fragment or compute target gets places its quad. Every
//  name is an option, so the stages fit whatever program the app links them
//  into; the defaults are plain names, no matrices, the color from an
//  attribute.
//

import Spirv2GLSL

/// The names OpenGL ES 2 output uses for its attributes, varyings and the
/// content sampler, and how the generated vertex stage transforms and colors
/// its vertices.
///
/// A fragment or compute target gets a vertex stage written from them:
///
/// ```glsl
/// attribute vec2 a_position;              // positionAttribute
/// attribute vec2 a_texcoord;              // texcoordAttribute, when the fragment stage reads uv
/// attribute vec4 a_color;                 // colorAttribute, when it reads color and colorUniform is nil
/// varying vec2 v_uv;                      // uvVarying
/// varying vec4 v_color;                   // colorVarying
/// void main(void) {
///     v_color = a_color;                  // colorUniform instead, times opacityUniform as alpha
///     v_uv = a_texcoord;                  // vec2(a_texcoord.x, 1.0 - a_texcoord.y) with uvIsTopDown
///     gl_Position = vec4(a_position.xy, 0.0, 1.0);   // positionMatrices first, left to right
/// }
/// ```
///
/// A graphics target's `vertex` takes the attributes as parameters instead:
/// `position` (a `float2` by default, see `positionSize`), `texcoord: float2`
/// and `color: float4` read `positionAttribute`, `texcoordAttribute` and
/// `colorAttribute`, each of `attributes` the attribute of its own name, and
/// the position it returns goes through `positionMatrices` too. Its `color`
/// is `colorUniform` instead, times `opacityUniform` as alpha, as the
/// generated vertex stage's is.
public struct GLES2Options: Sendable, Hashable {
    /// The position each vertex comes with.
    public var positionAttribute: String
    /// How many floats the position attribute holds: 2 (`vec2`, the
    /// default), 3 or 4. A graphics target's `position` is a `float2`,
    /// `float3` or `float4` to match; the generated vertex stage fills in
    /// `z = 0` and `w = 1`.
    public var positionSize: Int
    /// The vertex attributes a graphics target's `vertex` may take besides
    /// `position`, `texcoord` and `color`, each a parameter of the
    /// attribute's name: `["normal": .float3]`. A `float`, `float2`, `float3`
    /// or `float4`. Empty, they are whatever it declares, as in SPIR-V.
    public var attributes: [String: ShaderArgumentKind]
    /// The `vec2` texture coordinate each vertex comes with, passed on as `uvVarying`.
    public var texcoordAttribute: String
    /// The texture coordinates run top-down, so the generated vertex stage
    /// passes on `(x, 1 - y)` and `uv` (and `frag_coord`, `pixel` from it) is
    /// y-up. A graphics target's `texcoord` is the attribute as it is.
    public var uvIsTopDown: Bool
    /// The `vec4` color each vertex comes with, passed on as `colorVarying`,
    /// and a graphics target's `color`; not used when `colorUniform` is set.
    public var colorAttribute: String
    /// A `vec4` uniform the color is instead: the generated vertex stage's,
    /// and a graphics target's `color`.
    public var colorUniform: String?
    /// A `float` uniform that color's alpha is multiplied by.
    public var opacityUniform: String?
    /// `mat4` uniforms the position is multiplied by, left to right:
    /// `["p", "m"]` is `gl_Position = p * m * vec4(position.xy, 0.0, 1.0)`.
    /// None: the position is already in clip space.
    public var positionMatrices: [String]
    /// The `vec2` varying the fragment stage reads `uv` from.
    public var uvVarying: String
    /// The `vec4` varying the fragment stage reads `color` from (fragment target).
    public var colorVarying: String
    /// The `sampler2D` uniform `layer()` samples.
    public var contentSampler: String

    public init(
        positionAttribute: String = "a_position",
        positionSize: Int = 2,
        attributes: [String: ShaderArgumentKind] = [:],
        texcoordAttribute: String = "a_texcoord",
        uvIsTopDown: Bool = false,
        colorAttribute: String = "a_color",
        colorUniform: String? = nil,
        opacityUniform: String? = nil,
        positionMatrices: [String] = [],
        uvVarying: String = "v_uv",
        colorVarying: String = "v_color",
        contentSampler: String = "u_content"
    ) {
        self.positionAttribute = positionAttribute
        self.positionSize = positionSize
        self.attributes = attributes
        self.texcoordAttribute = texcoordAttribute
        self.uvIsTopDown = uvIsTopDown
        self.colorAttribute = colorAttribute
        self.colorUniform = colorUniform
        self.opacityUniform = opacityUniform
        self.positionMatrices = positionMatrices
        self.uvVarying = uvVarying
        self.colorVarying = colorVarying
        self.contentSampler = contentSampler
    }

    /// Every name the options give, by the option's key, as a `pyspirv.toml`
    /// and `pyspirvc` have it.
    var names: [(option: String, name: String)] {
        var all = [
            ("position-attribute", positionAttribute), ("texcoord-attribute", texcoordAttribute),
            ("color-attribute", colorAttribute), ("uv-varying", uvVarying),
            ("color-varying", colorVarying), ("content-sampler", contentSampler),
        ]
        if let colorUniform { all.append(("color-uniform", colorUniform)) }
        if let opacityUniform { all.append(("opacity-uniform", opacityUniform)) }
        for matrix in positionMatrices { all.append(("position-matrices", matrix)) }
        for name in attributes.keys.sorted() { all.append(("attributes", name)) }
        return all
    }

    /// The names `target`'s stages can declare, which are the ones that can
    /// clash. The others stay what they are, a default or what another
    /// section of the file needs, and are held against nothing:
    ///
    ///     fragment   the quad's attributes and matrices, the color, both varyings
    ///     compute    the quad's attributes and matrices, `uvVarying`
    ///     graphics   the attributes and matrices, the color
    ///
    /// and the content sampler where the target has a content image. The
    /// color is `colorUniform` when that is set and `colorAttribute`
    /// otherwise, never both.
    func names(for target: ShaderTarget) -> [(option: String, name: String)] {
        var used: Swift.Set<String> = ["position-attribute", "texcoord-attribute", "position-matrices"]
        let color = [colorUniform == nil ? "color-attribute" : "color-uniform", "opacity-uniform"]
        switch target {
        case .fragment:
            used.formUnion(color + ["uv-varying", "color-varying"])
        case .computeImage:
            used.insert("uv-varying")
        case .graphics:
            used.formUnion(color + ["attributes"])
        }
        if target.contentBinding != nil { used.insert("content-sampler") }
        return names.filter { used.contains($0.option) }
    }

    /// Each name is a GLSL identifier GLSL does not keep for itself, and no
    /// two that `target` uses are the same.
    func validate(for target: ShaderTarget) throws {
        guard (2...4).contains(positionSize) else {
            throw PySpirvError("`position-size` is 2, 3 or 4, not \(positionSize)")
        }
        for (name, kind) in attributes.sorted(by: { $0.key < $1.key }) {
            switch kind {
            case .float, .float2, .float3, .float4: break
            default: throw PySpirvError("attribute `\(name)` is a `\(kind)`; an attribute is a float, float2, float3 or float4")
            }
        }
        for (option, name) in names {
            let isIdentifier = name.first.map { $0 == "_" || ($0.isASCII && $0.isLetter) } == true
                && name.allSatisfy { $0 == "_" || ($0.isASCII && ($0.isLetter || $0.isNumber)) }
            guard isIdentifier, GLSLESTranslator.isDeclarableName(name) else {
                throw PySpirvError("`\(option)` `\(name)` is not a name a GLSL ES 1.00 shader can declare")
            }
        }
        var seen: [String: String] = [:]
        for (option, name) in names(for: target) {
            if let other = seen[name] {
                throw PySpirvError(option == other ? "`\(option)` names `\(name)` twice" : "`\(option)` and `\(other)` are both `\(name)`")
            }
            seen[name] = option
        }
    }
}

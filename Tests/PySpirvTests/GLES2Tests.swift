import Foundation
import Testing
@testable import PySpirv

private let glslangTool = ["/usr/local/bin/glslangValidator", "/opt/homebrew/bin/glslangValidator"].first(where: FileManager.default.isExecutableFile(atPath:))

/// What glslangValidator prints for `arguments`, and whether it accepted them.
private func runGlslang(_ tool: String, _ arguments: [String]) throws -> (output: String, ok: Bool) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = arguments
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    try p.run()
    let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    p.waitUntilExit()
    return (output, p.terminationStatus == 0)
}

/// glslangValidator on both stages, which takes a shader without `#version`
/// as GLSL ES 1.00; nil when the tool is not installed. `appendixA` holds
/// them to the least GLSL ES 1.00 promises (its Appendix A), as a strict
/// driver and WebGL 1 do: no loop but a counting `for`, no index but one of
/// constants and loop indices.
private func glslang(_ shader: GLES2Shader, appendixA: Bool = false) throws -> String? {
    guard let tool = glslangTool else { return nil }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pyspirv-gles2-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let vertex = dir.appendingPathComponent("shader.vert"), fragment = dir.appendingPathComponent("shader.frag")
    try Data(shader.vertex.utf8).write(to: vertex)
    try Data(shader.fragment.utf8).write(to: fragment)
    var arguments = [vertex.path, fragment.path]
    if appendixA {
        // Its default limits, with every one Appendix A leaves to the driver off.
        let limits = try runGlslang(tool, ["-c"]).output.split(separator: "\n").map { line -> String in
            let words = line.split(separator: " ")
            let isOptional = words.count == 2 && (words[0].hasSuffix("Loops") || words[0].hasSuffix("Indexing"))
            return isOptional ? "\(words[0]) 0" : String(line)
        }
        let config = dir.appendingPathComponent("limits.conf")
        try Data(limits.joined(separator: "\n").utf8).write(to: config)
        arguments.insert(config.path, at: 0)
    }
    let result = try runGlslang(tool, arguments)
    return result.ok ? "" : result.output
}

/// Compiles for OpenGL ES 2 and checks both stages with glslang when it is there.
@discardableResult
private func compileES(_ source: String, target: ShaderTarget = .nucleant, modules: [String: String] = [:], sourceLocation: SourceLocation = #_sourceLocation) throws -> GLES2Shader {
    let shader = try PySpirv.compileGLES2(source, target: target, modules: modules)
    if let result = try glslang(shader) {
        #expect(result.isEmpty, "glslang:\n\(result)\n--- fragment ---\n\(shader.fragment)", sourceLocation: sourceLocation)
    }
    return shader
}

private func expectESError(_ source: String, target: ShaderTarget = .nucleant, _ needle: String, line: Int, sourceLocation: SourceLocation = #_sourceLocation) {
    do {
        _ = try PySpirv.compileGLES2(source, target: target)
        Issue.record("expected an error containing \"\(needle)\"", sourceLocation: sourceLocation)
    } catch let error as PySpirvError {
        #expect(error.message.contains(needle), "got: \(error)", sourceLocation: sourceLocation)
        #expect(error.line == line, "line of: \(error)", sourceLocation: sourceLocation)
    } catch {
        Issue.record("unexpected error \(error)", sourceLocation: sourceLocation)
    }
}

private let compute = ShaderTarget.computeImage(.nucleantUI(samplesContent: true))

@Suite("OpenGL ES 2")
struct GLES2Tests {

    // MARK: Examples

    @Test("the examples OpenGL ES 2 can express compile and validate", arguments: [
        ("plasma.py", ShaderTarget.nucleant),
        ("forward_color.py", .nucleant),
        ("plan_example.py", .nucleant),
        ("compute/effect_ripple.py", .computeImage(.nucleantUI(samplesContent: true))),
        ("compute/effect_bloom.py", .computeImage(.nucleantUI(samplesContent: true, contentIsTopDown: true))),
        ("module_style.py", .nucleant),
    ])
    func examples(_ example: (String, ShaderTarget)) throws {
        let source = try String(contentsOf: examplesDirectory.appendingPathComponent(example.0), encoding: .utf8)
        let shader = try compileES(source, target: example.1)
        #expect(shader.fragment.contains("gl_FragColor = py_main("))
    }

    @Test("an example importing modules beside it")
    func imports() throws {
        let file = examplesDirectory.appendingPathComponent("imports/orbit.py")
        let shader = try PySpirv.compileGLES2(contentsOf: file, target: compute)
        #expect(try glslang(shader) ?? "" == "")
        #expect(shader.fragment.contains("palette_ramp("))
        #expect(!shader.fragment.contains("palette.ramp"))
    }

    @Test("the examples it cannot express fail at the line that needs more", arguments: [
        ("builtins.py", 13, "isnan"),
        ("control_flow.py", 40, "no counter steps by a constant"),
        ("lambdas_and_types.py", 8, "unsigned"),
    ])
    func unsupportedExamples(_ example: (String, Int, String)) throws {
        let source = try String(contentsOf: examplesDirectory.appendingPathComponent(example.0), encoding: .utf8)
        expectESError(source, example.2, line: example.1)
    }

    // MARK: The names the stages declare

    @Test("a fragment target reads the generated vertex stage's varyings and writes gl_FragColor")
    func fragmentInterface() throws {
        let shader = try compileES("""
            def main(uv: float2, color: float4, frag_coord: float4, time: float) -> float4:
                return color * float4(uv, frag_coord.x * 0.0 + sin(time), 1.0)
            """)
        #expect(shader.fragment.contains("varying vec2 v_uv;"))
        #expect(shader.fragment.contains("varying vec4 v_color;"))
        #expect(shader.fragment.contains("uniform float time;"))
        #expect(shader.fragment.contains("gl_FragColor = py_main(v_uv, v_color, gl_FragCoord, time);"))
        // A quad already in clip space, its color from an attribute.
        #expect(shader.vertex.contains("attribute vec2 a_position;"))
        #expect(shader.vertex.contains("attribute vec4 a_color;"))
        #expect(shader.vertex.contains("v_color = a_color;"))
        #expect(shader.vertex.contains("v_uv = a_texcoord;"))
        #expect(shader.vertex.contains("gl_Position = vec4(a_position.xy, 0.0, 1.0);"))
        #expect(!shader.vertex.contains("uniform"))
        #expect(shader.singleFile.hasPrefix("---VERTEX SHADER---\n"))
        #expect(shader.singleFile.contains("\n---FRAGMENT SHADER---\n"))
    }

    @Test("the vertex stage passes on only the varyings the fragment stage reads")
    func onlyReadVaryings() throws {
        let shader = try compileES("""
            def main(frag_coord: float4) -> float4:
                return float4(fract(frag_coord.x), 0.0, 0.0, 1.0)
            """)
        #expect(!shader.vertex.contains("varying"))
        #expect(!shader.vertex.contains("a_texcoord"))
        #expect(!shader.vertex.contains("a_color"))
        #expect(shader.vertex.contains("gl_Position = vec4(a_position.xy, 0.0, 1.0);"))
    }

    @Test("every name, the matrices and the color's source are options")
    func renamed() throws {
        let options = GLES2Options(
            positionAttribute: "vPosition", texcoordAttribute: "vTexCoords0",
            colorUniform: "color", opacityUniform: "opacity",
            positionMatrices: ["projection_mat", "modelview_mat"],
            uvVarying: "tex_coord0", colorVarying: "frag_color", contentSampler: "texture0"
        )
        let shader = try PySpirv.compileGLES2("""
            def main(uv: float2, color: float4) -> float4:
                return color * float4(uv, 0.0, 1.0)
            """, target: .nucleant, options: options)
        #expect(try glslang(shader) ?? "" == "")
        for line in ["attribute vec2 vPosition;", "attribute vec2 vTexCoords0;", "uniform mat4 projection_mat;",
                     "uniform mat4 modelview_mat;", "uniform vec4 color;", "uniform float opacity;",
                     "frag_color = color * vec4(1.0, 1.0, 1.0, opacity);", "tex_coord0 = vTexCoords0;",
                     "gl_Position = projection_mat * modelview_mat * vec4(vPosition.xy, 0.0, 1.0);"] {
            #expect(shader.vertex.contains(line), "\(line)")
        }
        #expect(!shader.vertex.contains("attribute vec4"), "the color is the uniform, not an attribute")
        #expect(shader.fragment.contains("gl_FragColor = py_main(tex_coord0, frag_color);"))
        let effect = try PySpirv.compileGLES2("""
            def main(uv: float2) -> float4:
                return layer(uv)
            """, target: compute, options: options)
        #expect(effect.fragment.contains("uniform sampler2D texture0;"))
        #expect(effect.fragment.contains("texture2D(texture0, "))
    }

    @Test("uvIsTopDown flips the texture coordinate the generated vertex stage passes on")
    func uvTopDown() throws {
        let source = """
            def main(uv: float2, frag_coord: float2, resolution: float2) -> float4:
                return float4(uv, frag_coord.x / resolution.x, 1.0)
            """
        let upright = try compileES(source, target: compute)
        #expect(upright.vertex.contains("v_uv = a_texcoord;"))
        let flipped = try PySpirv.compileGLES2(source, target: compute, options: GLES2Options(uvIsTopDown: true))
        #expect(try glslang(flipped) ?? "" == "")
        #expect(flipped.vertex.contains("v_uv = vec2(a_texcoord.x, 1.0 - a_texcoord.y);"))
        // `frag_coord` follows `uv`; the fragment stage itself is the same.
        #expect(flipped.fragment == upright.fragment)
    }

    @Test("a graphics target's vertex stage takes the vertex attributes, its position through the matrices")
    func graphicsAttributes() throws {
        let options = GLES2Options(
            positionAttribute: "vPosition", texcoordAttribute: "vTexCoords0", colorAttribute: "vColor",
            positionMatrices: ["projection_mat", "modelview_mat"]
        )
        let shader = try PySpirv.compileGLES2("""
            class V:
                position: float4
                st: float2
                tint: float4

            def vertex(position: float2, texcoord: float2, color: float4, time: float) -> V:
                wave = sin(position.x * 0.02 + time) * 20.0
                return V(float4(position.x, position.y + wave, 0.0, 1.0), texcoord, color)

            def fragment(st: float2, tint: float4) -> float4:
                return tint * float4(st, 0.0, 1.0)
            """, target: .graphics(.nucleantUI(arguments: [])), options: options)
        #expect(try glslang(shader) ?? "" == "")
        for line in ["attribute vec2 vPosition;", "attribute vec2 vTexCoords0;", "attribute vec4 vColor;",
                     "uniform mat4 projection_mat;", "uniform mat4 modelview_mat;", "uniform float time;",
                     "gl_Position = projection_mat * modelview_mat * t.position;", "varying vec2 v_st;"] {
            #expect(shader.vertex.contains(line), "\(line)")
        }
        #expect(shader.vertex.contains("py_vertex(vPosition, vTexCoords0, vColor, time)"))
        #expect(!shader.fragment.contains("attribute"))
    }

    @Test("any vertex attributes, and a position of 3 floats, for a custom vertex format")
    func customAttributes() throws {
        let options = GLES2Options(
            positionAttribute: "v_pos", positionSize: 3,
            attributes: ["v_normal": .float3, "size": .float],
            positionMatrices: ["projection_mat", "modelview_mat"]
        )
        let shader = try PySpirv.compileGLES2("""
            class V:
                position: float4
                light: float

            def vertex(position: float3, v_normal: float3, size: float, time: float) -> V:
                light = max(dot(normalize(v_normal), float3(0.0, 0.0, 1.0)), 0.0)
                return V(float4(position * size, 1.0), light)

            def fragment(light: float) -> float4:
                return float4(float3(light), 1.0)
            """, target: .graphics(.nucleantUI(arguments: [])), options: options)
        #expect(try glslang(shader) ?? "" == "")
        for line in ["attribute vec3 v_pos;", "attribute vec3 v_normal;", "attribute float size;",
                     "py_vertex(v_pos, v_normal, size, time)",
                     "gl_Position = projection_mat * modelview_mat * t.position;"] {
            #expect(shader.vertex.contains(line), "\(line)")
        }
        // The generated vertex stage of the other targets takes the position's size too.
        let quad = try compileES("""
            def main(uv: float2) -> float4:
                return float4(uv, 0.0, 1.0)
            """, target: compute)
        #expect(quad.vertex.contains("vec4(a_position.xy, 0.0, 1.0)"))
        let quad3 = try PySpirv.compileGLES2("def main(uv: float2) -> float4:\n    return float4(uv, 0.0, 1.0)\n", target: compute, options: GLES2Options(positionSize: 3))
        #expect(quad3.vertex.contains("attribute vec3 a_position;"))
        #expect(quad3.vertex.contains("gl_Position = vec4(a_position.xyz, 1.0);"))
    }

    @Test("attributes must fit: a float to float4, a free name, a graphics target, a position of 2 to 4 floats")
    func attributeMistakes() {
        let graphics = """
            class V:
                position: float4

            def vertex(position: float2) -> V:
                return V(float4(position, 0.0, 1.0))

            def fragment() -> float4:
                return float4(1.0)
            """
        for (source, target, options, needle) in [
            (graphics, ShaderTarget.graphics(.nucleantUI(arguments: [])), GLES2Options(attributes: ["time": .float]), "attribute `time` clashes"),
            (graphics, .graphics(.nucleantUI(arguments: [])), GLES2Options(attributes: ["w": .floatArray]), "an attribute is a float"),
            (graphics, .graphics(.nucleantUI(arguments: [])), GLES2Options(positionSize: 5), "`position-size` is 2, 3 or 4"),
            ("def main(uv: float2) -> float4:\n    return float4(uv, 0.0, 1.0)\n", compute, GLES2Options(attributes: ["w": .float]), "only a graphics target"),
            (graphics, .graphics(.nucleantUI(arguments: [])), GLES2Options(positionSize: 3), "is a `float3` input, not `float2`"),
        ] {
            do {
                _ = try PySpirv.compileGLES2(source, target: target, options: options)
                Issue.record("expected an error containing \(needle)")
            } catch let error as PySpirvError {
                #expect(error.message.contains(needle), "got: \(error)")
            } catch {
                Issue.record("unexpected error \(error)")
            }
        }
    }

    @Test("the vertex attributes are vertex inputs")
    func attributesOnlyInTheVertexStage() throws {
        let module = """
            class V:
                position: float4

            def vertex(position: float2) -> V:
                return V(float4(position, 0.0, 1.0))

            def fragment(position: float2) -> float4:
                return float4(position, 0.0, 1.0)
            """
        expectESError(module, target: .graphics(.nucleantUI(arguments: [])), "is not a shader input", line: 7)
    }

    @Test("the attributes of a SPIR-V vertex stage are written out too, integer ones refused")
    func spirvAttributes() throws {
        func module(_ type: String) -> String {
            """
            class V:
                position: float4
                shade: float

            def vertex(position: float2, normal: float3, extra: \(type)) -> V:
                return V(float4(position, 0.0, 1.0), normal.z + float(extra.x))

            def fragment(shade: float) -> float4:
                return float4(shade)
            """
        }
        let shader = try PySpirv.compileGLES2(module("float2"), target: .nucleantUIGraphics)
        #expect(try glslang(shader) ?? "" == "")
        for line in ["attribute vec2 a_position;", "attribute vec3 normal;", "attribute vec2 extra;"] {
            #expect(shader.vertex.contains(line), "\(line)")
        }
        expectESError(module("uint2"), target: .nucleantUIGraphics, "vertex attribute `extra` is a `uint2`", line: 5)
    }

    @Test("a name an option gives must be one GLSL lets a shader declare, and its own")
    func badNames() {
        for (options, needle) in [
            (GLES2Options(uvVarying: "gl_TexCoord"), "`uv-varying` `gl_TexCoord`"),
            (GLES2Options(contentSampler: "two words"), "`content-sampler` `two words`"),
            (GLES2Options(colorUniform: "vec4"), "`color-uniform` `vec4`"),
            (GLES2Options(uvVarying: "v", colorVarying: "v"), "`color-varying` and `uv-varying` are both `v`"),
            (GLES2Options(colorAttribute: "v_color"), "`color-varying` and `color-attribute` are both `v_color`"),
            (GLES2Options(positionMatrices: ["m", "m"]), "`position-matrices` names `m` twice"),
        ] {
            do {
                _ = try PySpirv.compileGLES2("def main(uv: float2) -> float4:\n    return float4(uv, 0.0, 1.0)\n", target: .nucleant, options: options)
                Issue.record("expected an error containing \(needle)")
            } catch let error as PySpirvError {
                #expect(error.message.contains(needle), "got: \(error)")
            } catch {
                Issue.record("unexpected error \(error)")
            }
        }
    }

    /// A fragment target has both varyings and a color; a compute target no
    /// color, a graphics target no varying of an option's name, and only a
    /// target with `content` a content sampler.
    @Test("a name is held against the others its target uses, and no others")
    func namesOfOtherTargets() throws {
        let quad = "def main(uv: float2) -> float4:\n    return float4(uv, 0.0, 1.0)\n"
        let graphics = """
            class V:
                position: float4
                tint: float4

            def vertex(position: float2, color: float4) -> V:
                return V(float4(position, 0.0, 1.0), color)

            def fragment(tint: float4) -> float4:
                return tint
            """
        // `colorVarying` is `v_color` by default, and a graphics target has none.
        let shader = try PySpirv.compileGLES2(graphics, target: .nucleantUIGraphics, options: GLES2Options(colorAttribute: "v_color"))
        #expect(try glslang(shader) ?? "" == "")
        #expect(shader.vertex.contains("attribute vec4 v_color;"))
        #expect(shader.vertex.contains("py_vertex(a_position, v_color)"))
        _ = try PySpirv.compileGLES2(graphics, target: .nucleantUIGraphics, options: GLES2Options(texcoordAttribute: "v_uv", contentSampler: "v_color"))
        // The color is the uniform or the attribute, never both.
        _ = try PySpirv.compileGLES2(quad, target: .nucleant, options: GLES2Options(colorAttribute: "color", colorUniform: "color"))
        // A compute target has no color.
        _ = try PySpirv.compileGLES2(quad, target: .nucleantUI, options: GLES2Options(colorAttribute: "v_uv", colorVarying: "a_position"))
        for (source, target, options, needle) in [
            (quad, compute, GLES2Options(uvVarying: "u_content"), "`content-sampler` and `uv-varying` are both `u_content`"),
            (graphics, ShaderTarget.nucleantUIGraphics, GLES2Options(attributes: ["a_color": .float4]), "`attributes` and `color-attribute` are both `a_color`"),
            (graphics, .nucleantUIGraphics, GLES2Options(colorUniform: "m", positionMatrices: ["m"]), "`position-matrices` and `color-uniform` are both `m`"),
        ] {
            do {
                _ = try PySpirv.compileGLES2(source, target: target, options: options)
                Issue.record("expected an error containing \(needle)")
            } catch let error as PySpirvError {
                #expect(error.message.contains(needle), "got: \(error)")
            } catch {
                Issue.record("unexpected error \(error)")
            }
        }
    }

    /// The attribute's name is the app's (KivEnt pushes its colors as
    /// `v_color`); the varying is the shader's own, and links by its location.
    @Test("a varying gets a number when the program has its name already")
    func varyingBesideItsName() throws {
        let options = GLES2Options(positionMatrices: ["v_shade"])
        let shader = try PySpirv.compileGLES2("""
            class Corner:
                position: float4
                color: float4
                shade: float
                uv: float2

            def vertex(pos: float2, v_color: float4, v_uv: Texture) -> Corner:
                return Corner(float4(pos, 0.0, 1.0), color=v_color, shade=v_uv(pos).r, uv=pos)

            def fragment(corner: Corner, v_color_2: float) -> float4:
                return corner.color * corner.shade * v_color_2 + float4(corner.uv, 0.0, 0.0)
            """, target: .graphics(.nucleantUI(arguments: [("v_color_2", .float)])), options: options)
        #expect(try glslang(shader) ?? "" == "")
        for line in ["attribute vec4 v_color;", "uniform sampler2D v_uv;", "uniform mat4 v_shade;",
                     "varying vec4 v_color_3;", "varying float v_shade_2;", "varying vec2 v_uv_2;",
                     "v_color_3 = t.color;", "v_shade_2 = t.shade;", "v_uv_2 = t.uv;"] {
            #expect(shader.vertex.contains(line), "\(line)\n\(shader.vertex)")
        }
        for line in ["varying vec4 v_color_3;", "varying float v_shade_2;", "varying vec2 v_uv_2;", "uniform float v_color_2;"] {
            #expect(shader.fragment.contains(line), "\(line)\n\(shader.fragment)")
        }
        // Nothing else is renamed: a varying no other name takes stays `v_<field>`.
        let plain = try compileES("""
            class V:
                position: float4
                color: float4

            def vertex(position: float2, color: float4) -> V:
                return V(float4(position, 0.0, 1.0), color)

            def fragment(color: float4) -> float4:
                return color
            """, target: .nucleantUIGraphics)
        #expect(plain.vertex.contains("varying vec4 v_color;"))
        #expect(plain.fragment.contains("gl_FragColor = py_fragment(v_color);"))
    }

    @Test("two of the app's names that are the same say what each is")
    func sameNameTwice() {
        do {
            _ = try PySpirv.compileGLES2("""
                class V:
                    position: float4

                def vertex(pos: float4) -> V:
                    return V(pos)

                def fragment() -> float4:
                    return float4(1.0)
                """, target: .nucleantUIGraphics, options: GLES2Options(positionMatrices: ["pos"]))
            Issue.record("expected an error")
        } catch let error as PySpirvError {
            #expect(error.message.contains("`pos` is both a vertex attribute (`float4`) and a uniform (`float4x4`)"), "got: \(error)")
            #expect(error.line == 4)
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    /// Kivy sets `color` from the canvas's `Color` and `opacity` from the
    /// widget; KivEnt's meshes have a color of their own beside them.
    @Test("a graphics target's color is the color uniform, times the opacity uniform")
    func graphicsColorUniform() throws {
        let module = """
            class V:
                position: float4
                tint: float4

            def vertex(pos: float2, v_color: float4, color: float4) -> V:
                return V(float4(pos, 0.0, 1.0), tint=v_color * color)

            def fragment(tint: float4) -> float4:
                return tint
            """
        let kivy = try PySpirv.compileGLES2(module, target: .nucleantUIGraphics, options: GLES2Options(colorUniform: "color", opacityUniform: "opacity"))
        #expect(try glslang(kivy) ?? "" == "")
        for line in ["attribute vec4 v_color;", "uniform vec4 color;", "uniform float opacity;",
                     "py_vertex(pos, v_color, color * vec4(1.0, 1.0, 1.0, opacity))"] {
            #expect(kivy.vertex.contains(line), "\(line)\n\(kivy.vertex)")
        }
        #expect(!kivy.vertex.contains("a_color"))
        // Each by itself: another uniform's name, and the attribute's alpha.
        let renamed = try PySpirv.compileGLES2(module, target: .nucleantUIGraphics, options: GLES2Options(colorUniform: "u_tint"))
        #expect(renamed.vertex.contains("uniform vec4 u_tint;"))
        #expect(renamed.vertex.contains("py_vertex(pos, v_color, u_tint)"))
        let faded = try PySpirv.compileGLES2(module, target: .nucleantUIGraphics, options: GLES2Options(opacityUniform: "opacity"))
        #expect(try glslang(faded) ?? "" == "")
        #expect(faded.vertex.contains("attribute vec4 a_color;"))
        #expect(faded.vertex.contains("py_vertex(pos, v_color, a_color * vec4(1.0, 1.0, 1.0, opacity))"))
        // A stage that takes no `color` declares neither.
        let none = try PySpirv.compileGLES2("""
            class V:
                position: float4

            def vertex(pos: float2) -> V:
                return V(float4(pos, 0.0, 1.0))

            def fragment() -> float4:
                return float4(1.0)
            """, target: .nucleantUIGraphics, options: GLES2Options(colorUniform: "color", opacityUniform: "opacity"))
        #expect(!none.vertex.contains("color") && !none.vertex.contains("opacity"))
    }

    @Test("a shader argument called position, texcoord or color is the argument, as in SPIR-V")
    func argumentsNamedAsAttributes() throws {
        let module = """
            class V:
                position: float4
                tint: float4

            def vertex(pos: float2, color: float4, opacity: float) -> V:
                return V(float4(pos, 0.0, 1.0), tint=color * float4(1.0, 1.0, 1.0, opacity))

            def fragment(tint: float4, color: float4, texcoord: float2) -> float4:
                return tint * color + float4(texcoord, 0.0, 0.0)
            """
        let target = ShaderTarget.graphics(.nucleantUI(arguments: [("color", .float4), ("opacity", .float), ("texcoord", .float2)]))
        _ = try PySpirv.compile(module, target: target)
        let shader = try compileES(module, target: target)
        #expect(shader.vertex.contains("uniform vec4 color;"))
        #expect(shader.vertex.contains("py_vertex(pos, color, opacity)"))
        #expect(!shader.vertex.contains("a_color"))
        #expect(shader.fragment.contains("uniform vec4 color;"))
        #expect(shader.fragment.contains("uniform vec2 texcoord;"))
    }

    @Test("a shader's own name that an option takes is renamed")
    func optionNameTaken() throws {
        let shader = try compileES("""
            def v_uv(x: float) -> float:
                return x * 2.0

            def main(uv: float2) -> float4:
                return float4(v_uv(uv.x), 0.0, 0.0, 1.0)
            """)
        #expect(shader.fragment.contains("varying vec2 v_uv;"))
        #expect(shader.fragment.contains("float v_uv_2(float x)"))
    }

    @Test("a compute target is one fragment per pixel, its inputs uniforms")
    func computeInterface() throws {
        let target = ShaderTarget.computeImage(.nucleantUI(samplesContent: true, contentIsTopDown: true, arguments: [("gain", .float), ("tint", .float4)]))
        let shader = try compileES("""
            def main(uv: float2, frag_coord: float2, pixel: int2, time: float, frame: int, mouse: float2, gain: float, tint: float4) -> float4:
                c = layer(uv) * gain + tint
                return c + float4(frag_coord, float(pixel.x + frame), time + mouse.x) * 0.0
            """, target: target)
        for declaration in ["uniform sampler2D u_content;", "uniform vec2 resolution;", "uniform float time;", "uniform int frame;",
                            "uniform vec2 mouse;", "uniform float gain;", "uniform vec4 tint;", "varying vec2 v_uv;"] {
            #expect(shader.fragment.contains(declaration), "\(declaration)")
        }
        // `content-top-down` reads the texture upright.
        #expect(shader.fragment.contains("1.0 - "))
        #expect(shader.fragment.contains("= v_uv * resolution;"))
    }

    @Test("a graphics target writes gl_Position and the varyings")
    func graphicsInterface() throws {
        let target = ShaderTarget.graphics(.nucleantUI(arguments: [("size", .float)]))
        let shader = try compileES("""
            class V:
                position: float4
                shade: float

            def vertex(time: float, size: float) -> V:
                return V(float4(sin(time) * size, 0.0, 0.0, 1.0), 0.5)

            def fragment(shade: float, uv: float2) -> float4:
                return float4(shade, uv, 1.0)
            """, target: target)
        #expect(shader.vertex.contains("gl_Position = t.position;"))
        #expect(shader.vertex.contains("varying float v_shade;"))
        #expect(shader.vertex.contains("uniform float size;"))
        #expect(!shader.vertex.contains("resolution"))
        #expect(shader.fragment.contains("varying float v_shade;"))
        #expect(shader.fragment.contains("gl_FragCoord.xy / resolution"))
    }

    @Test("Texture parameters are sampler2D uniforms, read y-up unless texturesAreTopDown")
    func transitionTextures() throws {
        // A transition between two images, `t` its progress.
        let shader = try compileES("""
            def main(uv: float2, t: float, tex_in: Texture, tex_out: Texture) -> float4:
                return mix(tex_out(uv), tex_in(uv), t)
            """, target: .computeImage(.nucleantUI(samplesContent: false, arguments: [("t", .float)])))
        for declaration in ["uniform float t;", "uniform sampler2D tex_in;", "uniform sampler2D tex_out;"] {
            #expect(shader.fragment.contains(declaration), "\(declaration)")
        }
        #expect(shader.fragment.contains("texture2D(tex_in, uv)"))
        #expect(shader.fragment.contains("texture2D(tex_out, uv)"))
        #expect(!shader.fragment.contains("1.0 - "))
        let topDown = try compileES("""
            def main(uv: float2, t: float, tex_in: Texture, tex_out: Texture) -> float4:
                return mix(tex_out(uv), tex_in(uv), t)
            """, target: .computeImage(.nucleantUI(samplesContent: false, arguments: [("t", .float)], texturesAreTopDown: true)))
        #expect(topDown.fragment.contains("1.0 - "))
    }

    // MARK: The language

    @Test("match, lists, tuples, swaps, module variables, lambdas and list functions")
    func language() throws {
        let shader = try compileES("""
            WEIGHTS = [0.25, 0.5, 0.25]
            count = 0
            scale = lambda x: x * 2.0

            def total(xs: list[float]) -> float:
                s = 0.0
                for i in range(len(xs)):
                    s += xs[i]
                return s

            def split(v: float2) -> tuple[float, float]:
                return v.x, v.y

            def main(uv: float2, time: float) -> float4:
                global count
                count += 1
                a, b = split(uv)
                a, b = b, a
                k = int(time)
                match k:
                    case 0 | 1:
                        a = 0.0
                    case 2:
                        b = 1.0
                    case _:
                        pass
                w = 0.0
                for i in range(3):
                    w += WEIGHTS[i]
                    if i == 1:
                        break
                return float4(a, b, total(WEIGHTS) + w, scale(float(count)))
            """)
        #expect(shader.fragment.contains("if (k == 0 || k == 1) {"))
        #expect(shader.fragment.contains("} else if (k == 2) {"))
        #expect(shader.fragment.contains("for (int i = 0; i < 3; i++)"))
        #expect(shader.fragment.contains("void py_globals()"))
        #expect(shader.fragment.contains("py_globals();"))
        #expect(shader.fragment.contains("float total(float xs[3])"))
    }

    @Test("elif, conditional values, structs by keyword, matrices, helpers")
    func more() throws {
        try compileES("""
            class Light:
                dir: float3
                power: float

            def main(uv: float2, time: float) -> float4:
                l = Light(power=2.0, dir=float3(0.0, 0.0, 1.0))
                m = float3x3(1.0)
                r = float2x2(float3x3(2.0))
                n = m * l.dir
                v = n.z if uv.x > 0.5 else -n.z
                if uv.y < 0.25:
                    v = round(v) + trunc(v)
                elif length(uv * r[0]) > sinh(time):
                    v = tanh(v)
                else:
                    v = abs(int(v)) + min(1, 2, 3) + clamp(v, 0, 1)
                for j in range(8, 0, -2):
                    v += float(j // 3) + float(j % 3) + mod(v, 2.0)
                return float4(v * l.power, outerProduct(uv, uv)[1], 1.0)
            """)
    }

    @Test("Python names GLSL keeps for itself are renamed")
    func reservedNames() throws {
        let shader = try compileES("""
            def sample(input: float2) -> float:
                return input.x

            def main(uv: float2) -> float4:
                output = sample(uv)
                length = 2.0
                texture = float3(length, output, 0.0)
                return float4(texture, 1.0)
            """)
        #expect(shader.fragment.contains("float sample_(vec2 input_)"))
        #expect(!shader.fragment.contains(" output ="))
    }

    @Test("dFdx through GL_OES_standard_derivatives, discard as a statement")
    func derivatives() throws {
        let shader = try compileES("""
            def main(uv: float2) -> float4:
                if uv.x < 0.1:
                    discard()
                return float4(fwidth(uv), dFdx(uv.x), 1.0)
            """)
        #expect(shader.fragment.contains("#extension GL_OES_standard_derivatives : enable"))
        #expect(shader.fragment.contains("discard;"))
    }

    // MARK: What OpenGL ES 2 cannot do

    @Test("what OpenGL ES 2 cannot express is an error at its line")
    func errors() {
        expectESError("def main(uv: float2) -> float4:\n    i = 0\n    while i < 3:\n        i += 1\n    return float4(0.0)\n", "no counter steps by a constant", line: 3)
        expectESError("def main(uv: float2) -> float4:\n    k = int(uv.x) & 3\n    return float4(0.0)\n", "bitwise", line: 2)
        expectESError("def main(uv: float2) -> float4:\n    k = ~int(uv.x)\n    return float4(0.0)\n", "bitwise", line: 2)
        expectESError("def main(uv: float2) -> float4:\n    u = uint(3)\n    return float4(0.0)\n", "unsigned", line: 2)
        expectESError("def main(uv: float2, time: float) -> float4:\n    s = 0.0\n    for i in range(int(time)):\n        s += 1.0\n    return float4(s)\n", "constant bounds", line: 3)
        expectESError("def main(uv: float2) -> float4:\n    for i in range(3):\n        i = 2\n    return float4(0.0)\n", "counter", line: 3)
        expectESError("def main(uv: float2) -> float4:\n    m = float2x3(1.0)\n    return float4(0.0)\n", "square", line: 2)
        expectESError("def main(uv: float2) -> float4:\n    return float4(float(isnan(uv.x)))\n", "isnan", line: 2)
        expectESError("pair = lambda x: [x, x]\n\ndef main(uv: float2) -> float4:\n    return float4(pair(uv.x)[0])\n", "functions cannot return arrays", line: 1)
    }

    /// GLSL ES 1.00 promises only indices made of constants and `for` loop
    /// indices, so one computed at run time is such a loop over the elements.
    @Test("an index computed at run time is a loop over the elements")
    func runTimeIndex() throws {
        let shader = try PySpirv.compileGLES2("""
            WEIGHTS = [0.25, 0.5, 0.25]

            class Lamp:
                at: float2
                power: float

            def main(uv: float2, time: float) -> float4:
                xs = [1.0, 2.0, 3.0, 4.0]
                k = int(uv.x * 4.0)
                a = xs[k]
                xs[k] = a + 1.0
                xs[k] += WEIGHTS[k % 3]
                c = float3(uv, 0.5)
                c[k % 3] = xs[(k + 1) % 4]
                m = float3x3(1.0)
                column = m[k % 3]
                m[k % 3][(k + 1) % 3] = 2.0
                lamps = [Lamp(float2(0.0), 1.0), Lamp(float2(1.0), 2.0)]
                lamps[k % 2].power = time
                lamps[k % 2].at[k % 2] = 0.25
                lamp = lamps[(k + 1) % 2]
                for n in range(4):
                    xs[n] += xs[(n + k) % 4]
                return float4(c[k % 3] + column.x + m[1][2], xs[0] + float4(uv, uv)[k], lamp.power, lamp.at.x)
            """, target: .nucleant)
        #expect(try glslang(shader, appendixA: true) ?? "" == "", "\(shader.fragment)")
        for line in ["for (int i = 0; i < 4; i++) {", "if (i == t) {", "t_2 = xs[i];", "xs[i_2] = a + 1.0;",
                     "m[i_8][i_9] = 2.0;", "lamps[i_11].power = time;", "lamps[i_12].at[i_13] = 0.25;"] {
            #expect(shader.fragment.contains(line), "\(line)\n\(shader.fragment)")
        }
        // A constant and a loop's own index are written as they are.
        let direct = try PySpirv.compileGLES2("""
            def main(uv: float2) -> float4:
                xs = [uv.x, uv.y, 0.5]
                s = xs[2]
                for i in range(2):
                    s += xs[i] + xs[i + 1]
                return float4(s)
            """, target: .nucleant)
        #expect(try glslang(direct, appendixA: true) ?? "" == "")
        #expect(direct.fragment.contains("xs[i] + xs[i + 1]"))
        #expect(!direct.fragment.contains("if (i"))
    }

    /// `QUAD[vertex_index % 6]`, as the standard library's `quad_corner` has
    /// it, with the index the compiler tells a vertex stage to take instead.
    @Test("a vertex stage finds its corner in a list by an index it takes as an attribute")
    func cornerFromAnAttribute() throws {
        let quad = """
            from pyspirv import *

            QUAD = [float2(-1.0, -1.0), float2(1.0, -1.0), float2(-1.0, 1.0),
                    float2(-1.0, 1.0), float2(1.0, -1.0), float2(1.0, 1.0)]

            def quad_corner(vertex_index: int) -> float2:
                return QUAD[vertex_index % 6]
            """
        let module = """
            from quad import quad_corner

            class Corner:
                position: float4
                tint: float4

            def vertex(corner: float, center: float2, size: float2, v_color: float4) -> Corner:
                return Corner(float4(center + quad_corner(int(corner)) * size, 0.0, 1.0), tint=v_color)

            def fragment(tint: float4) -> float4:
                return tint
            """
        let shader = try PySpirv.compileGLES2(module, target: .nucleantUIGraphics, modules: ["quad": quad])
        #expect(try glslang(shader, appendixA: true) ?? "" == "", "\(shader.vertex)")
        #expect(shader.vertex.contains("attribute float corner;"))
        #expect(shader.vertex.contains("for (int i = 0; i < 6; i++) {"))
        // The same module is Vulkan's, where the host feeds the same attributes.
        let spirv = try PySpirv.compile(module, target: .nucleantUIGraphics, modules: ["quad": quad])
        #expect(spirv.vertexAttributes.map(\.name) == ["corner", "center", "size", "v_color"])
    }

    /// The for loop's own index counts; the variable steps beside it, so it
    /// holds what Python says after the loop.
    @Test("a loop's counter read after the loop")
    func counterAfterLoop() throws {
        let shader = try compileES("def main(uv: float2) -> float4:\n    for i in range(3):\n        pass\n    return float4(float(i))\n")
        #expect(shader.fragment.contains("for (int i_2 = 0; i_2 < 3; i_2++) {"), "\(shader.fragment)")
        #expect(shader.fragment.contains("i = i_2 + 1;"))
    }

    @Test("target inputs OpenGL ES 2 has no counterpart for")
    func unsupportedInputs() {
        expectESError("def main(uv: float2, mins: FloatArray) -> float4:\n    return float4(0.0)\n",
                      target: .computeImage(.nucleantUI(samplesContent: false, arguments: [("mins", .floatArray)])),
                      "array argument `mins`", line: 1)
        expectESError("""
            class V:
                position: float4

            def vertex(vertex_index: int) -> V:
                return V(float4(0.0))

            def fragment() -> float4:
                return float4(1.0)
            """, target: .nucleantUIGraphics, "vertex index", line: 4)
        expectESError("""
            class Step:
                level: float

            def main(uv: float2, step: Step) -> float4:
                return float4(step.level)
            """, target: .nucleantUI, "storage buffer", line: 4)
        expectESError("""
            class Step:
                level: float

            def main(uv: float2, steps: list[Step]) -> float4:
                return float4(steps[0].level)
            """, target: .nucleantUI, "which OpenGL ES 2 does not have", line: 4)
    }

    // MARK: A list input in the vertex stage

    /// The vertex stage of the tests below, around what it does with `rects`.
    private static func rects(fields: String = "size: float2\n    tint: float4", parameters: String = "corner: float2, instance_index: int, rects: list[Rect]",
                              _ body: String, fragment: String = "def fragment(color: float4) -> float4:\n    return color") -> String {
        """
        class Rect:
            center: float2
            \(fields)

        class Corner:
            position: float4
            color: float4

        def pick(rects: list[Rect], i: int) -> Rect:
            return rects[i]

        def vertex(\(parameters)) -> Corner:
            \(body)

        \(fragment)
        """
    }

    /// A list input is a storage buffer. What the vertex stage reads of it
    /// for the instance it draws is what vertex attributes hold in OpenGL ES 2.
    @Test("a list input the vertex stage reads at instance_index is a vertex attribute for each field")
    func listInputAtInstance() throws {
        let source = Self.rects("""
            rect = rects[instance_index]
                return Corner(float4(rect.center + corner * rects[instance_index].size, 0.0, 1.0), color=rect.tint)
            """)
        let shader = try PySpirv.compileGLES2(source, target: .nucleantUIGraphics, options: GLES2Options(positionMatrices: ["projection_mat", "modelview_mat"]))
        #expect(try glslang(shader, appendixA: true) ?? "" == "")
        for line in ["attribute vec2 corner;", "attribute vec2 center;", "attribute vec2 size;", "attribute vec4 tint;",
                     "Corner py_vertex(vec2 corner, Rect rects) {", "t = py_vertex(corner, Rect(center, size, tint));"] {
            #expect(shader.vertex.contains(line), "\(line)\n\(shader.vertex)")
        }
        // No buffer, and no instance index: the app feeds the attributes.
        #expect(!shader.vertex.contains("instance_index"), "\(shader.vertex)")
        #expect(!shader.vertex.contains("uniform Rect"), "\(shader.vertex)")
        // The same module is the storage buffer in SPIR-V.
        let spirv = try PySpirv.compile(source, target: .nucleantUIGraphics)
        #expect(spirv.classInputs.map(\.isList) == [true])
        #expect(spirv.vertexAttributes.map(\.name) == ["corner"])
    }

    @Test("the fields keep their names beside the varyings, parameters and other lists")
    func listInputNames() throws {
        let shader = try PySpirv.compileGLES2("""
            class Rect:
                center: float2
                v_color: float4

            class Disc:
                at: float2
                radius: float

            class Corner:
                position: float4
                color: float4

            def vertex(center: float2, instance_index: int, rects: list[Rect], discs: list[Disc], more: list[Rect]) -> Corner:
                spot = center + rects[instance_index].center + more[instance_index].center + discs[instance_index].at * discs[instance_index].radius
                return Corner(float4(spot, 0.0, 1.0), color=rects[instance_index].v_color)

            def fragment(color: float4) -> float4:
                return color
            """, target: .nucleantUIGraphics, options: GLES2Options(attributes: ["center": .float2]))
        #expect(try glslang(shader, appendixA: true) ?? "" == "")
        // One attribute of a name: the parameter `center` and the field are the same one.
        #expect(shader.vertex.components(separatedBy: "attribute vec2 center;").count == 2, "\(shader.vertex)")
        for line in ["attribute vec4 v_color;", "attribute vec2 at;", "attribute float radius;", "varying vec4 v_color_2;",
                     "t = py_vertex(center, Rect(center, v_color), Disc(at, radius), Rect(center, v_color));"] {
            #expect(shader.vertex.contains(line), "\(line)\n\(shader.vertex)")
        }
        #expect(shader.fragment.contains("gl_FragColor = py_fragment(v_color_2);"), "\(shader.fragment)")
    }

    @Test("every other use of a list input, and of instance_index, is an error at its line", arguments: [
        ("rect = rects[instance_index + 1]\n    return Corner(float4(rect.center, 0.0, 1.0), color=rect.tint)", "only as `rects[instance_index]`", 14),
        ("rect = rects[0]\n    return Corner(float4(rect.center, 0.0, 1.0), color=rect.tint)", "only as `rects[instance_index]`", 14),
        ("rect = rects[instance_index]\n    return Corner(float4(rect.center, 0.0, 1.0), color=rect.tint * float(len(rects)))", "no storage buffer to read a `list[Rect]` from", 15),
        // Handed to a function, which reads it where it is.
        ("rect = pick(rects, 2)\n    return Corner(float4(rect.center, 0.0, 1.0), color=rect.tint)", "only `vertex` reads one", 11),
        ("rect = rects[instance_index]\n    return Corner(float4(rect.center, 0.0, 1.0), color=rect.tint * float(instance_index))", "OpenGL ES 2 has no instance index: `instance_index` only chooses the instance's element of a list input here, `rects[instance_index]`", 15),
        // Assigned, it is no longer the instance's.
        ("instance_index = 2\n    rect = rects[instance_index]\n    return Corner(float4(rect.center, 0.0, 1.0), color=rect.tint)", "only as `rects[instance_index]`", 15),
    ])
    func listInputOtherUses(_ use: (String, String, Int)) {
        expectESError(Self.rects(use.0), target: .nucleantUIGraphics, use.1, line: use.2)
    }

    @Test("a list input that cannot be vertex attributes says why")
    func listInputRefused() {
        let body = "rect = rects[instance_index]\n    return Corner(float4(rect.center, 0.0, 1.0), color=float4(1.0))"
        expectESError(Self.rects(fields: "flags: uint", body), target: .nucleantUIGraphics,
                      "the field `flags` of `Rect` is a `uint`: in OpenGL ES 2 each field of the list input `rects` is a vertex attribute", line: 12)
        expectESError(Self.rects(fields: "turn: float2x2", body), target: .nucleantUIGraphics, "the field `turn` of `Rect` is a `float2x2`", line: 12)
        expectESError(Self.rects(fields: "texture: float4", body), target: .nucleantUIGraphics,
                      "the field `texture` of `Rect` is a vertex attribute in OpenGL ES 2, and not a name a GLSL ES 1.00 shader can declare", line: 12)
        // The fragment stage has no instance to read.
        expectESError(Self.rects(parameters: "corner: float2", "return Corner(float4(corner, 0.0, 1.0), color=float4(1.0))",
                                 fragment: "def fragment(color: float4, rects: list[Rect]) -> float4:\n    return color * rects[0].tint"),
                      target: .nucleantUIGraphics, "`vertex` can read the element of the instance it draws and pass on what `fragment` needs", line: 16)
        // Without a list input, the instance index is what it was.
        expectESError(Self.rects(parameters: "corner: float2, instance_index: int", "return Corner(float4(corner * float(instance_index), 0.0, 1.0), color=float4(1.0))"),
                      target: .nucleantUIGraphics, "no instancing", line: 13)
    }
}

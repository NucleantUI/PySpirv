//
//  PySpirvBuildPlugin.swift
//  PySpirvBuildPlugin
//
//  Build tool plugin: compiles every section of the package's
//  `pyspirv.toml` (to SPIR-V, or to OpenGL ES 2 with `format = "gles2"`) as
//  part of the build, with `pyspirvc`. Each
//  output lands in the plugin's work folder under the file name of the
//  section's `output` (for gles2 without `single-file`, a `.vert` and a
//  `.frag` named after it), and is rebuilt when the source, a module it may
//  import, or the config changes.
//

import Foundation
import PackagePlugin

@main
struct PySpirvBuild: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) async throws -> [Command] {
        let root = context.package.directoryURL
        let configFile = root.appendingPathComponent(PySpirvToml.fileName)
        guard FileManager.default.fileExists(atPath: configFile.path) else {
            Diagnostics.warning("PySpirv: no \(PySpirvToml.fileName) at the root of package `\(context.package.displayName)`; nothing to compile")
            return []
        }
        let config = try PySpirvToml(contentsOf: configFile)
        let compiler = try context.tool(named: "pyspirvc").url
        return config.sections.map { section in
            let output = context.pluginWorkDirectoryURL.appendingPathComponent((section.output as NSString).lastPathComponent)
            return .buildCommand(
                displayName: "PySpirv \(section.name): \(section.source)",
                executable: compiler,
                arguments: config.compilerArguments(for: section, root: root, output: output),
                inputFiles: config.inputFiles(for: section, root: root, configFile: configFile),
                outputFiles: section.outputs.map { context.pluginWorkDirectoryURL.appendingPathComponent(($0 as NSString).lastPathComponent) }
            )
        }
    }
}

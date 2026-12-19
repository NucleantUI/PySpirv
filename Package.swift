// swift-tools-version: 6.1

import PackageDescription

let package = Package(
    name: "PySpirv",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .library(
            name: "PySpirv",
            targets: ["PySpirv"]
        ),
        .library(
            name: "Spirv2PySpirv",
            targets: ["Spirv2PySpirv"]
        ),
        .library(
            name: "Spirv2GLSL",
            targets: ["Spirv2GLSL"]
        ),
        .executable(
            name: "pyspirvc",
            targets: ["pyspirvc"]
        ),
        .executable(
            name: "spirv2py",
            targets: ["spirv2py"]
        ),
        .executable(
            name: "spirv2glslc",
            targets: ["spirv2glslc"]
        ),
        // Compile the shaders a package's pyspirv.toml lists: on every build...
        .plugin(
            name: "PySpirvBuildPlugin",
            targets: ["PySpirvBuildPlugin"]
        ),
        // ...or on demand, `swift package pyspirv-compile`.
        .plugin(
            name: "PySpirvCommandPlugin",
            targets: ["PySpirvCommandPlugin"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/Py-Swift/PySwiftAST.git", .upToNextMinor(from: "0.0.1")),
        .package(url: "https://github.com/NucleantUI/SpirvCore.git", .upToNextMinor(from: "0.0.1")),
        .package(url: "https://github.com/NucleantUI/SpirvTools.git", .upToNextMinor(from: "0.0.1")),
    ],
    targets: [
        .target(
            name: "PySpirv",
            dependencies: [
                .product(name: "SpirvCore", package: "SpirvCore"),
                .product(name: "PySwiftAST", package: "PySwiftAST"),
                // OpenGL ES 2 output: the SPIR-V written as GLSL ES 1.00.
                "Spirv2GLSL",
            ]
        ),
        // SPIR-V (a fragment stage) back to PySpirv source.
        .target(
            name: "Spirv2PySpirv",
            dependencies: [
                .product(name: "SpirvCore", package: "SpirvCore"),
                "PySpirv",
            ]
        ),
        // SPIR-V (a vertex or fragment stage, from any compiler) to GLSL ES 1.00.
        .target(
            name: "Spirv2GLSL",
            dependencies: [
                .product(name: "SpirvCore", package: "SpirvCore"),
            ]
        ),
        // SpirvTools for --optimize (pyspirv.toml's `optimize`).
        .executableTarget(
            name: "pyspirvc",
            dependencies: [
                "PySpirv",
                .product(name: "SpirvTools", package: "SpirvTools"),
            ]
        ),
        .executableTarget(
            name: "spirv2py",
            dependencies: ["Spirv2PySpirv"]
        ),
        .executableTarget(
            name: "spirv2glslc",
            dependencies: ["Spirv2GLSL"]
        ),
        // pyspirv.toml; its one file is also linked into both plugins.
        .target(name: "PySpirvConfig"),
        .plugin(
            name: "PySpirvBuildPlugin",
            capability: .buildTool(),
            dependencies: ["pyspirvc"]
        ),
        .plugin(
            name: "PySpirvCommandPlugin",
            capability: .command(
                intent: .custom(verb: "pyspirv-compile", description: "Compile the shaders in pyspirv.toml to SPIR-V or OpenGL ES 2"),
                permissions: [.writeToPackageDirectory(reason: "Writes each section's compiled shader to its `output` path")]
            ),
            dependencies: ["pyspirvc"]
        ),
        .testTarget(
            name: "PySpirvTests",
            dependencies: ["PySpirv", "PySpirvConfig"]
        ),
        .testTarget(
            name: "Spirv2PySpirvTests",
            dependencies: ["Spirv2PySpirv", "PySpirv"]
        ),
        .testTarget(
            name: "Spirv2GLSLTests",
            dependencies: ["Spirv2GLSL", "PySpirv"]
        ),
    ],
    swiftLanguageModes: [.v6]
)

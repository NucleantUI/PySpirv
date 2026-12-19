// swift-tools-version: 6.1

import PackageDescription

// Built with the wasm Swift SDK (see scripts/build_wasm.py) into a WASI reactor
// module the docs' WebGPU preview loads in the browser.
let package = Package(
    name: "PySpirvWasm",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .executable(
            name: "PySpirvWasm",
            targets: ["PySpirvWasm"]
        ),
    ],
    dependencies: [
        .package(path: ".."),
    ],
    targets: [
        .executableTarget(
            name: "PySpirvWasm",
            dependencies: [
                .product(name: "PySpirv", package: "PySpirv"),
                .product(name: "Spirv2PySpirv", package: "PySpirv"),
                "ICUDataStub",
            ]
        ),
        .target(name: "ICUDataStub"),
    ],
    swiftLanguageModes: [.v6]
)

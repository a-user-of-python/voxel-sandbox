// swift-tools-version:5.9
import PackageDescription

// VoxelCore is the platform-independent simulation core (materials, voxel
// world, physics, thermal/chemistry, saves). VoxelRender is the Metal
// render core (pipelines, scene state, camera math, shaders). Both are
// compiled two ways:
//   * as this SPM package, so `swift test` can exercise them on the CI
//     host — including OFFSCREEN METAL RENDERING tests, added in v1.2
//     after two releases shipped an inside-out world that math-only
//     tests could not catch;
//   * directly into the iOS app target (the Xcode project lists the
//     same source files), so the app and the tests always run
//     identical code.
let package = Package(
    name: "VoxelSandbox",
    platforms: [.macOS(.v13), .iOS(.v17)],
    products: [
        .library(name: "VoxelCore", targets: ["VoxelCore"]),
        .library(name: "VoxelRender", targets: ["VoxelRender"]),
    ],
    targets: [
        .target(name: "VoxelCore", path: "Sources/VoxelCore"),
        .target(name: "VoxelRender", dependencies: ["VoxelCore"], path: "Sources/VoxelRender"),
        .testTarget(name: "VoxelCoreTests", dependencies: ["VoxelCore"], path: "Tests/VoxelCoreTests"),
        .testTarget(name: "VoxelRenderTests", dependencies: ["VoxelCore", "VoxelRender"], path: "Tests/VoxelRenderTests"),
    ]
)

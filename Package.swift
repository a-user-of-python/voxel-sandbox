// swift-tools-version:5.9
import PackageDescription

// VoxelCore is the platform-independent simulation core (materials, voxel
// world, physics, thermal/chemistry, saves). It is compiled two ways:
//   * as this SPM library, so `swift test` can exercise it on any host;
//   * directly into the iOS app target (the Xcode project lists the same
//     source files), so the app and the tests always run identical code.
let package = Package(
    name: "VoxelSandbox",
    platforms: [.macOS(.v13), .iOS(.v17)],
    products: [
        .library(name: "VoxelCore", targets: ["VoxelCore"]),
    ],
    targets: [
        .target(name: "VoxelCore", path: "Sources/VoxelCore"),
        .testTarget(name: "VoxelCoreTests", dependencies: ["VoxelCore"], path: "Tests/VoxelCoreTests"),
    ]
)

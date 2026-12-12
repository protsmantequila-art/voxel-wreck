// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "VoxelCore",
    products: [
        .library(name: "VoxelCore", targets: ["VoxelCore"])
    ],
    targets: [
        .target(name: "VoxelCore"),
        .executableTarget(name: "voxel-report", dependencies: ["VoxelCore"]),
        .testTarget(name: "VoxelCoreTests", dependencies: ["VoxelCore"])
    ]
)

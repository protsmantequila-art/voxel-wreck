// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "VoxelCore",
    products: [
        .library(name: "VoxelCore", targets: ["VoxelCore"]),
        .executable(name: "voxel-report", targets: ["VoxelReport"])
    ],
    targets: [
        .target(name: "VoxelCore"),
        .executableTarget(name: "VoxelReport", dependencies: ["VoxelCore"]),
        .testTarget(name: "VoxelCoreTests", dependencies: ["VoxelCore"])
    ]
)

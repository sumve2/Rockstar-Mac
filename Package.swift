// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PocketPod",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(
            name: "PocketPod",
            targets: ["PocketPod"]
        )
    ],
    targets: [
        .executableTarget(
            name: "PocketPod",
            path: "Sources/PocketPod"
        )
    ]
)

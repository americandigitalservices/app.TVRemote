// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DansTVRemote",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "DansTVRemote", targets: ["DansTVRemote"])
    ],
    targets: [
        .executableTarget(
            name: "DansTVRemote",
            path: "Sources/DansTVRemote"
        )
    ]
)

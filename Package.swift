// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AppleTVRemote",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "AppleTVRemote", targets: ["AppleTVRemote"])
    ],
    targets: [
        .executableTarget(
            name: "AppleTVRemote",
            path: "Sources/AppleTVRemote"
        )
    ]
)

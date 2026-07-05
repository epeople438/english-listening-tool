// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EnglishToolMacApp",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "EnglishToolMacApp", targets: ["EnglishToolMacApp"])
    ],
    targets: [
        .executableTarget(
            name: "EnglishToolMacApp",
            path: "Sources/EnglishToolMacApp"
        )
    ]
)

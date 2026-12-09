// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SmartHomeCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "SmartHomeCore", targets: ["SmartHomeCore"])],
    targets: [
        .target(name: "SmartHomeCore", path: "SmartHome/Core"),
        .testTarget(name: "SmartHomeCoreTests", dependencies: ["SmartHomeCore"], path: "Tests")
    ]
)

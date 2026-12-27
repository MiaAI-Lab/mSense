// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "Harbor", platforms: [.macOS(.v26)], targets: [
    .executableTarget(name: "Harbor"),
    .testTarget(name: "HarborTests", dependencies: ["Harbor"])
], swiftLanguageModes: [.v5])

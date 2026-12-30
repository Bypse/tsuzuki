// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SourceKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "SourceKit", targets: ["SourceKit"])],
    targets: [
        .target(name: "SourceKit"),
        .testTarget(name: "SourceKitTests", dependencies: ["SourceKit"]),
    ]
)

// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LibraryKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "LibraryKit", targets: ["LibraryKit"])],
    dependencies: [
        .package(path: "../SourceKit"),
        .package(url: "https://github.com/groue/GRDB.swift", exact: "7.12.1"),
    ],
    targets: [
        .target(name: "LibraryKit", dependencies: ["SourceKit", .product(name: "GRDB", package: "GRDB.swift")]),
        .testTarget(name: "LibraryKitTests", dependencies: ["LibraryKit"]),
    ]
)

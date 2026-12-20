// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LocalFinanceApp",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "LocalFinanceApp", targets: ["LocalFinanceApp"])],
    dependencies: [.package(url: "https://github.com/sqlcipher/GRDB.swift.git", exact: "7.12.1")],
    targets: [
        .executableTarget(
            name: "LocalFinanceApp",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")],
            path: "Sources",
            exclude: ["Assets.xcassets"],
            resources: [.copy("Shepherd.png"), .process("Artwork")]
        ),
        .testTarget(name: "LocalFinanceAppTests", dependencies: ["LocalFinanceApp"], path: "Tests")
    ]
)

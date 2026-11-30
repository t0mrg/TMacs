// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TMacsCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "TMacsCore", targets: ["TMacsCore"]),
        .library(name: "TMacsUI", targets: ["TMacsUI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.2.0"),
    ],
    targets: [
        .target(
            name: "TMacsCore",
            dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")]
        ),
        .target(
            name: "TMacsUI",
            dependencies: ["TMacsCore", .product(name: "SwiftTerm", package: "SwiftTerm")]
        ),
        .testTarget(name: "TMacsCoreTests", dependencies: ["TMacsCore"]),
        .testTarget(name: "TMacsUITests", dependencies: ["TMacsUI", "TMacsCore"]),
    ]
)

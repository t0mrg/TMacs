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
        // GitHub-flavoured Markdown to HTML (the C library behind swift-markdown), for the remote file preview.
        .package(url: "https://github.com/apple/swift-cmark.git", from: "0.7.0"),
        // Syntax highlighting (highlight.js through JavaScriptCore) for the remote file viewer.
        .package(url: "https://github.com/raspu/Highlightr.git", from: "2.2.1"),
    ],
    targets: [
        .target(
            name: "TMacsCore",
            dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")]
        ),
        .target(
            name: "TMacsUI",
            dependencies: [
                "TMacsCore",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
                .product(name: "cmark-gfm", package: "swift-cmark"),
                .product(name: "cmark-gfm-extensions", package: "swift-cmark"),
                .product(name: "Highlightr", package: "Highlightr"),
            ]
        ),
        .testTarget(name: "TMacsCoreTests", dependencies: ["TMacsCore"]),
        .testTarget(name: "TMacsUITests", dependencies: ["TMacsUI", "TMacsCore"]),
    ]
)

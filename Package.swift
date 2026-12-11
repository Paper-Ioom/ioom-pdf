// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "IoomPDF",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "IoomPDF", targets: ["IoomPDF"]),
        .executable(name: "ioom-pdf", targets: ["IoomPDFCLI"])
    ],
    targets: [
        .target(name: "IoomPDF"),
        .executableTarget(name: "IoomPDFCLI", dependencies: ["IoomPDF"]),
        .testTarget(name: "IoomPDFTests", dependencies: ["IoomPDF"])
    ]
)

// swift-tools-version: 6.0
// PrintDeck for current iPhones and iPads (iOS 17+), built on Linux with xtool (see README.md).
import PackageDescription

let package = Package(
    name: "PrintDeck",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        // xtool builds the app from the package's single library product.
        .library(name: "PrintDeck", targets: ["PrintDeck"]),
        // A command-line check of the printer code, for Linux and macOS.
        .executable(name: "pdcli", targets: ["pdcli"]),
    ],
    targets: [
        // The Design page's geometry: shapes, library parts and CSG, in C, shared with the iPad app
        // (copied from legacy/Sources/Design; keep them in step).
        .target(name: "PDGeometry", cSettings: [.unsafeFlags(["-O2"])]),
        // Printer communication and models: no UI, builds and tests on Linux.
        // Always optimised: the G-code parser is ~8x faster, which matters for 100 MB+ files even in debug builds.
        .target(name: "PrintDeckCore", dependencies: ["PDGeometry"], swiftSettings: [.unsafeFlags(["-O"])]),
        // The SwiftUI app (iOS). Its files are wrapped in `#if canImport(SwiftUI)` so the package still builds on Linux.
        // HandyModels: calibration and test prints for the Design page's Models… (from legacy/Resources).
        .target(name: "PrintDeck", dependencies: ["PrintDeckCore"], resources: [.copy("HandyModels")]),
        .executableTarget(name: "pdcli", dependencies: ["PrintDeckCore"]),
        .testTarget(
            name: "PrintDeckCoreTests",
            dependencies: ["PrintDeckCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)

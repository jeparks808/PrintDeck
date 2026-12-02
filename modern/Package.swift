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
        // The slicing engine: Ultimaker CuraEngine 15.04.6 (AGPL-3.0) with PrintDeck's patch, built into the app as a
        // library (iOS apps can't run helper programs); include/PDCura.h is its entry point.
        .target(
            name: "CuraEngine",
            exclude: ["LICENSE", "README.md", "libs/DO_NOT_CHANGE_THESE", "libs/clipper/License.txt", "libs/clipper/README"],
            cxxSettings: [
                .headerSearchPath("libs"),
                .define("VERSION", to: "\"15.04.6-printdeck\""),
                .unsafeFlags(["-O2", "-w"]),
            ]
        ),
        // Printer communication and models: no UI, builds and tests on Linux.
        // Always optimised: the G-code parser is ~8x faster, which matters for 100 MB+ files even in debug builds.
        .target(name: "PrintDeckCore", dependencies: ["PDGeometry", "CuraEngine"], swiftSettings: [.unsafeFlags(["-O"])]),
        // The SwiftUI app (iOS). Its files are wrapped in `#if canImport(SwiftUI)` so the package still builds on Linux.
        // HandyModels: calibration and test prints for the Design page's Models… (from legacy/Resources).
        // StockProfiles.plist: ElegooSlicer's Centauri Carbon printer / process / filament profiles for Slice.
        // Imported: the builder's own ElegooSlicer / OrcaSlicer presets, when made (see Imported/README.md).
        .target(name: "PrintDeck", dependencies: ["PrintDeckCore"], resources: [.copy("HandyModels"), .copy("StockProfiles.plist"), .copy("Imported")]),
        .executableTarget(name: "pdcli", dependencies: ["PrintDeckCore"]),
        .testTarget(
            name: "PrintDeckCoreTests",
            dependencies: ["PrintDeckCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)

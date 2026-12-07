// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Ticker",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Ticker", targets: ["Ticker"])
    ],
    targets: [
        .executableTarget(
            name: "Ticker",
            path: "Sources/Ticker",
            swiftSettings: [
                .swiftLanguageMode(.v5),
                .enableExperimentalFeature("Extern"),
                // Direct metadata accessors take less space than SwiftUI's nested mangled type names here.
                .unsafeFlags([
                    "-wmo", "-Osize",
                    // Reduce repeated SwiftUI code in the signed executable.
                    "-Xfrontend", "-sil-inline-caller-benefit-reduction-factor", "-Xfrontend", "4",
                    "-Xfrontend", "-disable-concrete-type-metadata-mangled-name-accessors",
                    "-Xfrontend", "-disable-reflection-names",
                    "-Xfrontend", "-disable-preallocated-instantiation-caches",
                    "-Xfrontend", "-conditional-runtime-records"
                ], .when(configuration: .release))
            ],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation"),
                .unsafeFlags([
                    "-Xlinker", "-dead_strip",
                    "-Xlinker", "-dead_strip_dylibs",
                    "-Xlinker", "-no_exported_symbols",
                    "-Xlinker", "-no_function_starts",
                    "-Xlinker", "-merge_zero_fill_sections",
                    "-Xlinker", "-mllvm", "-Xlinker", "-enable-merge-functions",
                    "-Xlinker", "-mllvm", "-Xlinker", "-mergefunc-use-aliases",
                    "-Xlinker", "-mllvm", "-Xlinker", "-enable-machine-outliner=always",
                    "-Xlinker", "-mllvm", "-Xlinker", "-machine-outliner-reruns=3"
                ], .when(configuration: .release))
            ]
        )
    ]
)

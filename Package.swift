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
                .unsafeFlags([
                    "-wmo", "-Osize",
                    // Reduce repeated SwiftUI code in the signed executable.
                    "-Xfrontend", "-sil-inline-caller-benefit-reduction-factor", "-Xfrontend", "6",
                    "-Xfrontend", "-disable-reflection-names",
                    "-Xfrontend", "-disable-preallocated-instantiation-caches",
                    // Keep shared helpers small before the IR outliner and full LTO.
                    "-Xfrontend", "-enable-single-module-llvm-emission",
                    "-Xllvm", "-inline-threshold=0",
                    "-Xllvm", "-inlinehint-threshold=0",
                    "-Xllvm", "-ir-outliner",
                    "-Xllvm", "-enable-linkonceodr-ir-outlining"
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
                    "-Xlinker", "-mllvm", "-Xlinker", "-inline-threshold=0",
                    "-Xlinker", "-mllvm", "-Xlinker", "-enable-merge-functions",
                    "-Xlinker", "-mllvm", "-Xlinker", "-mergefunc-use-aliases",
                    "-Xlinker", "-mllvm", "-Xlinker", "-enable-machine-outliner=always",
                    "-Xlinker", "-mllvm", "-Xlinker", "-machine-outliner-reruns=3",
                    // Share repeated ARM64 function frame sequences across the release image.
                    "-Xlinker", "-mllvm", "-Xlinker", "-enable-shrink-wrap=false",
                    "-Xlinker", "-mllvm", "-Xlinker", "-homogeneous-prolog-epilog"
                ], .when(configuration: .release))
            ]
        )
    ]
)

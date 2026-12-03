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
                .unsafeFlags(["-wmo", "-Osize", "-Xfrontend", "-disable-concrete-type-metadata-mangled-name-accessors"], .when(configuration: .release))
            ],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation"),
                .unsafeFlags(["-Xlinker", "-dead_strip", "-Xlinker", "-no_exported_symbols"], .when(configuration: .release))
            ]
        )
    ]
)

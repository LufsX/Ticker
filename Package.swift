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
                .unsafeFlags(["-wmo", "-Osize"], .when(configuration: .release))
            ],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation"),
                .unsafeFlags(["-Xlinker", "-dead_strip", "-Xlinker", "-no_exported_symbols"], .when(configuration: .release))
            ]
        )
    ]
)

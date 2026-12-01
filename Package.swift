// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Ticker",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Ticker", targets: ["Ticker"])
    ],
    targets: [
        .target(name: "TickerHardware", linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]),
        .executableTarget(
            name: "Ticker",
            dependencies: ["TickerHardware"],
            path: "Sources/Ticker",
            swiftSettings: [
                .swiftLanguageMode(.v5),
                .unsafeFlags(["-wmo"], .when(configuration: .release))
            ]
        )
    ]
)

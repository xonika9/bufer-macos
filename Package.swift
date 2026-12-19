// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "Bufer",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .library(name: "BuferCore", targets: ["BuferCore"]),
        .executable(name: "Bufer", targets: ["Bufer"])
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.9.4")
    ],
    targets: [
        .target(
            name: "BuferCore",
            path: "Sources/BuferCore",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "Bufer",
            dependencies: [
                "BuferCore",
                .product(name: "Sparkle", package: "Sparkle")
            ],
            path: "Sources/Bufer",
            exclude: ["Resources"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-rpath",
                    "-Xlinker", "@executable_path/../Frameworks"
                ])
            ]
        ),
        .testTarget(
            name: "BuferTests",
            dependencies: ["BuferCore", "Bufer"],
            path: "Tests/BuferTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)

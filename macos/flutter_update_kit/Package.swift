// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "flutter_update_kit",
    platforms: [.macOS(.v12)],
    products: [.library(name: "flutter-update-kit", targets: ["flutter_update_kit"])],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework"),
        .package(url: "https://github.com/sparkle-project/Sparkle.git", exact: "2.11.0")
    ],
    targets: [
        .target(name: "flutter_update_kit", dependencies: [
            .product(name: "FlutterFramework", package: "FlutterFramework"),
            .product(name: "Sparkle", package: "Sparkle")
        ])
    ]
)

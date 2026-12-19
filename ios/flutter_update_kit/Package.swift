// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "flutter_update_kit",
    platforms: [.iOS(.v15)],
    products: [.library(name: "flutter-update-kit", targets: ["flutter_update_kit"])],
    dependencies: [.package(name: "FlutterFramework", path: "../FlutterFramework")],
    targets: [.target(name: "flutter_update_kit", dependencies: [
        .product(name: "FlutterFramework", package: "FlutterFramework")
    ])]
)

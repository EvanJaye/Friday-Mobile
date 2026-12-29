// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FridayCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "FridayCore", targets: ["FridayCore"])],
    targets: [
        .target(name: "FridayCore"),
        .testTarget(name: "FridayCoreTests", dependencies: ["FridayCore"],
                    resources: [.copy("e2ee-vectors.json")])
    ]
)

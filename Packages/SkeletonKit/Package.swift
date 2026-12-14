// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SkeletonKit",
    platforms: [.iOS(.v15)],
    products: [.library(name: "SkeletonKit", targets: ["SkeletonKit"])],
    targets: [
        .target(name: "SkeletonKit"),
        .testTarget(name: "SkeletonKitTests", dependencies: ["SkeletonKit"])
    ]
)

// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TabStripKit",
    platforms: [.iOS(.v15)],
    products: [.library(name: "TabStripKit", targets: ["TabStripKit"])],
    targets: [.target(name: "TabStripKit")]
)

// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PostCoReturns",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [.library(name: "PostCoReturns", targets: ["PostCoReturns"])],
    targets: [
        .target(name: "PostCoReturns"),
        .testTarget(name: "PostCoReturnsTests", dependencies: ["PostCoReturns"]),
    ]
)

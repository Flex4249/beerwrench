// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "IPAToolFrontEnd",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        .library(name: "IPAToolKit", targets: ["IPAToolKit"]),
        .library(name: "IPABrowserUI", targets: ["IPABrowserUI"]),
        .executable(name: "IPAToolApp", targets: ["IPAToolApp"]),
    ],
    targets: [
        .target(name: "IPAToolKit"),
        .target(name: "IPABrowserUI", dependencies: ["IPAToolKit"]),
        .executableTarget(name: "IPAToolApp", dependencies: ["IPABrowserUI"]),
    ]
)

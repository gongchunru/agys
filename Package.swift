// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "agys",
  platforms: [.macOS(.v15)],
  targets: [
    .executableTarget(name: "agys"),
    .testTarget(name: "agysTests", dependencies: ["agys"]),
  ]
)

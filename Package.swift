// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "agys",
  platforms: [.macOS(.v15)],
  targets: [
    // 账号存储、钥匙串、登录、额度、切号：App 与命令行共用
    .target(name: "AgysCore"),
    .executableTarget(name: "agys", dependencies: ["AgysCore"]),
    // 打包进 agys.app 的 `agys` 命令行
    .executableTarget(name: "agys-cli", dependencies: ["AgysCore"]),
    .testTarget(name: "agysTests", dependencies: ["agys", "AgysCore"]),
  ]
)

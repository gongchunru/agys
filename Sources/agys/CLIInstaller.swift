import AgysCore
import Foundation

/// 把 App 自带的 `agys` 命令行装到 ~/.local/bin/agys（符号链接，App 升级后自动跟随）。
enum CLIInstaller {
  static var bundled: URL? {
    let url = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/agys-cli")
    return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
  }

  static var target: URL {
    URL(fileURLWithPath: AgysStore.realHome).appendingPathComponent(".local/bin/agys")
  }

  static var isInstalled: Bool {
    guard let bundled,
      let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: target.path)
    else { return false }
    return URL(fileURLWithPath: dest).standardizedFileURL == bundled.standardizedFileURL
  }

  enum Outcome: Equatable {
    case installed(backup: String?)
    case alreadyInstalled
    case notBundled
    case failed(String)
  }

  /// 已有的非本 App 的 agys（旧版包装脚本等）会先改名备份。
  static func install(now: Date = Date()) -> Outcome {
    guard let bundled else { return .notBundled }
    if isInstalled { return .alreadyInstalled }
    let fm = FileManager.default
    do {
      try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
      var backup: String?
      let exists = (try? fm.attributesOfItem(atPath: target.path)) != nil
      if exists {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        let b = target.path + ".bak-" + f.string(from: now)
        try fm.moveItem(atPath: target.path, toPath: b)
        backup = b
      }
      try fm.createSymbolicLink(at: target, withDestinationURL: bundled)
      return .installed(backup: backup)
    } catch {
      return .failed(error.localizedDescription)
    }
  }

  /// ~/.local/bin 是否在用户的 PATH 里（决定是否提示加 PATH）。
  static func onPath() -> Bool {
    let dir = target.deletingLastPathComponent().path
    let env = ProcessInfo.processInfo.environment["PATH"] ?? ""
    if env.split(separator: ":").contains(where: { $0 == dir }) { return true }
    return ShellCLILookup.shared.path() == target.path
  }
}

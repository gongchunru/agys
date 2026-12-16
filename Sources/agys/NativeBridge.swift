import AgysCore
import Foundation

/// App 调用的账号命令全部走共享核心（与自带的 `agys` 命令行同一套代码）。
/// 返回值与旧版 CLI 的标准输出同格式，错误映射为 `Failure.commandFailed`，上层逻辑无需改动。
enum NativeBackend {
  static func handle(_ args: [String]) async throws -> Data? {
    if ProcessInfo.processInfo.environment["AGYS_FORCE_CLI"] == "1" { return nil }
    let store = AgysStore.current()
    do {
      switch args.first {
      case "ls":
        return store.listOutput() ?? Data()
      case "usage" where args.count >= 2:
        let entry = try store.resolve(args[1])
        return try Usage.json([try await Usage.fetch(email: entry.email, store: store)])
      case "use" where args.count >= 2:
        try await Switcher.use(try store.resolve(args[1]), store: store)
        return Data()
      case "import":
        let r = try Switcher.importCurrent(alias: nil, store: store)
        return r.quotaLimited ? Data("quota-limited \(r.email)\n".utf8) : Data()
      case "rm" where args.count >= 2:
        try store.remove(email: try store.resolve(args[1]).email)
        return Data()
      case "add":
        let result = try await AuthService.shared.login(
          store: store, hint: nil, openBrowser: true, printURL: { _ in })
        try store.saveToken(result.token, for: result.email)
        try store.upsert(email: result.email, alias: nil)
        return Data()
      default:
        return nil
      }
    } catch let e as AgysError {
      throw Failure.commandFailed(1, e.message)
    }
  }
}

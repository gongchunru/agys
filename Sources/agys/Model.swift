import SwiftUI

@MainActor @Observable final class Model {
  var run: @MainActor ([String]) async throws -> Data = { try await Backend.run($0) }
  var accounts: [Account] = []
  var quotas: [String: Quota] = [:]
  var schedule: [String: Schedule] = [:]
  var busy: Set<String> = []
  var switching: String?
  var listing = false
  var login: Task<Void, Never>?
  func add() {
    guard login == nil else { return }
    login = Task {
      defer { login = nil }
      do {
        _ = try await run(["add"])
        try Task.checkCancellation()
        await sync()
      } catch Failure.cliNotFound {
        self.error = "未找到 agyx CLI，请先安装 agyx 或设置 AGYS_CLI"
      } catch {
        if !Task.isCancelled { self.error = "登录未完成，请重试" }
      }
    }
  }
  func manage(_ action: [String]) {
    guard !listing, switching == nil, login == nil, busy.isEmpty else { return }
    listing = true
    Task {
      do {
        _ = try await run(action)
        if action.first == "rm", action.count > 1 {
          quotas[action[1]] = nil
          schedule[action[1]] = nil
        }
        listing = false
        await sync()
      } catch Failure.cliNotFound {
        listing = false
        self.error = "未找到 agyx CLI，请先安装 agyx 或设置 AGYS_CLI"
      } catch {
        listing = false
        self.error = "操作失败，请检查当前登录状态"
      }
    }
  }
  var error: String?
  var minutes = (UserDefaults.standard.object(forKey: "interval") as? Int) ?? 15 {
    didSet {
      UserDefaults.standard.set(minutes, forKey: "interval")
      refreshDue()
    }
  }
  var active: Account? { accounts.first(where: \.active) }
  var ordered: [Account] { accounts.filter(\.active) + accounts.filter { !$0.active } }
  func sync(all: Bool = false) async {
    guard !listing, switching == nil else { return }
    listing = true
    defer { listing = false }
    do {
      accounts = Account.parse(try await run(["ls"]))
      self.error = nil
      refreshDue(all: all)
    } catch Failure.cliNotFound {
      self.error = "未找到 agyx CLI，请先安装 agyx 或设置 AGYS_CLI"
    } catch {
      self.error = "无法读取账号列表，请检查 agyx CLI"
    }
  }
  func refreshDue(all: Bool = false) {
    for a in ordered
    where all || (schedule[a.id] ?? Schedule()).due(active: a.active, minutes: minutes) {
      refresh(a)
    }
  }
  func refresh(_ a: Account) {
    guard switching != a.id, busy.insert(a.id).inserted else { return }
    Task {
      defer {
        busy.remove(a.id)
        schedule[a.id, default: Schedule()].attempted = Date()
      }
      do {
        let data = try await run(["usage", a.email, "--json"])
        quotas[a.id] = try Quota.read(data, email: a.email)
        schedule[a.id, default: Schedule()].failures = 0
      } catch { schedule[a.id, default: Schedule()].failures += 1 }
    }
  }
  func select(_ a: Account) {
    guard !listing, switching == nil, !busy.contains(a.id) else { return }
    switching = a.id
    Task {
      do {
        _ = try await run(["use", a.email])
        switching = nil
        await sync()
        if active?.id != a.id { self.error = "未确认切换，请重新读取账号" }
      } catch {
        switching = nil
        self.error = "切换失败，请检查账号登录状态"
      }
    }
  }
}

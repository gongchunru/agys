import SwiftUI

@MainActor @Observable final class Model {
  var run: @MainActor ([String]) async throws -> Data = { try await Backend.run($0) }
  var refreshDelay: @Sendable () async -> Void = {
    try? await Task.sleep(for: .milliseconds(Int.random(in: 1200...2000)))
  }
  var detectRunningCLI: @Sendable (String) async -> [RunningCLISession] = { target in
    await CLISessionMonitor.detectConflicting(targetEmail: target)
  }
  var terminateCLI: @Sendable ([Int32]) async -> Set<Int32> = { pids in
    await CLISessionMonitor.terminate(pids)
  }
  private let cacheURL: URL?
  private var queue: [Account] = []
  private var queueTask: Task<Void, Never>?

  var accounts: [Account] = []
  var quotas: [String: Quota] = [:]
  var schedule: [String: Schedule] = [:]
  var busy: Set<String> = []
  var switching: String?
  var listing = false
  var login: Task<Void, Never>?
  var error: ModelError?
  var cliWarningSessions: [RunningCLISession] = []
  var terminatingPIDs: Set<Int32> = []

  var minutes = (UserDefaults.standard.object(forKey: "interval") as? Int) ?? 15 {
    didSet {
      UserDefaults.standard.set(minutes, forKey: "interval")
      refreshDue()
    }
  }

  var active: Account? { accounts.first(where: \.active) }
  var ordered: [Account] { accounts.filter(\.active) + accounts.filter { !$0.active } }

  init(cacheURL: URL? = QuotaCache.defaultURL) {
    self.cacheURL = cacheURL
    if let cacheURL, let snap = QuotaCache.load(from: cacheURL) {
      accounts = snap.accounts
      quotas = snap.quotas
      for (id, quota) in snap.quotas {
        schedule[id] = Schedule(attempted: quota.updated, failures: 0)
      }
    }
  }

  private func persistCache() {
    guard let cacheURL else { return }
    let snapshot = QuotaCache.Snapshot(accounts: accounts, quotas: quotas, savedAt: Date())
    Task.detached(priority: .utility) {
      QuotaCache.save(snapshot, to: cacheURL)
    }
  }

  func add() {
    guard login == nil else { return }
    login = Task {
      defer { login = nil }
      do {
        _ = try await run(["add"])
        try Task.checkCancellation()
        await sync()
      } catch Failure.cliNotFound {
        self.error = .cliNotFound
      } catch {
        if !Task.isCancelled { self.error = .loginIncomplete }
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
          queue.removeAll { $0.id == action[1] }
        }
        listing = false
        await sync()
      } catch Failure.cliNotFound {
        listing = false
        self.error = .cliNotFound
      } catch {
        listing = false
        self.error = .actionFailed
      }
    }
  }

  func sync(all: Bool = false) async {
    guard !listing, switching == nil else { return }
    listing = true
    defer { listing = false }
    do {
      let parsed = Account.parse(try await run(["ls"]))
      accounts = parsed
      let valid = Set(parsed.map(\.id))
      quotas = quotas.filter { valid.contains($0.key) }
      schedule = schedule.filter { valid.contains($0.key) }
      queue.removeAll { !valid.contains($0.id) }
      self.error = nil
      persistCache()
      refreshDue(all: all)
    } catch Failure.cliNotFound {
      self.error = .cliNotFound
    } catch {
      self.error = .listFailed
    }
  }

  func refreshDue(all: Bool = false) {
    let dueAccounts = ordered.filter { a in
      all || (schedule[a.id] ?? Schedule()).due(active: a.active, minutes: minutes)
    }
    guard !dueAccounts.isEmpty else { return }
    for a in dueAccounts {
      if !busy.contains(a.id), !queue.contains(where: { $0.id == a.id }) {
        queue.append(a)
      }
    }
    startQueueIfNeeded()
  }

  private func startQueueIfNeeded() {
    guard queueTask == nil else { return }
    queueTask = Task {
      defer { queueTask = nil }
      var fetchedAny = false
      while !Task.isCancelled, !queue.isEmpty {
        let next = queue.removeFirst()
        if switching == next.id || busy.contains(next.id) { continue }
        if fetchedAny {
          await refreshDelay()
          if Task.isCancelled { break }
        }
        fetchedAny = true
        await fetchQuota(for: next)
      }
    }
  }

  func refresh(_ a: Account) {
    guard switching != a.id else { return }
    queue.removeAll { $0.id == a.id }
    guard busy.insert(a.id).inserted else { return }
    Task {
      await fetchQuota(for: a, alreadyBusy: true)
    }
  }

  private func fetchQuota(for a: Account, alreadyBusy: Bool = false) async {
    if !alreadyBusy {
      guard switching != a.id, busy.insert(a.id).inserted else { return }
    }
    defer {
      busy.remove(a.id)
      schedule[a.id, default: Schedule()].attempted = Date()
    }
    do {
      let data = try await run(["usage", a.email, "--json"])
      quotas[a.id] = try Quota.read(data, email: a.email)
      schedule[a.id, default: Schedule()].failures = 0
      persistCache()
    } catch {
      schedule[a.id, default: Schedule()].failures += 1
    }
  }

  func select(_ a: Account) {
    guard !listing, switching == nil, !busy.contains(a.id) else { return }
    switching = a.id
    cliWarningSessions = []
    queue.removeAll { $0.id == a.id }
    Task {
      do {
        _ = try await run(["use", a.email])
        switching = nil
        await sync()
        if active?.id != a.id {
          self.error = .switchUnconfirmed
        } else {
          let sessions = await detectRunningCLI(a.email)
          if active?.id == a.id {
            self.cliWarningSessions = sessions
          }
        }
      } catch {
        switching = nil
        self.error = .switchFailed
      }
    }
  }

  func dismissCLIWarning() {
    cliWarningSessions = []
  }

  func terminateCLISession(_ session: RunningCLISession) {
    guard !terminatingPIDs.contains(session.pid) else { return }
    terminatingPIDs.insert(session.pid)
    Task {
      let stopped = await terminateCLI([session.pid])
      terminatingPIDs.remove(session.pid)
      cliWarningSessions.removeAll { stopped.contains($0.pid) }
    }
  }

  func terminateAllCLISessions() {
    let pids = cliWarningSessions.map(\.pid).filter { !terminatingPIDs.contains($0) }
    guard !pids.isEmpty else { return }
    terminatingPIDs.formUnion(pids)
    Task {
      let stopped = await terminateCLI(pids)
      terminatingPIDs.subtract(pids)
      cliWarningSessions.removeAll { stopped.contains($0.pid) }
    }
  }
}

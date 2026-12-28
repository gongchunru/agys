import SwiftUI

@MainActor @Observable final class Model {
  struct PendingSwitch: Equatable, Sendable {
    let account: Account
    let impact: SwitchPreflight
  }

  var run: @MainActor ([String]) async throws -> Data = { try await Backend.run($0) }
  var refreshDelay: @Sendable () async -> Void = {
    try? await Task.sleep(for: .milliseconds(Int.random(in: 1200...2000)))
  }
  var detectRunningCLI: @Sendable (String) async -> [RunningCLISession] = { target in
    await CLISessionMonitor.detectConflicting(targetEmail: target)
  }
  var preflightSwitch: @Sendable (String) async -> SwitchPreflight = { target in
    await CLISessionMonitor.preflightSwitch(targetEmail: target)
  }
  var fetchProfileName: @Sendable (String) async -> String? = { email in
    await ProfileNameResolver.fetchDisplayName(for: email)
  }
  var fetchAvatar: @Sendable (String) async -> Data? = { email in
    await ProfileNameResolver.fetchAvatar(for: email)
  }
  var terminateCLI: @Sendable ([Int32]) async -> Set<Int32> = { pids in
    await CLISessionMonitor.terminate(pids)
  }
  var readExternalPin: @Sendable () -> ExternalPin? = { ExternalPinStore.read() }
  var pinDebounceDelay: @Sendable () async -> Void = {
    try? await Task.sleep(for: .milliseconds(1500))
  }
  private let cacheURL: URL?
  private let defaults: UserDefaults
  private var queue: [Account] = []
  private var queueTask: Task<Void, Never>?
  private var guardingPin = false
  private var pinRestoreFailures = 0
  private var nextPinAttemptAt: Date = .distantPast
  private var pinnedAt: Date

  var accounts: [Account] = []
  var quotas: [String: Quota] = [:]
  var profileNames: [String: String] = [:]
  var avatars: [String: NSImage] = [:]
  private var avatarFetching: Set<String> = []
  var issues: [String: AccountIssue] = [:]
  var schedule: [String: Schedule] = [:]
  var busy: Set<String> = []
  private var profileFetching: Set<String> = []
  var queuedIDs: Set<String> = []
  var batchTotal = 0
  var batchDone = 0
  var isBatchRefreshing = false
  var switching: String?
  var pendingSwitch: PendingSwitch?
  var preparingSwitch = false
  var listing = false
  var login: Task<Void, Never>?
  var error: ModelError?
  /// 导入的是统一登录（查不到分组额度）的账号，提示改用「添加账号」
  var quotaLimitedImport: String?
  var cliWarningSessions: [RunningCLISession] = []
  var terminatingPIDs: Set<Int32> = []
  var lastPinRestoredAt: Date?

  var batchProgress: (current: Int, total: Int)? {
    guard isBatchRefreshing, batchTotal > 1 else { return nil }
    return (min(batchDone + 1, batchTotal), batchTotal)
  }

  var pinnedEmail: String? {
    didSet {
      if let pinnedEmail, !pinnedEmail.isEmpty {
        defaults.set(pinnedEmail, forKey: "pinnedEmail")
      } else {
        defaults.removeObject(forKey: "pinnedEmail")
      }
    }
  }

  var lockActiveAccount: Bool {
    didSet {
      defaults.set(lockActiveAccount, forKey: "lockActiveAccount")
      if lockActiveAccount {
        if let activeEmail = active?.email {
          anchorPin(to: activeEmail)
        }
        pinRestoreFailures = 0
        nextPinAttemptAt = .distantPast
      } else {
        pinnedEmail = nil
        lastPinRestoredAt = nil
        pinRestoreFailures = 0
        nextPinAttemptAt = .distantPast
      }
    }
  }

  /// 菜单栏数字取哪个时间窗口：7d 和 5h 都显示 / 只看 7 天 / 只看 5 小时
  enum StatusWindow: String, CaseIterable, Sendable { case both, weekly, fiveHour }
  /// 菜单栏数字怎么汇总账号：当前账号 / 平均 / 最低 / 最高
  enum StatusAggregate: String, CaseIterable, Sendable { case current, average, lowest, highest }

  var statusWindow: StatusWindow {
    didSet { defaults.set(statusWindow.rawValue, forKey: "statusWindow") }
  }
  var statusAggregate: StatusAggregate {
    didSet { defaults.set(statusAggregate.rawValue, forKey: "statusAggregate") }
  }
  /// 由界面同步「只看会员账号」开关：平均/最低/最高只统计面板里显示的账号
  var statusMembersOnly = false

  var minutes: Int {
    didSet {
      defaults.set(minutes, forKey: "interval")
      refreshDue()
    }
  }

  var active: Account? { accounts.first(where: \.active) }

  /// 菜单栏显示用：有当前账号（ls 里带 * 的）就用它；
  /// 否则（还没执行过 use、或 agy 登录的不是已保存账号）退回所有账号里最低的剩余额度。
  /// 单个窗口的汇总值；「都显示」时这里取 7d，5h 见 statusText。
  var statusSummary: (percent: Int?, failed: Bool) {
    summary(statusWindow == .fiveHour ? { $0.hours?.percent } : { $0.week?.percent })
  }

  /// 菜单栏文字：「都显示」时为 "7d%·5h%"
  var statusText: String {
    func fmt(_ v: Int?) -> String { v.map { "\($0)%" } ?? "—" }
    guard statusWindow == .both else { return fmt(statusSummary.percent) }
    let week = summary { $0.week?.percent }.percent
    let hours = summary { $0.hours?.percent }.percent
    return week == nil && hours == nil ? "—" : "\(fmt(week))·\(fmt(hours))"
  }

  private func summary(_ pick: (Quota) -> Int?) -> (percent: Int?, failed: Bool) {
    func percentOf(_ a: Account) -> Int? { quotas[a.id].flatMap(pick) }
    if statusAggregate == .current, let a = active {
      return (percentOf(a), (schedule[a.id]?.failures ?? 0) > 0)
    }
    let pool = visibleAccounts(membersOnly: statusMembersOnly)
    let percents = pool.compactMap(percentOf)
    let anyFailed = pool.contains { (schedule[$0.id]?.failures ?? 0) > 0 }
    let value: Int?
    switch statusAggregate {
    case .average:
      value = percents.isEmpty ? nil : Int((Double(percents.reduce(0, +)) / Double(percents.count)).rounded())
    case .highest:
      value = percents.max()
    case .current, .lowest:
      // 「当前账号」没有带 * 的账号时退回最低值
      value = percents.min()
    }
    return (value, percents.isEmpty && anyFailed)
  }
  var ordered: [Account] { accounts.filter(\.active) + accounts.filter { !$0.active } }

  func visibleAccounts(membersOnly: Bool) -> [Account] {
    guard membersOnly else { return ordered }
    return ordered.filter { a in
      guard let badge = quotas[a.id]?.badge else { return true }
      return badge.isPaidMember
    }
  }

  func defaultDisplayName(for account: Account) -> String {
    if !account.alias.isEmpty { return account.alias }
    if let profile = profileNames[account.id]?.trimmingCharacters(in: .whitespacesAndNewlines),
      !profile.isEmpty
    {
      return profile
    }
    return account.handle
  }

  func isPinned(_ account: Account) -> Bool {
    guard lockActiveAccount, let pinnedEmail else { return false }
    return pinnedEmail.caseInsensitiveCompare(account.email) == .orderedSame
  }

  private func anchorPin(to email: String, at date: Date = Date()) {
    pinnedEmail = email
    pinnedAt = date
    defaults.set(date.timeIntervalSince1970, forKey: "pinnedAt")
  }

  init(cacheURL: URL? = QuotaCache.defaultURL, defaults: UserDefaults = .standard) {
    self.cacheURL = cacheURL
    self.defaults = defaults
    self.minutes = (defaults.object(forKey: "interval") as? Int) ?? 15
    self.statusWindow = defaults.string(forKey: "statusWindow").flatMap(StatusWindow.init) ?? .both
    self.statusAggregate =
      defaults.string(forKey: "statusAggregate").flatMap(StatusAggregate.init) ?? .current
    self.lockActiveAccount = defaults.bool(forKey: "lockActiveAccount")
    let savedPin = defaults.string(forKey: "pinnedEmail")?.trimmingCharacters(in: .whitespacesAndNewlines)
    self.pinnedEmail = (savedPin?.isEmpty == false) ? savedPin : nil
    let savedPinnedAt = defaults.double(forKey: "pinnedAt")
    self.pinnedAt = savedPinnedAt > 0 ? Date(timeIntervalSince1970: savedPinnedAt) : Date()
    if let cacheURL, let snap = QuotaCache.load(from: cacheURL) {
      accounts = snap.accounts
      quotas = snap.quotas
      profileNames = snap.profileNames ?? [:]
      for (id, quota) in snap.quotas {
        schedule[id] = Schedule(attempted: quota.updated, failures: 0)
      }
    }
    if lockActiveAccount, pinnedEmail == nil, let activeEmail = active?.email {
      anchorPin(to: activeEmail)
    }
  }

  private func persistCache() {
    guard let cacheURL else { return }
    let snapshot = QuotaCache.Snapshot(
      accounts: accounts, quotas: quotas, profileNames: profileNames, savedAt: Date())
    // 串行队列按调用顺序落盘；之前每次开独立 Task，旧快照可能晚于新快照写入、把新数据覆盖掉。
    Self.cacheWriteQueue.async {
      QuotaCache.save(snapshot, to: cacheURL)
    }
  }
  private static let cacheWriteQueue = DispatchQueue(label: "agys.quota-cache", qos: .utility)

  private func ensureProfileName(for a: Account, force: Bool = false) {
    guard force || profileNames[a.id] == nil else { return }
    guard profileFetching.insert(a.id).inserted else { return }
    let fetcher = fetchProfileName
    Task {
      defer { profileFetching.remove(a.id) }
      if let name = await fetcher(a.email),
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard accounts.contains(where: { $0.id == a.id }) else { return }
        if profileNames[a.id] != clean {
          profileNames[a.id] = clean
          persistCache()
        }
      }
    }
  }

  /// 头像：先读磁盘缓存，没有再联网拉一次；失败则保持数字圆圈。
  private func ensureAvatar(for a: Account) {
    guard avatars[a.id] == nil else { return }
    if let data = AvatarStore.load(for: a.email), let img = NSImage(data: data) {
      avatars[a.id] = img
      return
    }
    guard avatarFetching.insert(a.id).inserted else { return }
    let fetcher = fetchAvatar
    Task {
      defer { avatarFetching.remove(a.id) }
      guard let data = await fetcher(a.email), let img = NSImage(data: data),
        accounts.contains(where: { $0.id == a.id })
      else { return }
      AvatarStore.save(data, for: a.email)
      avatars[a.id] = img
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

  nonisolated static func quotaLimitedEmail(from output: Data) -> String? {
    let text = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    guard text.hasPrefix("quota-limited ") else { return nil }
    let email = String(text.dropFirst("quota-limited ".count))
    return email.isEmpty ? nil : email
  }

  func manage(_ action: [String]) {
    guard !listing, switching == nil, login == nil, busy.isEmpty else { return }
    listing = true
    Task {
      do {
        let output = try await run(action)
        if action.first == "import", let email = Self.quotaLimitedEmail(from: output) {
          quotaLimitedImport = email
        }
        if action.first == "rm", action.count > 1 {
          quotas[action[1]] = nil
          profileNames[action[1]] = nil
          if let gone = accounts.first(where: { $0.id == action[1] }) {
            AvatarStore.remove(for: gone.email)
          }
          avatars[action[1]] = nil
          issues[action[1]] = nil
          schedule[action[1]] = nil
          removeFromQueue(id: action[1])
          if let pinned = pinnedEmail, pinned.caseInsensitiveCompare(action[1]) == .orderedSame {
            pinnedEmail = nil
          }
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

  private func removeFromQueue(id: String) {
    let before = queue.count
    queue.removeAll { $0.id == id }
    let removed = before - queue.count
    if queuedIDs.remove(id) != nil || removed > 0 {
      batchTotal = max(batchDone, batchTotal - max(1, removed))
    }
  }

  func sync(all: Bool = false, retryFailed: Bool = false) async {
    if all && isBatchRefreshing { return }
    guard !listing, switching == nil else { return }
    listing = true
    defer { listing = false }
    do {
      let parsed = Account.parse(try await run(["ls"]))
      accounts = parsed
      let valid = Set(parsed.map(\.id))
      quotas = quotas.filter { valid.contains($0.key) }
      profileNames = profileNames.filter { valid.contains($0.key) }
      issues = issues.filter { valid.contains($0.key) }
      schedule = schedule.filter { valid.contains($0.key) }
      let staleQueued = queue.map(\.id).filter { !valid.contains($0) }
      for id in staleQueued { removeFromQueue(id: id) }
      if lockActiveAccount {
        if let pinned = pinnedEmail {
          if !parsed.contains(where: { $0.email.caseInsensitiveCompare(pinned) == .orderedSame }) {
            if let activeEmail = active?.email {
              anchorPin(to: activeEmail)
            } else {
              pinnedEmail = nil
            }
          }
        } else if let activeEmail = active?.email {
          anchorPin(to: activeEmail)
        }
      }
      self.error = nil
      persistCache()
      refreshDue(all: all, retryFailed: retryFailed)
      for a in parsed where profileNames[a.id] == nil {
        ensureProfileName(for: a)
      }
      for a in parsed { ensureAvatar(for: a) }
    } catch Failure.cliNotFound {
      self.error = .cliNotFound
    } catch {
      self.error = .listFailed
    }
  }

  func refreshDue(all: Bool = false, retryFailed: Bool = false) {
    if all && isBatchRefreshing { return }
    let dueAccounts = ordered.filter { a in
      let itemSchedule = schedule[a.id] ?? Schedule()
      return all
        // 「仅手动」模式下打开面板也不自动重试，否则一直失败的账号每次打开都会刷新
        || (retryFailed && minutes > 0 && itemSchedule.failures > 0)
        || itemSchedule.due(active: a.active, minutes: minutes)
    }
    guard !dueAccounts.isEmpty else { return }
    if queueTask == nil {
      batchTotal = 0
      batchDone = 0
    }
    for a in dueAccounts {
      if !busy.contains(a.id), !queuedIDs.contains(a.id), !queue.contains(where: { $0.id == a.id }) {
        queue.append(a)
        queuedIDs.insert(a.id)
        batchTotal += 1
      }
    }
    guard !queue.isEmpty else { return }
    startQueueIfNeeded()
  }

  private func startQueueIfNeeded() {
    guard queueTask == nil else { return }
    isBatchRefreshing = true
    queueTask = Task {
      defer {
        queueTask = nil
        isBatchRefreshing = false
        queuedIDs.removeAll()
        batchTotal = 0
        batchDone = 0
      }
      var fetchedAny = false
      while !Task.isCancelled, !queue.isEmpty {
        let next = queue.removeFirst()
        if switching == next.id || busy.contains(next.id) {
          queuedIDs.remove(next.id)
          batchDone += 1
          continue
        }
        if fetchedAny {
          // 错峰停顿期间保留 next 在 queuedIDs 中，避免整屏短暂静止造成错觉
          await refreshDelay()
          if Task.isCancelled { break }
          if switching == next.id || busy.contains(next.id) || !queuedIDs.contains(next.id) {
            queuedIDs.remove(next.id)
            batchDone += 1
            continue
          }
        }
        queuedIDs.remove(next.id)
        fetchedAny = true
        await fetchQuota(for: next)
        batchDone += 1
      }
    }
  }

  func refresh(_ a: Account) {
    guard switching != a.id else { return }
    removeFromQueue(id: a.id)
    guard busy.insert(a.id).inserted else { return }
    Task {
      await fetchQuota(for: a, alreadyBusy: true, refreshProfile: true)
    }
  }

  private func fetchQuota(
    for a: Account, alreadyBusy: Bool = false, refreshProfile: Bool = false
  ) async {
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
      issues[a.id] = nil
      schedule[a.id, default: Schedule()].failures = 0
      persistCache()
      ensureProfileName(for: a, force: refreshProfile)
    } catch Failure.accountIssue(let issue) {
      issues[a.id] = issue
      schedule[a.id, default: Schedule()].failures += 1
    } catch Failure.commandFailed(_, let message) {
      issues[a.id] = AccountIssue.parse(message: message)
      schedule[a.id, default: Schedule()].failures += 1
    } catch {
      schedule[a.id, default: Schedule()].failures += 1
    }
  }

  func requestSelect(_ a: Account) {
    guard !listing, switching == nil, !preparingSwitch, pendingSwitch == nil, !busy.contains(a.id)
    else { return }
    preparingSwitch = true
    Task {
      let impact = await preflightSwitch(a.email)
      preparingSwitch = false
      guard !listing, switching == nil, pendingSwitch == nil, !busy.contains(a.id) else { return }
      pendingSwitch = PendingSwitch(account: a, impact: impact)
    }
  }

  func confirmPendingSwitch() {
    guard let pending = pendingSwitch else { return }
    pendingSwitch = nil
    select(pending.account)
  }

  func cancelPendingSwitch() {
    pendingSwitch = nil
  }

  func select(_ a: Account) {
    guard !listing, switching == nil, !busy.contains(a.id) else { return }
    switching = a.id
    cliWarningSessions = []
    removeFromQueue(id: a.id)
    Task {
      do {
        _ = try await run(["use", a.email])
        switching = nil
        await sync()
        if active?.id != a.id {
          self.error = .switchUnconfirmed
        } else {
          if lockActiveAccount {
            anchorPin(to: a.email)
            lastPinRestoredAt = nil
            pinRestoreFailures = 0
            nextPinAttemptAt = .distantPast
          }
          let sessions = await detectRunningCLI(a.email)
          if active?.id == a.id {
            if lockActiveAccount && sessions.allSatisfy({ !$0.isConfirmedConflict }) {
              self.cliWarningSessions = []
            } else {
              self.cliWarningSessions = sessions
            }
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
    terminateSessions(cliWarningSessions.map(\.pid))
  }

  func terminateConflictingCLISessions() {
    let confirmed = cliWarningSessions.filter(\.isConfirmedConflict)
    let targets = confirmed.isEmpty ? cliWarningSessions : confirmed
    terminateSessions(targets.map(\.pid))
  }

  private func terminateSessions(_ rawPIDs: [Int32]) {
    let pids = rawPIDs.filter { !terminatingPIDs.contains($0) }
    guard !pids.isEmpty else { return }
    terminatingPIDs.formUnion(pids)
    Task {
      let stopped = await terminateCLI(pids)
      terminatingPIDs.subtract(pids)
      cliWarningSessions.removeAll { stopped.contains($0.pid) }
    }
  }

  /// 纯本地检测全局登录账号是否被旧 agy 进程刷新覆写；若偏离锁定账号且非外部显式切号，则自动写回
  func guardPinnedAccount(now: Date = Date()) async {
    guard lockActiveAccount,
      let target = pinnedEmail,
      !guardingPin,
      !listing,
      switching == nil,
      pendingSwitch == nil,
      !preparingSwitch,
      login == nil,
      now >= nextPinAttemptAt
    else { return }

    guardingPin = true
    defer { guardingPin = false }

    guard let firstParsed = try? Account.parse(await run(["ls"])) else { return }
    guard let current = firstParsed.first(where: \.active) else { return }
    if current.email.caseInsensitiveCompare(target) == .orderedSame {
      pinRestoreFailures = 0
      return
    }
    // 若锁定目标本身已从账号列表移除，则不再强行恢复
    guard firstParsed.contains(where: { $0.email.caseInsensitiveCompare(target) == .orderedSame })
    else {
      anchorPin(to: current.email, at: now)
      accounts = firstParsed
      persistCache()
      return
    }
    // 若外部显式更新了 ~/.config/agyx/pin 且内容正是当前账号，说明用户在终端主动切号，顺应其选择
    if let ext = readExternalPin(),
      ext.email.caseInsensitiveCompare(current.email) == .orderedSame,
      ext.modifiedAt > pinnedAt
    {
      anchorPin(to: current.email, at: ext.modifiedAt)
      accounts = firstParsed
      persistCache()
      return
    }

    // 防抖二次确认：避开 agyx run 启动瞬间 1 秒左右的临时切换窗口
    await pinDebounceDelay()
    guard lockActiveAccount,
      let latestTarget = pinnedEmail,
      latestTarget.caseInsensitiveCompare(target) == .orderedSame,
      !listing,
      switching == nil,
      login == nil
    else { return }

    guard let secondParsed = try? Account.parse(await run(["ls"])),
      let confirmedCurrent = secondParsed.first(where: \.active)
    else { return }
    if confirmedCurrent.email.caseInsensitiveCompare(target) == .orderedSame {
      pinRestoreFailures = 0
      return
    }
    if let ext = readExternalPin(),
      ext.email.caseInsensitiveCompare(confirmedCurrent.email) == .orderedSame,
      ext.modifiedAt > pinnedAt
    {
      anchorPin(to: confirmedCurrent.email, at: ext.modifiedAt)
      accounts = secondParsed
      persistCache()
      return
    }

    do {
      _ = try await run(["use", target])
      let restoredAt = Date()
      if let verified = try? Account.parse(await run(["ls"])) {
        accounts = verified
        persistCache()
      }
      anchorPin(to: target, at: restoredAt)
      lastPinRestoredAt = restoredAt
      pinRestoreFailures = 0
      nextPinAttemptAt = .distantPast
    } catch {
      pinRestoreFailures += 1
      let backoffSeconds = min(300, 30 * (1 << min(3, pinRestoreFailures - 1)))
      nextPinAttemptAt = Date().addingTimeInterval(Double(backoffSeconds))
    }
  }
}

import Darwin
import Foundation

struct Account: Codable, Equatable, Identifiable, Sendable {
  let number: Int
  let email: String
  let alias: String
  var active: Bool
  var id: String { email }
  var handle: String {
    let part = email.split(separator: "@", maxSplits: 1).first.map(String.init) ?? ""
    return part.isEmpty ? "#\(number)" : part
  }
  var name: String { alias.isEmpty ? handle : alias }
  static func parse(_ data: Data) -> [Account] {
    String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line in
      let active = line.first == "*"
      let parts = line.dropFirst(active ? 1 : 0).split(maxSplits: 2, whereSeparator: \.isWhitespace)
      guard parts.count >= 2, let number = Int(parts[0]), parts[1].contains("@") else { return nil }
      return Account(
        number: number, email: String(parts[1]),
        alias: parts.count == 3 ? String(parts[2]).trimmingCharacters(in: .whitespaces) : "",
        active: active)
    }
  }
}

enum Mask {
  static func name(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let first = trimmed.first else { return "••••" }
    return "\(first)••••"
  }

  static func email(_ raw: String) -> String {
    guard let at = raw.firstIndex(of: "@") else { return name(raw) }
    let local = raw[..<at]
    let domain = raw[at...]
    guard let first = local.first else { return "••••\(domain)" }
    return "\(first)••••\(domain)"
  }
}

struct Bucket: Codable, Identifiable, Sendable {
  let bucketId: String?
  let displayName: String?
  let window: String
  let remainingFraction: Double
  let resetTime: String?
  var id: String { bucketId ?? "\(window)-\(displayName ?? "")" }
  var percent: Int { Int((min(1, max(0, remainingFraction)) * 100).rounded()) }
  var title: String {
    switch window.lowercased() {
    case "weekly": return "7d"
    case "5h": return "5h"
    default:
      if let displayName, !displayName.isEmpty { return displayName }
      return window
    }
  }
  var reset: Date? {
    guard let resetTime else { return nil }
    return (try? Date(resetTime, strategy: .iso8601))
      ?? (try? Date(resetTime, strategy: .iso8601.time(includingFractionalSeconds: true)))
  }
  func countdown(now: Date = Date()) -> String? {
    guard let reset else { return nil }
    let secs = Int(reset.timeIntervalSince(now).rounded())
    guard secs > 0 else { return nil }
    if secs < 60 { return "<1分" }
    let mins = (secs + 30) / 60
    let d = mins / 1440
    let h = (mins % 1440) / 60
    let m = mins % 60
    if d > 0 { return "\(d)天 \(h)时" }
    if h > 0 { return "\(h)时 \(m)分" }
    return "\(m)分"
  }
}

struct QuotaGroupItem: Codable, Identifiable, Sendable {
  let id: String
  let name: String
  let isGemini: Bool
  let buckets: [Bucket]

  static func shortName(_ raw: String) -> String {
    var s = raw
    for suffix in [" Models", " models"] where s.hasSuffix(suffix) {
      s = String(s.dropLast(suffix.count))
    }
    return s.replacingOccurrences(of: " and ", with: "/")
  }

  static func rank(_ window: String) -> Int {
    switch window.lowercased() {
    case "weekly": 0
    case "5h": 1
    default: 2
    }
  }
}

enum TierBadge: Equatable, Sendable {
  case ultra
  case pro
  case starter
  case free
  case other(String)

  var title: String {
    switch self {
    case .ultra: "Ultra"
    case .pro: "Pro"
    case .starter: "Starter"
    case .free: "Free"
    case .other(let s): s
    }
  }

  static func parse(_ raw: String?) -> Self? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty
    else { return nil }
    let lower = trimmed.lowercased()
    if lower.contains("ultra") { return .ultra }
    if lower.contains("pro") { return .pro }
    if lower.contains("starter") { return .starter }
    if lower.contains("free") { return .free }
    var short = trimmed
    for prefix in ["Google AI ", "Antigravity "] where short.hasPrefix(prefix) {
      short = String(short.dropFirst(prefix.count))
    }
    if short.hasSuffix(" Quota") { short = String(short.dropLast(6)) }
    short = short.trimmingCharacters(in: .whitespacesAndNewlines)
    return short.isEmpty ? nil : .other(short)
  }
}

struct Quota: Codable, Sendable {
  let week: Bucket?
  let hours: Bucket?
  let tier: String?
  let groups: [QuotaGroupItem]
  let updated: Date
  var badge: TierBadge? { TierBadge.parse(tier) }
  var minPercent: Int? { [week?.percent, hours?.percent].compactMap { $0 }.min() }
  static func read(_ data: Data, email: String) throws -> Self {
    struct Result: Decodable {
      struct Group: Decodable {
        let displayName: String
        let buckets: [Bucket]
      }
      let email: String
      let groups: [Group]
      let tier: String?
    }
    let results = try JSONDecoder().decode([Result].self, from: data)
    guard let result = results.first(where: { $0.email == email }) else { throw Failure.invalid }
    let geminiBuckets = result.groups.filter { $0.displayName.lowercased().hasPrefix("gemini") }
      .flatMap(\.buckets)
    func lowest(_ key: String) -> Bucket? {
      geminiBuckets.filter { $0.window == key }.min { $0.remainingFraction < $1.remainingFraction }
    }
    let parsedGroups: [QuotaGroupItem] = result.groups.compactMap { g in
      guard !g.buckets.isEmpty else { return nil }
      let sorted = g.buckets.enumerated().sorted { a, b in
        let ra = QuotaGroupItem.rank(a.element.window)
        let rb = QuotaGroupItem.rank(b.element.window)
        return ra != rb ? ra < rb : a.offset < b.offset
      }.map(\.element)
      let isGemini = g.displayName.lowercased().hasPrefix("gemini")
      return QuotaGroupItem(
        id: g.displayName,
        name: QuotaGroupItem.shortName(g.displayName),
        isGemini: isGemini,
        buckets: sorted
      )
    }.sorted { lhs, rhs in
      if lhs.isGemini != rhs.isGemini { return lhs.isGemini }
      return false
    }
    let q = Self(
      week: lowest("weekly"),
      hours: lowest("5h"),
      tier: result.tier,
      groups: parsedGroups,
      updated: Date()
    )
    guard q.minPercent != nil else { throw Failure.invalid }
    return q
  }
}

enum QuotaCache {
  struct Snapshot: Codable, Sendable {
    var accounts: [Account]
    var quotas: [String: Quota]
    var savedAt: Date
  }

  static var defaultURL: URL {
    let base =
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support")
    return base.appendingPathComponent("agys/cache.json")
  }

  static func load(from url: URL) -> Snapshot? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    let dec = JSONDecoder()
    dec.dateDecodingStrategy = .iso8601
    return try? dec.decode(Snapshot.self, from: data)
  }

  static func save(_ snapshot: Snapshot, to url: URL) {
    do {
      let dir = url.deletingLastPathComponent()
      try FileManager.default.createDirectory(
        at: dir, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      let enc = JSONEncoder()
      enc.dateEncodingStrategy = .iso8601
      enc.outputFormatting = [.sortedKeys]
      let data = try enc.encode(snapshot)
      try data.write(to: url, options: .atomic)
      try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    } catch {}
  }
}

enum Failure: Error, Equatable {
  case invalid
  case cliNotFound
  case commandFailed(Int32, String)
}
struct Schedule {
  var attempted: Date?
  var failures = 0
  func due(active: Bool, minutes: Int, now: Date = Date()) -> Bool {
    guard minutes > 0 else { return false }
    let interval = active ? minutes : max(60, minutes * 4)
    return now.timeIntervalSince(attempted ?? .distantPast) >= Double(interval * 60)
      * pow(2, Double(min(3, failures)))
  }
}

enum Backend {
  private final class ProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    func attach(_ p: Process) -> Bool {
      lock.lock()
      defer { lock.unlock() }
      if cancelled { return false }
      process = p
      return true
    }

    func cancel() {
      lock.lock()
      cancelled = true
      let p = process
      lock.unlock()
      if let p, p.isRunning { p.terminate() }
    }
  }

  static func resolveCLI(
    env: [String: String] = ProcessInfo.processInfo.environment,
    home: String = NSHomeDirectory(),
    exists: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
  ) -> String? {
    if let custom = env["AGYS_CLI"]?.trimmingCharacters(in: .whitespacesAndNewlines),
      !custom.isEmpty
    {
      let expanded = (custom as NSString).expandingTildeInPath
      if exists(expanded) { return expanded }
    }
    var candidates = [
      "\(home)/.local/bin/agyx",
      "/opt/homebrew/bin/agyx",
      "/usr/local/bin/agyx",
      "/Applications/Agyx.app/Contents/MacOS/agyx",
    ]
    if let path = env["PATH"] {
      for dir in path.split(separator: ":") where !dir.isEmpty {
        candidates.append("\(dir)/agyx")
      }
    }
    var seen = Set<String>()
    for path in candidates where seen.insert(path).inserted {
      if exists(path) { return path }
    }
    return nil
  }

  static func run(_ args: [String]) async throws -> Data {
    guard let cli = resolveCLI() else { throw Failure.cliNotFound }
    let box = ProcessBox()
    return try await withTaskCancellationHandler {
      try await Task.detached(priority: .utility) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cli)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        let extra = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        env["PATH"] = env["PATH"].map { "\($0):\(extra)" } ?? extra
        env["AGYS_SKIP_CONFIRM"] = "1"
        p.environment = env
        let out = Pipe()
        let err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        guard box.attach(p) else { throw CancellationError() }
        try p.run()
        let stdout = out.fileHandleForReading.readDataToEndOfFile()
        let stderr = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        try Task.checkCancellation()
        guard p.terminationStatus == 0 else {
          let message = String(decoding: stderr, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
          throw Failure.commandFailed(p.terminationStatus, message)
        }
        return stdout
      }.value
    } onCancel: {
      box.cancel()
    }
  }
}

struct ExternalPin: Equatable, Sendable {
  let email: String
  let modifiedAt: Date
}

enum ExternalPinStore {
  static var defaultURL: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent(".config/agyx/pin")
  }

  static func read(from url: URL = defaultURL) -> ExternalPin? {
    guard let data = try? Data(contentsOf: url),
      let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
      let mtime = attrs[.modificationDate] as? Date
    else { return nil }
    let email = String(decoding: data, as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !email.isEmpty, email.contains("@") else { return nil }
    return ExternalPin(email: email, modifiedAt: mtime)
  }
}

struct RunningCLISession: Identifiable, Equatable, Sendable {
  let pid: Int32
  let ppid: Int32
  let tty: String
  let startedAt: Date?
  let email: String?

  var id: Int32 { pid }

  func startedText(now: Date = Date()) -> String {
    guard let startedAt else { return "" }
    let cal = Calendar.current
    if cal.isDate(startedAt, inSameDayAs: now) {
      return startedAt.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }
    return startedAt.formatted(
      .dateTime.month(.twoDigits).day(.twoDigits)
        .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
  }
}

struct SwitchPreflight: Equatable, Sendable {
  let antigravityRunning: Bool
  let runningCLISessions: [RunningCLISession]
}

enum CLISessionMonitor {
  private struct RunMetadata: Decodable {
    let pid: Int32?
    let child: Int32?
    let email: String?
  }

  private static func makePSDateFormatter() -> DateFormatter {
    let df = DateFormatter()
    df.locale = Locale(identifier: "en_US_POSIX")
    df.dateFormat = "EEE MMM d HH:mm:ss yyyy"
    return df
  }

  /// 判断命令行是否属于独立的 agy CLI 进程（排除 Gemini.app 的 --hub 守护进程及其他二进制）
  static func isCLICommand(_ args: String) -> Bool {
    let trimmed = args.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    if trimmed.contains("--hub") || trimmed.contains(".app/Contents/") { return false }
    let firstToken = String(trimmed.split(maxSplits: 1, whereSeparator: \.isWhitespace).first ?? "")
    let basename = (firstToken as NSString).lastPathComponent
    return basename == "agy"
  }

  /// 解析 `LC_ALL=C ps -axo pid=,ppid=,tty=,lstart=,args=` 输出并过滤与目标账号可能冲突的 CLI 进程
  static func parse(
    _ psOutput: String,
    targetEmail: String,
    knownEmailsByPID: [Int32: String] = [:],
    knownEmailsByPPID: [Int32: String] = [:],
    selfPID: Int32 = ProcessInfo.processInfo.processIdentifier
  ) -> [RunningCLISession] {
    let target = targetEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let dateFormatter = makePSDateFormatter()
    var result: [RunningCLISession] = []
    for rawLine in psOutput.split(whereSeparator: \.isNewline) {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      guard !line.isEmpty else { continue }
      // 格式：PID PPID TTY DOW MON DAY HH:MM:SS YEAR ARGS...
      let parts = line.split(maxSplits: 8, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
      guard parts.count >= 9,
        let pid = Int32(parts[0]),
        let ppid = Int32(parts[1]),
        pid != selfPID
      else { continue }
      let args = String(parts[8])
      guard isCLICommand(args) else { continue }
      let rawTTY = String(parts[2])
      let tty = (rawTTY == "??" || rawTTY == "-") ? "" : rawTTY
      let dateStr = "\(parts[3]) \(parts[4]) \(parts[5]) \(parts[6]) \(parts[7])"
      let startedAt = dateFormatter.date(from: dateStr)
      let email = (knownEmailsByPID[pid] ?? knownEmailsByPPID[ppid])?
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let normalizedEmail = (email?.isEmpty == false) ? email : nil
      if let normalizedEmail, !target.isEmpty, normalizedEmail.lowercased() == target {
        continue
      }
      result.append(
        RunningCLISession(
          pid: pid, ppid: ppid, tty: tty, startedAt: startedAt, email: normalizedEmail))
    }
    return result.sorted { lhs, rhs in
      switch (lhs.startedAt, rhs.startedAt) {
      case let (l?, r?) where l != r: return l < r
      case (_?, nil): return true
      case (nil, _?): return false
      default: return lhs.pid < rhs.pid
      }
    }
  }

  static func loadAgyxRunMetadata(home: String = NSHomeDirectory()) -> (
    byPID: [Int32: String], byPPID: [Int32: String]
  ) {
    let dir = URL(fileURLWithPath: home).appendingPathComponent(".config/agyx/run")
    guard
      let urls = try? FileManager.default.contentsOfDirectory(
        at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
    else { return ([:], [:]) }
    var byPID: [Int32: String] = [:]
    var byPPID: [Int32: String] = [:]
    let dec = JSONDecoder()
    for url in urls where url.pathExtension == "json" {
      guard let data = try? Data(contentsOf: url),
        let meta = try? dec.decode(RunMetadata.self, from: data),
        let email = meta.email?.trimmingCharacters(in: .whitespacesAndNewlines),
        !email.isEmpty
      else { continue }
      if let child = meta.child { byPID[child] = email }
      if let parent = meta.pid { byPPID[parent] = email }
    }
    return (byPID, byPPID)
  }

  private static func runPS(_ args: [String]) -> String? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/ps")
    p.arguments = args
    var env = ProcessInfo.processInfo.environment
    env["LC_ALL"] = "C"
    p.environment = env
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    p.standardInput = FileHandle.nullDevice
    do {
      try p.run()
      let data = out.fileHandleForReading.readDataToEndOfFile()
      p.waitUntilExit()
      guard p.terminationStatus == 0 else { return nil }
      return String(decoding: data, as: UTF8.self)
    } catch {
      return nil
    }
  }

  /// 判断命令行是否属于 Antigravity 桌面端主进程或 language_server
  static func isAntigravityDesktopProcess(_ args: String) -> Bool {
    args.contains("Antigravity.app/Contents/MacOS/Antigravity")
      || args.contains("Antigravity.app/Contents/Resources/bin/language_server")
  }

  /// 一次解析 ps 输出，同时判断 Antigravity 桌面端运行状态与可能冲突的 agy CLI 进程
  static func inspectSwitchImpact(
    _ psOutput: String,
    targetEmail: String,
    knownEmailsByPID: [Int32: String] = [:],
    knownEmailsByPPID: [Int32: String] = [:],
    selfPID: Int32 = ProcessInfo.processInfo.processIdentifier
  ) -> SwitchPreflight {
    let desktopRunning = psOutput.split(whereSeparator: \.isNewline).contains {
      isAntigravityDesktopProcess(String($0))
    }
    let sessions = parse(
      psOutput,
      targetEmail: targetEmail,
      knownEmailsByPID: knownEmailsByPID,
      knownEmailsByPPID: knownEmailsByPPID,
      selfPID: selfPID
    )
    return SwitchPreflight(antigravityRunning: desktopRunning, runningCLISessions: sessions)
  }

  static func preflightSwitch(targetEmail: String) async -> SwitchPreflight {
    await Task.detached(priority: .utility) {
      guard let output = runPS(["-axo", "pid=,ppid=,tty=,lstart=,args="]) else {
        return SwitchPreflight(antigravityRunning: false, runningCLISessions: [])
      }
      let meta = loadAgyxRunMetadata()
      return inspectSwitchImpact(
        output, targetEmail: targetEmail,
        knownEmailsByPID: meta.byPID, knownEmailsByPPID: meta.byPPID)
    }.value
  }

  static func detectConflicting(targetEmail: String) async -> [RunningCLISession] {
    await Task.detached(priority: .utility) {
      guard let output = runPS(["-axo", "pid=,ppid=,tty=,lstart=,args="]) else { return [] }
      let meta = loadAgyxRunMetadata()
      return parse(
        output, targetEmail: targetEmail,
        knownEmailsByPID: meta.byPID, knownEmailsByPPID: meta.byPPID)
    }.value
  }

  private static func isStillTargetCLI(_ pid: Int32) -> Bool {
    guard let out = runPS(["-o", "args=", "-p", "\(pid)"]) else { return false }
    return isCLICommand(out)
  }

  private static func isAlive(_ pid: Int32) -> Bool {
    if Darwin.kill(pid, 0) == 0 { return true }
    return errno == EPERM
  }

  /// 安全终止指定 agy CLI 进程（发信号前二次校验命令，先 SIGTERM 后按需 SIGKILL），返回已停止的 PID 集合
  static func terminate(_ pids: [Int32]) async -> Set<Int32> {
    let unique = Array(Set(pids))
    guard !unique.isEmpty else { return [] }
    return await Task.detached(priority: .utility) {
      var stopped = Set<Int32>()
      var signaled: [Int32] = []
      for pid in unique {
        if !isAlive(pid) {
          stopped.insert(pid)
          continue
        }
        guard isStillTargetCLI(pid) else { continue }
        _ = Darwin.kill(pid, SIGTERM)
        signaled.append(pid)
      }
      if !signaled.isEmpty {
        for _ in 0..<8 {
          try? await Task.sleep(for: .milliseconds(150))
          if signaled.allSatisfy({ !isAlive($0) }) { break }
        }
        var forced: [Int32] = []
        for pid in signaled where isAlive(pid) {
          if isStillTargetCLI(pid) {
            _ = Darwin.kill(pid, SIGKILL)
            forced.append(pid)
          }
        }
        if !forced.isEmpty {
          for _ in 0..<4 {
            try? await Task.sleep(for: .milliseconds(100))
            if forced.allSatisfy({ !isAlive($0) }) { break }
          }
        }
        for pid in signaled where !isAlive(pid) {
          stopped.insert(pid)
        }
      }
      return stopped
    }.value
  }
}

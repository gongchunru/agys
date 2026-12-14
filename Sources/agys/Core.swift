import Foundation

struct Account: Codable, Identifiable, Sendable {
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

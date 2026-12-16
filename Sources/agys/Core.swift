import AppKit
import CryptoKit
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

  var isPaidMember: Bool {
    switch self {
    case .ultra, .pro: true
    case .starter, .free, .other: false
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

struct AccountIssue: Equatable, Sendable {
  let message: String
  let verifyURL: URL?
  let needsVerification: Bool

  static func extractHTTPSURL(from raw: String?) -> URL? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if let direct = URL(string: trimmed),
      direct.scheme?.lowercased() == "https",
      let host = direct.host, !host.isEmpty
    {
      return direct
    }
    guard let range = trimmed.range(of: "https://", options: .caseInsensitive) else { return nil }
    let tail = trimmed[range.lowerBound...]
    let token = tail.prefix { ch in
      !ch.isWhitespace && !ch.isNewline && ch != "\"" && ch != "'" && ch != "<" && ch != ">"
    }
    var cleaned = String(token)
    let trailingPunct = CharacterSet(charactersIn: ".,;)]}'\"")
    while let last = cleaned.unicodeScalars.last, trailingPunct.contains(last) {
      cleaned.removeLast()
    }
    guard let url = URL(string: cleaned),
      url.scheme?.lowercased() == "https",
      let host = url.host, !host.isEmpty
    else { return nil }
    return url
  }

  static func parse(message rawMessage: String?, explicitURL: String? = nil) -> Self? {
    let message = rawMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let url = extractHTTPSURL(from: explicitURL) ?? extractHTTPSURL(from: message)
    guard !message.isEmpty || url != nil else { return nil }
    let lower = message.lowercased()
    let needsVerify =
      url != nil
      || lower.contains("verify your account")
      || lower.contains("validation_required")
      || lower.contains("verification required")
      || (lower.contains("verify") && (lower.contains("403") || lower.contains("account")))
    return Self(
      message: message.isEmpty ? "Account verification required." : message,
      verifyURL: url,
      needsVerification: needsVerify
    )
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
      let groups: [Group]?
      let tier: String?
      let error: String?
      let validationUrl: String?
      let validation_url: String?
      let verificationUrl: String?
      let verification_url: String?
    }
    let results = try JSONDecoder().decode([Result].self, from: data)
    guard let result = results.first(where: { $0.email == email }) else { throw Failure.invalid }
    let rawGroups = result.groups ?? []
    let explicitVerify =
      result.validationUrl ?? result.validation_url ?? result.verificationUrl
      ?? result.verification_url
    let geminiBuckets = rawGroups.filter { $0.displayName.lowercased().hasPrefix("gemini") }
      .flatMap(\.buckets)
    func lowest(_ key: String) -> Bucket? {
      geminiBuckets.filter { $0.window == key }.min { $0.remainingFraction < $1.remainingFraction }
    }
    let parsedGroups: [QuotaGroupItem] = rawGroups.compactMap { g in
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
    if q.minPercent == nil {
      if let issue = AccountIssue.parse(message: result.error, explicitURL: explicitVerify) {
        throw Failure.accountIssue(issue)
      }
      throw Failure.invalid
    }
    return q
  }
}

enum QuotaCache {
  struct Snapshot: Codable, Sendable {
    var accounts: [Account]
    var quotas: [String: Quota]
    var profileNames: [String: String]?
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
  case accountIssue(AccountIssue)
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
      Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/agys-cli").path,
      "\(home)/.local/bin/agys",
      "\(home)/.local/bin/agys-cli",
      "/opt/homebrew/bin/agys",
      "/usr/local/bin/agys",
      "\(home)/.local/bin/agyx",
      "/opt/homebrew/bin/agyx",
      "/usr/local/bin/agyx",
      "/Applications/Agyx.app/Contents/MacOS/agyx",
    ]
    if let path = env["PATH"] {
      for dir in path.split(separator: ":") where !dir.isEmpty {
        candidates.append("\(dir)/agys")
        candidates.append("\(dir)/agyx")
      }
    }
    var seen = Set<String>()
    for path in candidates where seen.insert(path).inserted {
      if exists(path) { return path }
    }
    return nil
  }

  static var cliCommandName: String {
    guard let cli = resolveCLI() ?? ShellCLILookup.shared.cachedPath else { return "agys" }
    let base = (cli as NSString).lastPathComponent.lowercased()
    return base.hasPrefix("agys") ? "agys" : "agyx"
  }

  static func run(_ args: [String]) async throws -> Data {
    // 先走原生实现（ls / usage）；不支持或缺数据时再回退到外部 CLI。
    if let native = try await NativeBackend.handle(args) { return native }
    var found = resolveCLI()
    if found == nil {
      // 固定路径都没有：从 Finder 启动的 App 拿不到用户 shell 的 PATH，
      // 这里退回到登录 shell 里 `command -v` 找一次（nvm / mise / ~/bin 等自定义安装）。
      found = await Task.detached(priority: .utility) { ShellCLILookup.shared.path() }.value
    }
    guard let cli = found else { throw Failure.cliNotFound }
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

enum ProfileNameResolver {
  private struct UserInfoResponse: Decodable {
    let name: String?
    let given_name: String?
    let family_name: String?
    let picture: String?
  }

  private struct TokenContainer: Decodable {
    struct NestedToken: Decodable {
      let access_token: String?
    }
    let access_token: String?
    let accessToken: String?
    let token: NestedToken?
  }

  /// 从 Keychain 原始串中解码 OAuth access_token（兼容明文 JSON、hex 编码 JSON 与 go-keyring-base64）
  static func decodeAccessToken(from rawSecret: String) -> String? {
    let trimmed = rawSecret.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    var candidates: [String] = [trimmed]
    if let hexData = decodeHex(trimmed), let hexStr = String(data: hexData, encoding: .utf8) {
      candidates.append(hexStr)
    }
    for item in candidates {
      var candidate = item.trimmingCharacters(in: .whitespacesAndNewlines)
      if candidate.hasPrefix("go-keyring-base64:") {
        candidate = String(candidate.dropFirst("go-keyring-base64:".count))
      }
      if let b64Data = Data(base64Encoded: candidate),
        let b64Str = String(data: b64Data, encoding: .utf8)
      {
        candidates.append(b64Str)
      }
    }
    let dec = JSONDecoder()
    for text in candidates {
      let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard clean.hasPrefix("{"), let data = clean.data(using: .utf8),
        let parsed = try? dec.decode(TokenContainer.self, from: data)
      else { continue }
      let token =
        parsed.access_token ?? parsed.accessToken ?? parsed.token?.access_token
      if let token = token?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
        return token
      }
    }
    return nil
  }

  private static func decodeHex(_ s: String) -> Data? {
    guard s.count >= 2, s.count % 2 == 0 else { return nil }
    var bytes = [UInt8]()
    bytes.reserveCapacity(s.count / 2)
    var idx = s.startIndex
    while idx < s.endIndex {
      let next = s.index(idx, offsetBy: 2)
      guard let byte = UInt8(s[idx..<next], radix: 16) else { return nil }
      bytes.append(byte)
      idx = next
    }
    return Data(bytes)
  }

  static func parsePictureURL(from userInfoData: Data) -> URL? {
    guard let info = try? JSONDecoder().decode(UserInfoResponse.self, from: userInfoData),
      let raw = info.picture?.trimmingCharacters(in: .whitespacesAndNewlines),
      let url = URL(string: raw), url.scheme == "https"
    else { return nil }
    return url
  }

  static func parseDisplayName(from userInfoData: Data) -> String? {
    guard let info = try? JSONDecoder().decode(UserInfoResponse.self, from: userInfoData) else {
      return nil
    }
    if let name = info.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
      return name
    }
    let parts = [info.given_name, info.family_name]
      .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    return parts.isEmpty ? nil : parts.joined(separator: " ")
  }

  private static func readKeychainSecret(service: String, account: String) -> String? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    p.arguments = ["find-generic-password", "-s", service, "-a", account, "-w"]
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

  static func fetchUserInfo(for email: String) async -> Data? {
    let services = Backend.cliCommandName == "agys" ? ["agys", "agyx"] : ["agyx", "agys"]
    let accessToken: String? = await Task.detached(priority: .utility) {
      for svc in services {
        if let raw = readKeychainSecret(service: svc, account: email),
          let token = decodeAccessToken(from: raw)
        {
          return token
        }
      }
      return nil
    }.value
    guard let accessToken,
      let url = URL(string: "https://www.googleapis.com/oauth2/v3/userinfo")
    else { return nil }
    var req = URLRequest(url: url)
    req.timeoutInterval = 8
    req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
    do {
      let (data, resp) = try await URLSession.shared.data(for: req)
      guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
        return nil
      }
      return data
    } catch {
      return nil
    }
  }

  static func fetchDisplayName(for email: String) async -> String? {
    guard let data = await fetchUserInfo(for: email) else { return nil }
    return parseDisplayName(from: data)
  }

  /// 下载 Google 头像原图数据（不带 token；非 https / 非图片 / 过大都丢弃）。
  static func fetchAvatar(for email: String) async -> Data? {
    guard let info = await fetchUserInfo(for: email), let url = parsePictureURL(from: info)
    else { return nil }
    var req = URLRequest(url: url)
    req.timeoutInterval = 8
    do {
      let (data, resp) = try await URLSession.shared.data(for: req)
      guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
        data.count < 2_000_000, NSImage(data: data) != nil
      else { return nil }
      return data
    } catch {
      return nil
    }
  }
}

enum AvatarStore {
  static var directory: URL? {
    FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
      .appendingPathComponent("agys/avatars", isDirectory: true)
  }

  private static func file(for email: String) -> URL? {
    let hash = SHA256.hash(data: Data(email.lowercased().utf8))
      .map { String(format: "%02x", $0) }.joined()
    return directory?.appendingPathComponent(hash + ".img")
  }

  static func load(for email: String) -> Data? {
    file(for: email).flatMap { try? Data(contentsOf: $0) }
  }

  static func save(_ data: Data, for email: String) {
    guard let dir = directory, let f = file(for: email) else { return }
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try? data.write(to: f, options: .atomic)
  }

  static func remove(for email: String) {
    if let f = file(for: email) { try? FileManager.default.removeItem(at: f) }
  }
}

struct ExternalPin: Equatable, Sendable {
  let email: String
  let modifiedAt: Date
}

enum ExternalPinStore {
  static var defaultURLs: [URL] {
    let home = FileManager.default.homeDirectoryForCurrentUser
    return [
      home.appendingPathComponent(".config/agys/pin"),
      home.appendingPathComponent(".config/agyx/pin"),
    ]
  }

  static var defaultURL: URL { defaultURLs[0] }

  static func read(from url: URL) -> ExternalPin? {
    guard let data = try? Data(contentsOf: url),
      let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
      let mtime = attrs[.modificationDate] as? Date
    else { return nil }
    let email = String(decoding: data, as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !email.isEmpty, email.contains("@") else { return nil }
    return ExternalPin(email: email, modifiedAt: mtime)
  }

  static func read(from urls: [URL] = defaultURLs) -> ExternalPin? {
    urls.compactMap { read(from: $0) }.max(by: { $0.modifiedAt < $1.modifiedAt })
  }
}

struct RunningCLISession: Identifiable, Equatable, Sendable {
  let pid: Int32
  let ppid: Int32
  let tty: String
  let startedAt: Date?
  let email: String?

  var id: Int32 { pid }

  var isConfirmedConflict: Bool {
    guard let email else { return false }
    return !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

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

  private struct SessionCacheKey: Hashable {
    let pid: Int32
    let startedAtSec: UInt64
  }

  private struct SessionCacheValue {
    let email: String?
    let definitive: Bool
  }

  private final class SessionEmailCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [SessionCacheKey: SessionCacheValue] = [:]

    func lookup(_ key: SessionCacheKey) -> SessionCacheValue? {
      lock.lock()
      defer { lock.unlock() }
      return entries[key]
    }

    func store(_ value: SessionCacheValue, for key: SessionCacheKey) {
      lock.lock()
      entries[key] = value
      lock.unlock()
    }

    func prune(keeping alivePIDs: Set<Int32>) {
      lock.lock()
      entries = entries.filter { alivePIDs.contains($0.key.pid) }
      lock.unlock()
    }
  }

  private static let emailCache = SessionEmailCache()
  static let logHeadReadLimit = 32_768
  private static let cliLogPathMarker = "/.gemini/antigravity-cli/log/"
  private static let logEmailMarkers = [
    "applyAuthResult: email=",
    "authenticated successfully as ",
  ]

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
    let dirs = [
      URL(fileURLWithPath: home).appendingPathComponent(".config/agys/run"),
      URL(fileURLWithPath: home).appendingPathComponent(".config/agyx/run"),
    ]
    var byPID: [Int32: String] = [:]
    var byPPID: [Int32: String] = [:]
    let dec = JSONDecoder()
    for dir in dirs {
      guard
        let urls = try? FileManager.default.contentsOfDirectory(
          at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
      else { continue }
      for url in urls where url.pathExtension == "json" {
        guard let data = try? Data(contentsOf: url),
          let meta = try? dec.decode(RunMetadata.self, from: data),
          let email = meta.email?.trimmingCharacters(in: .whitespacesAndNewlines),
          !email.isEmpty
        else { continue }
        if let child = meta.child { byPID[child] = email }
        if let parent = meta.pid { byPPID[parent] = email }
      }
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

  static func extractLoggedInEmail(fromLogData data: Data) -> String? {
    guard !data.isEmpty else { return nil }
    let text = String(decoding: data, as: UTF8.self)
    var bestMatch: (upperBound: String.Index, email: String)?
    for marker in logEmailMarkers {
      guard let range = text.range(of: marker, options: .backwards) else { continue }
      let suffix = text[range.upperBound...]
      let token = suffix.prefix { ch in
        ch != "," && !ch.isWhitespace && !ch.isNewline
      }
      let candidate = String(token).trimmingCharacters(in: .whitespacesAndNewlines)
      guard isValidEmail(candidate) else { continue }
      if bestMatch == nil || range.upperBound > bestMatch!.upperBound {
        bestMatch = (range.upperBound, candidate)
      }
    }
    return bestMatch?.email
  }

  static func extractLoggedInEmail(
    fromLogPath path: String,
    maxBytes: Int = logHeadReadLimit
  ) -> (email: String?, definitive: Bool) {
    guard let handle = FileHandle(forReadingAtPath: path) else { return (nil, false) }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount: max(0, maxBytes)) else { return (nil, false) }
    if let email = extractLoggedInEmail(fromLogData: data) {
      return (email, true)
    }
    return (nil, data.count >= maxBytes)
  }

  private static func isValidEmail(_ candidate: String) -> Bool {
    guard !candidate.isEmpty else { return false }
    let parts = candidate.split(separator: "@", omittingEmptySubsequences: false)
    guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return false }
    return parts[1].contains(".")
  }

  private static func processPath(forPID pid: Int32) -> String? {
    var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
    let len = proc_pidpath(pid, &buf, UInt32(buf.count))
    guard len > 0 else { return nil }
    return buf.withUnsafeBytes { raw in
      let ptr = raw.bindMemory(to: CChar.self).baseAddress!
      return String(cString: ptr)
    }
  }

  private static func openLogPath(forPID pid: Int32) -> String? {
    let infoSize = Int32(MemoryLayout<vnode_fdinfowithpath>.stride)
    for fd: Int32 in [1, 2] {
      var info = vnode_fdinfowithpath()
      let ret = proc_pidfdinfo(pid, fd, PROC_PIDFDVNODEPATHINFO, &info, infoSize)
      guard ret == infoSize else { continue }
      let path = withUnsafePointer(to: &info.pvip.vip_path) { ptr in
        ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) {
          String(cString: $0)
        }
      }
      if path.contains(cliLogPathMarker) {
        return path
      }
    }
    return nil
  }

  private static func processArgumentsContainHub(_ pid: Int32) -> Bool {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
      return false
    }
    var buf = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
      return false
    }
    let argc = buf.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
    guard argc > 1 else { return false }

    var idx = MemoryLayout<Int32>.size
    // Skip executable path
    while idx < size && buf[idx] != 0 { idx += 1 }
    // Skip padding null bytes before argv[0]
    while idx < size && buf[idx] == 0 { idx += 1 }

    var argIndex: Int32 = 0
    let maxCheckedArgs = min(argc, 16)
    while idx < size && argIndex < maxCheckedArgs {
      let start = idx
      while idx < size && buf[idx] != 0 { idx += 1 }
      if argIndex >= 1, start < idx,
        let arg = String(bytes: buf[start..<idx], encoding: .utf8),
        arg == "--hub" || arg.hasPrefix("--hub=")
      {
        return true
      }
      argIndex += 1
      idx += 1
    }
    return false
  }

  private static func ttyName(forDevice tdev: UInt32) -> String {
    guard tdev != 0, tdev != UInt32.max else { return "" }
    var buf = [CChar](repeating: 0, count: 64)
    guard devname_r(dev_t(bitPattern: tdev), mode_t(S_IFCHR), &buf, Int32(buf.count)) != nil else {
      return ""
    }
    let name = buf.withUnsafeBytes { raw in
      let ptr = raw.bindMemory(to: CChar.self).baseAddress!
      return String(cString: ptr)
    }
    return (name == "??" || name == "-") ? "" : name
  }

  private static func resolveProcessEmail(
    pid: Int32,
    ppid: Int32,
    startedAtSec: UInt64,
    knownEmailsByPID: [Int32: String],
    knownEmailsByPPID: [Int32: String]
  ) -> String? {
    if let known = (knownEmailsByPID[pid] ?? knownEmailsByPPID[ppid])?
      .trimmingCharacters(in: .whitespacesAndNewlines),
      !known.isEmpty
    {
      return known
    }
    let key = SessionCacheKey(pid: pid, startedAtSec: startedAtSec)
    if let cached = emailCache.lookup(key), cached.definitive {
      return cached.email
    }
    guard let logPath = openLogPath(forPID: pid) else { return nil }
    let extracted = extractLoggedInEmail(fromLogPath: logPath)
    if extracted.definitive {
      emailCache.store(
        SessionCacheValue(email: extracted.email, definitive: true), for: key)
    }
    return extracted.email
  }

  private static func scanWithLibproc(
    targetEmail: String,
    knownEmailsByPID: [Int32: String],
    knownEmailsByPPID: [Int32: String],
    selfPID: Int32 = ProcessInfo.processInfo.processIdentifier
  ) -> SwitchPreflight? {
    let estimatedCount = proc_listallpids(nil, 0)
    guard estimatedCount > 0 else { return nil }
    let capacity = Int(estimatedCount) + 128
    var pids = [Int32](repeating: 0, count: capacity)
    let actualCount = pids.withUnsafeMutableBytes { buf in
      proc_listallpids(buf.baseAddress, Int32(buf.count))
    }
    guard actualCount > 0 else { return nil }

    let target = targetEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    var seenPIDs = Set<Int32>()
    var aliveAGYPIDs = Set<Int32>()
    var desktopRunning = false
    var sessions: [RunningCLISession] = []
    var nameBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    let bsdInfoSize = Int32(MemoryLayout<proc_bsdinfo>.stride)

    for i in 0..<min(Int(actualCount), pids.count) {
      let pid = pids[i]
      guard pid > 0, seenPIDs.insert(pid).inserted else { continue }
      let nameLen = proc_name(pid, &nameBuf, UInt32(nameBuf.count))
      guard nameLen > 0 else { continue }
      let procName = nameBuf.withUnsafeBytes { raw in
        let ptr = raw.bindMemory(to: CChar.self).baseAddress!
        return String(cString: ptr)
      }

      if !desktopRunning,
        procName == "Antigravity" || procName.hasPrefix("language_server")
      {
        if let path = processPath(forPID: pid), isAntigravityDesktopProcess(path) {
          desktopRunning = true
        }
        continue
      }

      guard procName == "agy", pid != selfPID else { continue }
      if let path = processPath(forPID: pid), path.contains(".app/Contents/") {
        continue
      }
      if processArgumentsContainHub(pid) {
        continue
      }

      var bsd = proc_bsdinfo()
      guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, bsdInfoSize) == bsdInfoSize else {
        continue
      }
      aliveAGYPIDs.insert(pid)
      let ppid = Int32(bsd.pbi_ppid)
      let startedAtSec = bsd.pbi_start_tvsec
      let startedAt =
        startedAtSec > 0
        ? Date(timeIntervalSince1970: TimeInterval(startedAtSec))
        : nil

      let email = resolveProcessEmail(
        pid: pid,
        ppid: ppid,
        startedAtSec: startedAtSec,
        knownEmailsByPID: knownEmailsByPID,
        knownEmailsByPPID: knownEmailsByPPID
      )
      if let email, !target.isEmpty, email.lowercased() == target {
        continue
      }
      let tty = ttyName(forDevice: bsd.e_tdev)
      sessions.append(
        RunningCLISession(
          pid: pid, ppid: ppid, tty: tty, startedAt: startedAt, email: email))
    }

    emailCache.prune(keeping: aliveAGYPIDs)
    sessions.sort { lhs, rhs in
      switch (lhs.startedAt, rhs.startedAt) {
      case let (l?, r?) where l != r: return l < r
      case (_?, nil): return true
      case (nil, _?): return false
      default: return lhs.pid < rhs.pid
      }
    }
    return SwitchPreflight(antigravityRunning: desktopRunning, runningCLISessions: sessions)
  }

  static func preflightSwitch(targetEmail: String) async -> SwitchPreflight {
    await Task.detached(priority: .utility) {
      let meta = loadAgyxRunMetadata()
      if let nativeResult = scanWithLibproc(
        targetEmail: targetEmail,
        knownEmailsByPID: meta.byPID,
        knownEmailsByPPID: meta.byPPID)
      {
        return nativeResult
      }
      guard let output = runPS(["-axo", "pid=,ppid=,tty=,lstart=,args="]) else {
        return SwitchPreflight(antigravityRunning: false, runningCLISessions: [])
      }
      return inspectSwitchImpact(
        output, targetEmail: targetEmail,
        knownEmailsByPID: meta.byPID, knownEmailsByPPID: meta.byPPID)
    }.value
  }

  static func detectConflicting(targetEmail: String) async -> [RunningCLISession] {
    await Task.detached(priority: .utility) {
      let meta = loadAgyxRunMetadata()
      if let nativeResult = scanWithLibproc(
        targetEmail: targetEmail,
        knownEmailsByPID: meta.byPID,
        knownEmailsByPPID: meta.byPPID)
      {
        return nativeResult.runningCLISessions
      }
      guard let output = runPS(["-axo", "pid=,ppid=,tty=,lstart=,args="]) else { return [] }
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


/// 在用户登录 shell 里查找 agys / agyx。结果缓存；没找到时最多每 60 秒重试一次。
final class ShellCLILookup: @unchecked Sendable {
  static let shared = ShellCLILookup()
  private let lock = NSLock()
  private var found: String?
  private var lastAttempt: Date?

  var cachedPath: String? {
    lock.lock()
    defer { lock.unlock() }
    return found
  }

  func path() -> String? {
    lock.lock()
    if let found {
      lock.unlock()
      return found
    }
    if let lastAttempt, Date().timeIntervalSince(lastAttempt) < 60 {
      lock.unlock()
      return nil
    }
    lastAttempt = Date()
    lock.unlock()
    let result = Self.lookup()
    lock.lock()
    found = result
    lock.unlock()
    return result
  }

  static func parse(_ output: String, exists: (String) -> Bool) -> String? {
    for raw in output.split(whereSeparator: \.isNewline) {
      let line = raw.trimmingCharacters(in: .whitespaces)
      if line.hasPrefix("/"), exists(line) { return line }
    }
    return nil
  }

  private static func lookup() -> String? {
    let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
    let p = Process()
    p.executableURL = URL(fileURLWithPath: shell)
    p.arguments = ["-ilc", "command -v agys; command -v agyx"]
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    p.standardInput = FileHandle.nullDevice
    let done = DispatchSemaphore(value: 0)
    p.terminationHandler = { _ in done.signal() }
    do { try p.run() } catch { return nil }
    if done.wait(timeout: .now() + 4) == .timedOut {
      p.terminate()
      return nil
    }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    return parse(String(decoding: data, as: UTF8.self)) {
      FileManager.default.isExecutableFile(atPath: $0)
    }
  }
}

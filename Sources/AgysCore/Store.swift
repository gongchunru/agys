import Foundation

/// 用户可读的错误，命令行直接打印 message。
public struct AgysError: Error, LocalizedError, Equatable, Sendable {
  public let message: String
  public init(_ message: String) { self.message = message }
  public var errorDescription: String? { message }
}

/// 账号存储，与旧版 CLI 完全兼容：
/// - 账号列表：`~/.config/agys/accounts.json`（旧版 `~/.config/agyx/`），[{email, added, alias?}]
/// - 每个账号的 token：钥匙串 service=`agys`（旧版 `agyx`），account=邮箱
/// - agy 当前登录态：钥匙串 service=`gemini`，account=`antigravity`
public struct AgysStore: Sendable {
  public let directory: URL
  public let service: String

  public struct Entry: Equatable, Sendable {
    public let email: String
    public var alias: String
    public var added: String?
    public init(email: String, alias: String = "", added: String? = nil) {
      self.email = email
      self.alias = alias
      self.added = added
    }
  }

  public init(directory: URL, service: String) {
    self.directory = directory
    self.service = service
  }

  /// 真实用户目录（不跟随 $HOME，和旧版 CLI 一致）。
  public static var realHome: String {
    if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { return String(cString: dir) }
    return NSHomeDirectory()
  }

  /// 已有数据的目录：优先 agys，其次旧版 agyx。都没有返回 nil。
  public static func existing(home: String = realHome) -> AgysStore? {
    let base = URL(fileURLWithPath: home).appendingPathComponent(".config")
    for name in ["agys", "agyx"] {
      let dir = base.appendingPathComponent(name)
      if FileManager.default.fileExists(atPath: dir.appendingPathComponent("accounts.json").path) {
        return AgysStore(directory: dir, service: name)
      }
    }
    return nil
  }

  /// 读写用：没有数据时在 `~/.config/agys` 新建。
  public static func current(home: String = realHome) -> AgysStore {
    existing(home: home)
      ?? AgysStore(
        directory: URL(fileURLWithPath: home).appendingPathComponent(".config/agys"), service: "agys")
  }

  var accountsURL: URL { directory.appendingPathComponent("accounts.json") }
  public var runDirectory: URL { directory.appendingPathComponent("run") }

  // MARK: accounts.json

  public func entries() -> [Entry]? {
    guard let data = try? Data(contentsOf: accountsURL) else { return nil }
    return Self.parseEntries(data)
  }

  public static func parseEntries(_ data: Data) -> [Entry]? {
    guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
      return nil
    }
    return list.compactMap { item in
      guard let email = item["email"] as? String, !email.isEmpty else { return nil }
      return Entry(email: email, alias: (item["alias"] as? String) ?? "", added: item["added"] as? String)
    }
  }

  public static func encodeEntries(_ entries: [Entry]) throws -> Data {
    let list: [[String: Any]] = entries.map { e in
      var item: [String: Any] = ["email": e.email]
      if let added = e.added { item["added"] = added }
      if !e.alias.isEmpty { item["alias"] = e.alias }
      return item
    }
    return try JSONSerialization.data(withJSONObject: list, options: [.prettyPrinted, .sortedKeys])
  }

  public func save(_ entries: [Entry]) throws {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try Self.encodeEntries(entries).write(to: accountsURL, options: .atomic)
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: accountsURL.path)
  }

  // MARK: 查找

  /// ACCOUNT 可以是序号、邮箱、别名、唯一前缀，或 `next`（当前账号的下一个）。
  public func resolve(_ key: String) throws -> Entry {
    let list = entries() ?? []
    if let e = Self.resolve(key, in: list, active: activeEmail()) { return e }
    throw AgysError("no account matches \"\(key)\"")
  }

  public static func resolve(_ key: String, in entries: [Entry], active: String? = nil) -> Entry? {
    guard !entries.isEmpty else { return nil }
    if key.lowercased() == "next" {
      let i = active.flatMap { a in entries.firstIndex { $0.email.caseInsensitiveCompare(a) == .orderedSame } }
      return entries[((i ?? -1) + 1) % entries.count]
    }
    if let n = Int(key), n >= 1, n <= entries.count { return entries[n - 1] }
    let lower = key.lowercased()
    if let e = entries.first(where: {
      $0.email.lowercased() == lower || (!$0.alias.isEmpty && $0.alias.lowercased() == lower)
    }) {
      return e
    }
    let prefixed = entries.filter {
      $0.email.lowercased().hasPrefix(lower) || (!$0.alias.isEmpty && $0.alias.lowercased().hasPrefix(lower))
    }
    return prefixed.count == 1 ? prefixed[0] : nil
  }

  // MARK: 列表

  /// agy 当前登录的邮箱。
  public func activeEmail() -> String? {
    AgyCredential.read()?.email
  }

  public func listOutput() -> Data? {
    guard let entries = entries() else { return nil }
    return Self.formatList(entries, active: activeEmail())
  }

  /// 与旧版 `ls` 同格式："* 4  email  alias"，当前账号前缀 `*`。
  public static func formatList(_ entries: [Entry], active: String?) -> Data {
    let width = entries.map(\.email.count).max() ?? 0
    let lines = entries.enumerated().map { i, e -> String in
      let isActive = active.map { $0.caseInsensitiveCompare(e.email) == .orderedSame } == true
      let padded = e.email.padding(toLength: width + 2, withPad: " ", startingAt: 0)
      return "\(isActive ? "*" : " ") \(i + 1)  \(padded)\(e.alias)"
    }
    return Data((lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")).utf8)
  }

  // MARK: token

  public func token(for email: String) -> StoredToken? {
    Keychain.read(service: service, account: email).flatMap(Keychain.decodeJSON).flatMap(StoredToken.init)
  }

  public func saveToken(_ token: StoredToken, for email: String) throws {
    try Keychain.write(service: service, account: email, json: token.storeJSON())
  }

  // MARK: 增删改

  public func upsert(email: String, alias: String?) throws {
    var list = entries() ?? []
    if let i = list.firstIndex(where: { $0.email.caseInsensitiveCompare(email) == .orderedSame }) {
      if let alias { list[i].alias = alias }
    } else {
      list.append(Entry(email: email, alias: alias ?? "", added: Self.isoMillis(Date())))
    }
    try save(list)
  }

  public func setAlias(_ alias: String, for email: String) throws {
    var list = entries() ?? []
    guard let i = list.firstIndex(where: { $0.email == email }) else {
      throw AgysError("no account matches \"\(email)\"")
    }
    list[i].alias = alias
    try save(list)
  }

  public func remove(email: String) throws {
    var list = entries() ?? []
    list.removeAll { $0.email == email }
    try save(list)
    Keychain.delete(service: service, account: email)
  }

  public static func isoMillis(_ date: Date) -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    f.timeZone = TimeZone(identifier: "UTC")
    return f.string(from: date)
  }
}

/// 钥匙串里一个账号的 OAuth token（agys 条目格式）。
public struct StoredToken: Equatable, Sendable {
  public var accessToken: String
  public var refreshToken: String
  public var tokenType: String
  public var expiry: Date?
  public var expiresIn: Int
  /// agy 统一登录轨道的 token（签发给另一个 OAuth 客户端）
  public var unified = false

  public init(accessToken: String, refreshToken: String, tokenType: String = "Bearer", expiry: Date?, expiresIn: Int) {
    self.accessToken = accessToken
    self.refreshToken = refreshToken
    self.tokenType = tokenType
    self.expiry = expiry
    self.expiresIn = expiresIn
  }

  public init?(_ obj: [String: Any]) {
    guard let refresh = obj["refresh_token"] as? String, !refresh.isEmpty else { return nil }
    refreshToken = refresh
    accessToken = (obj["access_token"] as? String) ?? ""
    tokenType = (obj["token_type"] as? String) ?? "Bearer"
    expiry = Self.parseExpiry(obj["expiry"])
    expiresIn = (obj["expires_in"] as? Int) ?? 3599
    unified = (obj["unified"] as? Bool) ?? false
  }

  /// agys 条目格式：expiry 为 UTC 毫秒。
  public func storeJSON() -> [String: Any] {
    var obj: [String: Any] = [
      "access_token": accessToken, "refresh_token": refreshToken, "token_type": tokenType,
      "expiry": expiry.map(AgysStore.isoMillis) ?? "", "expires_in": expiresIn,
    ]
    if unified { obj["unified"] = true }
    return obj
  }

  /// agy 条目格式：expiry 为本地时区、微秒精度（与 agy 自己写的一致）。
  public func agyJSON() -> [String: Any] {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSSSSxxx"
    return [
      "access_token": accessToken, "refresh_token": refreshToken, "token_type": tokenType,
      "expiry": expiry.map(f.string) ?? "", "expires_in": expiresIn,
    ]
  }

  public var isFresh: Bool {
    guard !accessToken.isEmpty, let expiry else { return false }
    return expiry.timeIntervalSinceNow > 90
  }

  public static func parseExpiry(_ raw: Any?) -> Date? {
    guard let s = raw as? String, !s.isEmpty else { return nil }
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = f.date(from: s) { return d }
    f.formatOptions = [.withInternetDateTime]
    if let d = f.date(from: s) { return d }
    // Go 的纳秒/微秒精度：去掉小数部分再解析
    if let dot = s.firstIndex(of: "."),
      let tz = s[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" })
    {
      return f.date(from: String(s[..<dot]) + String(s[tz...]))
    }
    return nil
  }
}

/// agy 自己的登录态。
///
/// agy 有两条"轨道"，每条都是"钥匙串为主、文件兜底"（钥匙串写失败时 agy 改写文件并清掉钥匙串项，
/// 见 google-antigravity/antigravity-cli#2591）：
/// - 旧轨道：钥匙串 gemini/antigravity，文件 ~/.gemini/antigravity-cli/antigravity-oauth-token
/// - 统一登录（agy 1.5.30+ 的 `agy login`）：钥匙串 gemini/antigravity-unified，
///   文件 antigravity-oauth-token-unified；标记文件 ~/.gemini/antigravity-unified-session
///   （文件模式下为 antigravity-oauth-token-unified-session）存在时 agy 只读统一登录这条。
/// 做法与 yetone/magpie 648fbe7、stablyai/orca#67122 一致：切到旧轨道账号时写旧轨道并删标记，
/// 不删统一登录的 token。
public struct AgyCredential: Sendable {
  public static let service = "gemini"
  public static let account = "antigravity"
  public static let unifiedAccount = "antigravity-unified"

  public enum Slot: Sendable, Equatable { case legacy, unified }

  public let email: String?
  public let token: StoredToken?
  public let writerID: String?
  public let authMethod: String?
  public let unified: Bool
  /// agy 写的其他字段（如统一登录的 tier_display_name），同一账号重写时原样保留。
  public var extras: Data? = nil

  static let knownKeys: Set<String> = ["token", "auth_method", "id_token_email", "writer_id", "unified"]

  // MARK: 位置

  public struct Paths: Sendable {
    public let home: URL
    public init(home: URL) { self.home = home }
    public static var current: Paths { Paths(home: URL(fileURLWithPath: AgysStore.realHome)) }
    public var legacyFile: URL { home.appendingPathComponent(".gemini/antigravity-cli/antigravity-oauth-token") }
    public var unifiedFile: URL { URL(fileURLWithPath: legacyFile.path + "-unified") }
    public var desktopFlag: URL { home.appendingPathComponent(".gemini/antigravity-unified-session") }
    public var fileFlag: URL { URL(fileURLWithPath: legacyFile.path + "-unified-session") }
    func file(_ slot: Slot) -> URL { slot == .unified ? unifiedFile : legacyFile }
  }

  /// 钥匙串读写，测试时替换成内存实现。
  public struct Store: Sendable {
    public var read: @Sendable (_ account: String) -> String?
    public var write: @Sendable (_ account: String, _ json: [String: Any]) throws -> Void
    public static let system = Store(
      read: { Keychain.read(service: AgyCredential.service, account: $0) },
      write: { try Keychain.write(service: AgyCredential.service, account: $0, json: $1) })
  }

  static func keychainAccount(_ slot: Slot) -> String { slot == .unified ? unifiedAccount : account }

  /// AGY_UNIFIED_LOGIN 默认开启，设为 0/false/off/no 时 agy 不走统一登录。
  static func unifiedEnabled(_ env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
    guard let v = env["AGY_UNIFIED_LOGIN"]?.lowercased() else { return true }
    return !["0", "false", "off", "no"].contains(v)
  }

  /// agy 现在读哪条轨道：有标记文件就是统一登录。
  public static func activeSlot(paths: Paths = .current, env: [String: String] = ProcessInfo.processInfo.environment) -> Slot {
    guard unifiedEnabled(env) else { return .legacy }
    let fm = FileManager.default
    return fm.fileExists(atPath: paths.desktopFlag.path) || fm.fileExists(atPath: paths.fileFlag.path)
      ? .unified : .legacy
  }

  // MARK: 读

  /// agy 当前使用的登录态：标记在时先读统一登录（读不到再读旧轨道），否则只读旧轨道。
  public static func read(paths: Paths = .current, keychain: Store = .system,
                          env: [String: String] = ProcessInfo.processInfo.environment) -> AgyCredential? {
    switch activeSlot(paths: paths, env: env) {
    case .unified:
      return read(.unified, paths: paths, keychain: keychain) ?? read(.legacy, paths: paths, keychain: keychain)
    case .legacy:
      return read(.legacy, paths: paths, keychain: keychain)
    }
  }

  /// 一条轨道：先钥匙串，再兜底文件（与 agy 的顺序一致）。
  static func read(_ slot: Slot, paths: Paths, keychain: Store) -> AgyCredential? {
    if let raw = keychain.read(keychainAccount(slot)), let obj = Keychain.decodeJSON(raw) {
      return parse(obj, slot: slot)
    }
    return readFile(at: paths.file(slot), slot: slot)
  }

  static func readFile(at url: URL, slot: Slot = .legacy) -> AgyCredential? {
    guard let data = try? Data(contentsOf: url),
      let obj = Keychain.decodeJSON(String(decoding: data, as: UTF8.self))
    else { return nil }
    return parse(obj, slot: slot)
  }

  static func parse(_ obj: [String: Any], slot: Slot = .legacy) -> AgyCredential {
    let unified = (obj["unified"] as? Bool) ?? (slot == .unified)
    var token = (obj["token"] as? [String: Any]).flatMap(StoredToken.init)
    token?.unified = unified
    let rest = obj.filter { !knownKeys.contains($0.key) }
    return AgyCredential(
      email: obj["id_token_email"] as? String,
      token: token,
      writerID: obj["writer_id"] as? String,
      authMethod: obj["auth_method"] as? String,
      unified: unified,
      extras: rest.isEmpty ? nil : try? JSONSerialization.data(withJSONObject: rest))
  }

  // MARK: 写

  /// 写入 agy 登录态：沿用同一轨道上已有的 writer_id / auth_method（默认 consumer）。
  public static func json(email: String, token: StoredToken, previous: AgyCredential?) -> [String: Any] {
    var obj: [String: Any] = [:]
    if let prev = previous, let e = prev.email, e.caseInsensitiveCompare(email) == .orderedSame,
      let data = prev.extras, let rest = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    {
      obj = rest
    }
    obj.merge([
      "token": token.agyJSON(),
      "auth_method": previous?.authMethod ?? "consumer",
      "id_token_email": email,
    ]) { $1 }
    if let w = previous?.writerID { obj["writer_id"] = w }
    if token.unified { obj["unified"] = true }
    return obj
  }

  /// 按 token 所属轨道写入，再调整标记文件让 agy 读这条轨道。
  public static func write(email: String, token: StoredToken, paths: Paths = .current, keychain: Store = .system) throws {
    let slot: Slot = token.unified ? .unified : .legacy
    let previous = read(slot, paths: paths, keychain: keychain)
    let obj = json(email: email, token: token, previous: previous)
    let file = paths.file(slot)
    let fileExists = FileManager.default.fileExists(atPath: file.path)
    let keychainExists = keychain.read(keychainAccount(slot)) != nil
    switch slot {
    case .legacy:
      // 已实测：钥匙串无此项时 agy 会读兜底文件
      if fileExists || !keychainExists { try writeFile(at: file, json: obj) }
      if keychainExists { try keychain.write(account, obj) }
      for flag in [paths.desktopFlag, paths.fileFlag] {
        do { try FileManager.default.removeItem(at: flag) } catch CocoaError.fileNoSuchFile {
        } catch {
          throw AgysError("agy would keep using its unified sign-in: cannot remove \(flag.path)")
        }
      }
    case .unified:
      // 桌面模式下 agy 以钥匙串为主
      if keychainExists || !fileExists { try keychain.write(unifiedAccount, obj) }
      if fileExists { try writeFile(at: file, json: obj) }
      let fm = FileManager.default
      if !fm.fileExists(atPath: paths.desktopFlag.path), !fm.fileExists(atPath: paths.fileFlag.path) {
        try fm.createDirectory(at: paths.desktopFlag.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard fm.createFile(atPath: paths.desktopFlag.path, contents: Data(), attributes: [.posixPermissions: 0o600])
        else { throw AgysError("failed to create \(paths.desktopFlag.path)") }
      }
    }
  }

  /// 原子写入，权限 600（与 agy 自己创建的一致）。
  static func writeFile(at url: URL, json: [String: Any]) throws {
    let fm = FileManager.default
    let dir = url.deletingLastPathComponent()
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let data = try JSONSerialization.data(withJSONObject: json, options: [.withoutEscapingSlashes])
    let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).agys-\(getpid())")
    guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
      throw AgysError("failed to write \(url.path)")
    }
    if rename(tmp.path, url.path) != 0 {
      try? fm.removeItem(at: tmp)
      throw AgysError("failed to write \(url.path)")
    }
    guard readFile(at: url) != nil else { throw AgysError("failed to verify \(url.path)") }
  }
}

// MARK: - Keychain（经 /usr/bin/security，与旧版 CLI 创建的条目权限一致）

public enum Keychain {
  static let tool = "/usr/bin/security"

  public static func read(service: String, account: String) -> String? {
    let r = run(["find-generic-password", "-s", service, "-a", account, "-w"])
    guard r.status == 0 else { return nil }
    let s = String(decoding: r.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    return s.isEmpty ? nil : s
  }

  /// 写入 go-keyring-base64 格式。密文经 `security -i` 的标准输入传入，不出现在进程参数里。
  public static func write(service: String, account: String, json: [String: Any]) throws {
    let data = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
    let secret = "go-keyring-base64:" + data.base64EncodedString()
    for v in [service, account] where v.contains(where: { "\"' \\\n".contains($0) }) {
      throw AgysError("unsupported character in keychain name \(v)")
    }
    let cmd = "add-generic-password -U -s \(service) -a \(account) -l \(service) -w \(secret)\n"
    let r = run(["-i"], stdin: Data(cmd.utf8))
    guard r.status == 0, read(service: service, account: account) == secret else {
      throw AgysError("failed to write keychain item \(service)/\(account)")
    }
  }

  public static func delete(service: String, account: String) {
    _ = run(["delete-generic-password", "-s", service, "-a", account])
  }

  /// 兼容 go-keyring-base64、hex 编码 JSON 和明文 JSON。
  public static func decodeJSON(_ raw: String) -> [String: Any]? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    var candidates: [Data] = [Data(trimmed.utf8)]
    let prefix = "go-keyring-base64:"
    if trimmed.hasPrefix(prefix), let d = Data(base64Encoded: String(trimmed.dropFirst(prefix.count))) {
      candidates.insert(d, at: 0)
    }
    if !trimmed.isEmpty, trimmed.count % 2 == 0, trimmed.allSatisfy(\.isHexDigit), let d = hex(trimmed) {
      candidates.insert(d, at: 0)
    }
    for d in candidates {
      if let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] { return obj }
    }
    return nil
  }

  private static func hex(_ s: String) -> Data? {
    var bytes = [UInt8]()
    var i = s.startIndex
    while i < s.endIndex {
      let j = s.index(i, offsetBy: 2)
      guard let b = UInt8(s[i..<j], radix: 16) else { return nil }
      bytes.append(b)
      i = j
    }
    return Data(bytes)
  }

  private static func run(_ args: [String], stdin: Data? = nil) -> (status: Int32, out: Data) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = args
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    let inPipe = Pipe()
    p.standardInput = stdin == nil ? FileHandle.nullDevice : inPipe
    do { try p.run() } catch { return (-1, Data()) }
    if let stdin {
      inPipe.fileHandleForWriting.write(stdin)
      try? inPipe.fileHandleForWriting.close()
    }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, data)
  }
}

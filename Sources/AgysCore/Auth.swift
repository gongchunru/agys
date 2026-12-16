import CryptoKit
import Foundation
import Network

public struct OAuthClient: Equatable, Sendable {
  public let id: String
  public let secret: String
  public init(id: String, secret: String) {
    self.id = id
    self.secret = secret
  }
}

/// 本机 agy 程序：路径、版本、内置的 OAuth 客户端候选。
public enum AgyLocator {
  public static func binary(home: String = AgysStore.realHome) -> String? {
    let fm = FileManager.default
    var candidates = ["\(home)/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
    if let path = ProcessInfo.processInfo.environment["PATH"] {
      candidates += path.split(separator: ":").map { "\($0)/agy" }
    }
    for c in candidates where fm.isExecutableFile(atPath: c) {
      return (c as NSString).resolvingSymlinksInPath
    }
    return nil
  }

  /// `agy --version`，用于请求头；拿不到时用一个已验证可用的版本号。
  public static func version(binary: String?) -> String {
    let fallback = "1.5.31"
    guard let binary else { return fallback }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: binary)
    p.arguments = ["--version"]
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    p.standardInput = FileHandle.nullDevice
    let done = DispatchSemaphore(value: 0)
    p.terminationHandler = { _ in done.signal() }
    do { try p.run() } catch { return fallback }
    if done.wait(timeout: .now() + 3) == .timedOut {
      p.terminate()
      return fallback
    }
    let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    return parseVersion(text) ?? fallback
  }

  public static func parseVersion(_ text: String) -> String? {
    guard let r = text.range(of: #"\d+\.\d+\.\d+"#, options: .regularExpression) else { return nil }
    return String(text[r])
  }

  public static func userAgent(version: String) -> String {
    #if arch(arm64)
      let arch = "arm64"
    #else
      let arch = "x86_64"
    #endif
    return "antigravity/cli/\(version) (aidev_client; os_type=darwin; arch=\(arch); auth_method=consumer)"
  }

  /// 从 agy 程序里找出所有候选 client_id / client_secret（真正的一对要靠 token 接口验证）。
  public static func clientCandidates(in data: Data) -> (ids: [String], secrets: [String]) {
    var ids: [String] = []
    var secrets: [String] = []
    let suffix = Data(".apps.googleusercontent.com".utf8)
    let isDigit: (UInt8) -> Bool = { $0 >= 0x30 && $0 <= 0x39 }
    let isHash: (UInt8) -> Bool = { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x7A) }
    var from = data.startIndex
    while let r = data.range(of: suffix, in: from..<data.endIndex) {
      from = r.upperBound
      // 形如 <项目号>-<哈希>.apps.googleusercontent.com：先往回取哈希，再取 '-'，再取数字
      var h = r.lowerBound
      while h > data.startIndex, isHash(data[h - 1]) { h -= 1 }
      guard r.lowerBound - h >= 20, h > data.startIndex, data[h - 1] == 0x2D else { continue }
      var d = h - 1
      while d > data.startIndex, isDigit(data[d - 1]) { d -= 1 }
      guard (h - 1) - d >= 6 else { continue }
      let tail = String(decoding: data[(h - 1)..<r.upperBound], as: UTF8.self)
      let number = String(decoding: data[d..<(h - 1)], as: UTF8.self)
      // 前面可能紧挨着别的数字；项目号通常 12 位，两种都列为候选
      var variants = [number]
      if number.count > 12 { variants.append(String(number.suffix(12))) }
      for v in variants where !ids.contains(v + tail) { ids.append(v + tail) }
    }
    let marker = Data("GOCSPX-".utf8)
    let secretChar: (UInt8) -> Bool = {
      ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x2D
        || $0 == 0x5F
    }
    from = data.startIndex
    while let r = data.range(of: marker, in: from..<data.endIndex) {
      from = r.upperBound
      let end = data.index(r.upperBound, offsetBy: 28, limitedBy: data.endIndex) ?? data.endIndex
      let body = data[r.upperBound..<end]
      guard body.count == 28, body.allSatisfy(secretChar) else { continue }
      let secret = String(decoding: data[r.lowerBound..<end], as: UTF8.self)
      if !secrets.contains(secret) { secrets.append(secret) }
    }
    return (ids, secrets)
  }
}

/// token 刷新、OAuth 客户端、浏览器登录。
public actor AuthService {
  public static let shared = AuthService()

  private var accessTokens: [String: (token: String, expiry: Date)] = [:]
  private var client: OAuthClient?
  /// 统一登录 token 的客户端（与普通账号的不同）；nil 表示还没找，.some(nil) 表示找过没找到。
  private var unifiedClient: OAuthClient??

  public init() {}

  // MARK: access token

  /// 拿到可用的 access token；过期就刷新，并写回钥匙串（与旧版 CLI 行为一致）。
  public func accessToken(email: String, store: AgysStore, forceRefresh: Bool = false) async throws -> String {
    if !forceRefresh, let cached = accessTokens[email], cached.expiry.timeIntervalSinceNow > 90 {
      return cached.token
    }
    guard var tok = store.token(for: email) else {
      throw AgysError("no saved token for \(email); run `agys add` or `agys import`")
    }
    if !forceRefresh, tok.isFresh, let exp = tok.expiry {
      accessTokens[email] = (tok.accessToken, exp)
      return tok.accessToken
    }
    if tok.unified, let adopted = Self.adoptFromAgy(email: email, token: tok) {
      // 统一登录的 token 由 agy 自己续期：agy 正在用这个账号且它手里的更新时直接采用
      try? store.saveToken(adopted, for: email)
      accessTokens[email] = (adopted.accessToken, adopted.expiry ?? Date().addingTimeInterval(3000))
      return adopted.accessToken
    }
    let c = tok.unified
      ? try await unifiedOAuthClient(store: store, refreshToken: tok.refreshToken)
      : try await oauthClient(store: store)
    let fresh = try await Self.refresh(tok.refreshToken, client: c)
    tok.accessToken = fresh.accessToken
    tok.expiry = fresh.expiry
    tok.expiresIn = fresh.expiresIn
    if let rt = fresh.refreshToken, !rt.isEmpty { tok.refreshToken = rt }
    try? store.saveToken(tok, for: email)
    accessTokens[email] = (tok.accessToken, tok.expiry ?? Date().addingTimeInterval(3000))
    return tok.accessToken
  }

  /// 刷新后的完整 token（切号写入 agy 时用）。
  public func freshToken(email: String, store: AgysStore) async throws -> StoredToken {
    _ = try await accessToken(email: email, store: store)
    guard let tok = store.token(for: email) else { throw AgysError("no saved token for \(email)") }
    if tok.isFresh { return tok }
    _ = try await accessToken(email: email, store: store, forceRefresh: true)
    return store.token(for: email) ?? tok
  }

  public func invalidate(email: String) { accessTokens[email] = nil }

  /// agy 当前登录的就是这个账号、且它的 token 仍有效时，取 agy 的。
  static func adoptFromAgy(email: String, token: StoredToken) -> StoredToken? {
    guard let cred = AgyCredential.read(), let e = cred.email,
      e.caseInsensitiveCompare(email) == .orderedSame,
      var t = cred.token, t.isFresh
    else { return nil }
    t.unified = token.unified
    return t
  }

  /// 统一登录 token 的 OAuth 客户端：先读缓存，没有就在 agy 程序的候选里用这个 refresh token 试出来。
  /// 试不出来时（Google 只允许 agy 自己续期）给出明确提示，并在本进程内不再重试。
  func unifiedOAuthClient(store: AgysStore, refreshToken: String) async throws -> OAuthClient {
    let notFound = AgysError(
      "this account signed in with agy's new unified login, which agys cannot renew; "
        + "run `agy` with this account once (it renews the token), then retry")
    if let cached = unifiedClient {
      guard let cached else { throw notFound }
      return cached
    }
    if let raw = Keychain.read(service: store.service, account: "__client_unified__"),
      let obj = Keychain.decodeJSON(raw),
      let id = obj["client_id"] as? String, let secret = obj["client_secret"] as? String
    {
      let c = OAuthClient(id: id, secret: secret)
      unifiedClient = .some(c)
      return c
    }
    let legacy = try? await oauthClient(store: store)
    let candidates = Self.allCandidates().filter { $0 != legacy }
    for c in candidates where (try? await Self.refresh(refreshToken, client: c)) != nil {
      unifiedClient = .some(c)
      try? Keychain.write(service: store.service, account: "__client_unified__",
                          json: ["client_id": c.id, "client_secret": c.secret])
      return c
    }
    unifiedClient = .some(nil)
    throw notFound
  }

  public struct Refreshed: Sendable {
    public let accessToken: String
    public let refreshToken: String?
    public let expiry: Date
    public let expiresIn: Int
    public let idToken: String?
  }

  public static func refresh(_ refreshToken: String, client: OAuthClient) async throws -> Refreshed {
    try await tokenRequest([
      "client_id": client.id, "client_secret": client.secret,
      "refresh_token": refreshToken, "grant_type": "refresh_token",
    ])
  }

  static func tokenRequest(_ form: [String: String]) async throws -> Refreshed {
    var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
    req.httpMethod = "POST"
    req.timeoutInterval = 20
    req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    var comps = URLComponents()
    comps.queryItems = form.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
    let body = (comps.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
    req.httpBody = Data(body.utf8)
    let (data, resp) = try await URLSession.shared.data(for: req)
    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(code),
      let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      let access = obj["access_token"] as? String
    else {
      throw AgysError("token request failed: HTTP \(code): \(String(decoding: data.prefix(400), as: UTF8.self))")
    }
    let ttl = (obj["expires_in"] as? Int) ?? 3599
    return Refreshed(
      accessToken: access, refreshToken: obj["refresh_token"] as? String,
      expiry: Date().addingTimeInterval(TimeInterval(ttl)), expiresIn: ttl,
      idToken: obj["id_token"] as? String)
  }

  // MARK: OAuth 客户端

  public func oauthClient(store: AgysStore) async throws -> OAuthClient {
    if let client { return client }
    if let raw = Keychain.read(service: store.service, account: "__client__"),
      let obj = Keychain.decodeJSON(raw),
      let id = obj["client_id"] as? String, let secret = obj["client_secret"] as? String
    {
      let c = OAuthClient(id: id, secret: secret)
      client = c
      return c
    }
    guard let c = try await discoverClient(store: store) else {
      throw AgysError("could not find agy's OAuth client; install agy and sign in once (`agy`), then retry")
    }
    client = c
    return c
  }

  /// 没有缓存时：从 agy 程序提取候选，用现成的 refresh token 试出正确的一对，并缓存到钥匙串。
  private func discoverClient(store: AgysStore) async throws -> OAuthClient? {
    guard let bin = AgyLocator.binary(),
      let data = try? Data(contentsOf: URL(fileURLWithPath: bin), options: .alwaysMapped)
    else { return nil }
    let (ids, secrets) = AgyLocator.clientCandidates(in: data)
    var tokens: [String] = []
    // 只用旧轨道的 token 验证：统一登录的 token 属于另一个客户端
    if let t = AgyCredential.read()?.token, !t.unified { tokens.append(t.refreshToken) }
    for e in store.entries() ?? [] {
      if let t = store.token(for: e.email), !t.unified { tokens.append(t.refreshToken) }
      if tokens.count >= 2 { break }
    }
    let ordered = Self.regularFirst(ids)
    if let rt = tokens.first,
      let c = await Self.findWorkingClient(ids: ordered, secrets: secrets, refreshToken: rt)
    {
      Self.cacheClient(c, binary: bin, store: store)
      return c
    }
    // 新机器上没有可用的普通 token（比如只用 `agy login` 统一登录过）：按指纹认出普通客户端，再验证 secret
    for id in ordered where Self.fingerprint(id) == Self.regularClientFingerprint {
      for secret in secrets {
        let c = OAuthClient(id: id, secret: secret)
        if await Self.pairIsValid(c) {
          Self.cacheClient(c, binary: bin, store: store)
          return c
        }
      }
    }
    return nil
  }

  /// 普通（旧轨道）客户端 id 的 SHA-256 前 16 位。agy 程序里有 7 个客户端 id，
  /// 统一登录用的是另一个，它的 token 查额度只返回"All Models"（已实测），所以 agys 固定用普通客户端。
  static let regularClientFingerprint = "bf00c418024ba6bf"

  static func fingerprint(_ id: String) -> String {
    SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined().prefix(16).description
  }

  static func regularFirst(_ ids: [String], fingerprint fp: String = regularClientFingerprint) -> [String] {
    ids.filter { fingerprint($0) == fp } + ids.filter { fingerprint($0) != fp }
  }

  /// 不用真实 token 验证一对 id/secret：配对正确时 Google 对假 refresh token 回 invalid_grant，secret 不对回 invalid_client。
  static func pairIsValid(_ c: OAuthClient) async -> Bool {
    do {
      _ = try await tokenRequest([
        "client_id": c.id, "client_secret": c.secret,
        "refresh_token": "1//0-agys-probe-invalid", "grant_type": "refresh_token",
      ])
      return true
    } catch let e as AgysError {
      return e.message.contains("invalid_grant")
    } catch {
      return false
    }
  }

  static func cacheClient(_ c: OAuthClient, binary: String, store: AgysStore) {
    let attrs = try? FileManager.default.attributesOfItem(atPath: binary)
    var obj: [String: Any] = ["client_id": c.id, "client_secret": c.secret]
    if let size = attrs?[.size] as? Int { obj["bin_size"] = size }
    if let m = attrs?[.modificationDate] as? Date { obj["bin_mtime"] = Int(m.timeIntervalSince1970) }
    try? Keychain.write(service: store.service, account: "__client__", json: obj)
  }

  /// 逐对尝试刷新 token：refresh token 只认签发它的客户端，第一对成功的就是 agy 用的。
  public static func findWorkingClient(ids: [String], secrets: [String], refreshToken: String) async -> OAuthClient? {
    for id in ids {
      for secret in secrets {
        let c = OAuthClient(id: id, secret: secret)
        if (try? await refresh(refreshToken, client: c)) != nil { return c }
      }
    }
    return nil
  }

  /// 没有任何 refresh token 可用于验证时，返回全部候选（登录时用授权码逐个试）。
  public static func allCandidates() -> [OAuthClient] {
    guard let bin = AgyLocator.binary(),
      let data = try? Data(contentsOf: URL(fileURLWithPath: bin), options: .alwaysMapped)
    else { return [] }
    let (ids, secrets) = AgyLocator.clientCandidates(in: data)
    return ids.flatMap { id in secrets.map { OAuthClient(id: id, secret: $0) } }
  }

  // MARK: 浏览器登录（loopback + PKCE）

  public static let scopes = [
    "openid", "email", "profile",
    "https://www.googleapis.com/auth/cloud-platform",
    "https://www.googleapis.com/auth/aicode",
    "https://www.googleapis.com/auth/cclog",
    "https://www.googleapis.com/auth/experimentsandconfigs",
  ]

  public struct LoginResult: Sendable {
    public let email: String
    public let token: StoredToken
  }

  /// 打开浏览器登录 Google 账号；`openURL` 为 nil 时只把链接交给 `printURL`。
  public func login(
    store: AgysStore, hint: String?, openBrowser: Bool, printURL: @Sendable (URL) -> Void
  ) async throws -> LoginResult {
    let known = try? await oauthClient(store: store)
    let all = Self.allCandidates()
    let candidates = known.map { [$0] }
      ?? Self.regularFirst(all.map(\.id)).reduce(into: [OAuthClient]()) { acc, id in
        if !acc.contains(where: { $0.id == id }) { acc += all.filter { $0.id == id } }
      }
    guard let first = candidates.first else {
      throw AgysError("could not find agy's OAuth client; install agy first")
    }
    let verifier = Self.randomURLSafe(48)
    let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
    let state = Self.randomURLSafe(24)
    let server = try LoopbackServer()
    let redirect = "http://127.0.0.1:\(server.port)"
    var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    var items = [
      URLQueryItem(name: "client_id", value: first.id),
      URLQueryItem(name: "redirect_uri", value: redirect),
      URLQueryItem(name: "response_type", value: "code"),
      URLQueryItem(name: "scope", value: Self.scopes.joined(separator: " ")),
      URLQueryItem(name: "code_challenge", value: challenge),
      URLQueryItem(name: "code_challenge_method", value: "S256"),
      URLQueryItem(name: "state", value: state),
      URLQueryItem(name: "access_type", value: "offline"),
      URLQueryItem(name: "prompt", value: "consent select_account"),
    ]
    if let hint, !hint.isEmpty { items.append(URLQueryItem(name: "login_hint", value: hint)) }
    comps.queryItems = items
    let url = comps.url!
    printURL(url)
    if openBrowser {
      let p = Process()
      p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
      p.arguments = [url.absoluteString]
      try? p.run()
    }
    let callback = try await server.waitForCallback(timeout: 300)
    guard callback.state == state else { throw AgysError("sign-in state mismatch") }
    if let err = callback.error { throw AgysError("sign-in failed: \(err)") }
    guard let code = callback.code else { throw AgysError("sign-in returned no code") }

    var lastError: Error = AgysError("token exchange failed")
    // 授权码绑定 client_id，只能用同一个 id 去换；secret 不确定时逐个试
    for c in candidates where c.id == first.id {
      do {
        let r = try await Self.tokenRequest([
          "client_id": c.id, "client_secret": c.secret, "code": code,
          "code_verifier": verifier, "grant_type": "authorization_code", "redirect_uri": redirect,
        ])
        guard let rt = r.refreshToken else { throw AgysError("Google returned no refresh token") }
        guard let email = Self.email(fromIDToken: r.idToken) else {
          throw AgysError("could not read the account email from Google's response")
        }
        if known == nil, let bin = AgyLocator.binary() { Self.cacheClient(c, binary: bin, store: store) }
        client = c
        let tok = StoredToken(
          accessToken: r.accessToken, refreshToken: rt, expiry: r.expiry, expiresIn: r.expiresIn)
        return LoginResult(email: email, token: tok)
      } catch {
        lastError = error
        // 授权码只能用一次；client_id 不对时 Google 不会消耗它，可以换下一对
        guard "\(error)".contains("invalid_client") || "\(error)".contains("unauthorized_client") else { break }
      }
    }
    throw lastError
  }

  static func email(fromIDToken token: String?) -> String? {
    guard let token else { return nil }
    let parts = token.split(separator: ".")
    guard parts.count >= 2 else { return nil }
    var b64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while b64.count % 4 != 0 { b64 += "=" }
    guard let data = Data(base64Encoded: b64),
      let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    else { return nil }
    return obj["email"] as? String
  }

  static func randomURLSafe(_ bytes: Int) -> String {
    var b = [UInt8](repeating: 0, count: bytes)
    _ = SecRandomCopyBytes(kSecRandomDefault, bytes, &b)
    return Data(b).base64URL
  }
}

extension Data {
  var base64URL: String {
    base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }
}

/// 只监听 127.0.0.1 的一次性回调服务器。
final class LoopbackServer: @unchecked Sendable {
  struct Callback: Sendable {
    let code: String?
    let state: String?
    let error: String?
  }

  private let listener: NWListener
  let port: UInt16
  private let lock = NSLock()
  private var continuation: CheckedContinuation<Callback, Error>?
  private var finished = false

  init() throws {
    let params = NWParameters.tcp
    params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
    listener = try NWListener(using: params)
    let ready = DispatchSemaphore(value: 0)
    listener.stateUpdateHandler = { state in
      if case .ready = state { ready.signal() }
      if case .failed = state { ready.signal() }
    }
    listener.newConnectionHandler = { _ in }
    listener.start(queue: .global())
    _ = ready.wait(timeout: .now() + 5)
    guard let p = listener.port?.rawValue, p != 0 else {
      listener.cancel()
      throw AgysError("could not start the local sign-in callback server")
    }
    port = p
  }

  func waitForCallback(timeout: TimeInterval) async throws -> Callback {
    defer { listener.cancel() }
    return try await withCheckedThrowingContinuation { cont in
      lock.lock()
      continuation = cont
      lock.unlock()
      listener.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
      DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
        self?.finish(.failure(AgysError("sign-in timed out")))
      }
    }
  }

  private func handle(_ conn: NWConnection) {
    conn.start(queue: .global())
    conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, _ in
      guard let self else { return }
      let request = String(decoding: data ?? Data(), as: UTF8.self)
      let line = request.split(separator: "\r\n").first.map(String.init) ?? ""
      let path = line.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
      let items = URLComponents(string: "http://127.0.0.1\(path)")?.queryItems ?? []
      let value = { (name: String) in items.first { $0.name == name }?.value }
      guard value("code") != nil || value("error") != nil else {
        conn.send(content: Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8),
          completion: .contentProcessed { _ in conn.cancel() })
        return
      }
      let ok = value("code") != nil
      let html = ok
        ? "<html><body style=\"font-family:-apple-system;padding:40px\"><h2>agys: signed in</h2><p>You can close this tab and return to the terminal or the app.</p></body></html>"
        : "<html><body style=\"font-family:-apple-system;padding:40px\"><h2>agys: sign-in failed</h2></body></html>"
      let body = Data(html.utf8)
      let head = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
      conn.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in conn.cancel() })
      self.finish(.success(Callback(code: value("code"), state: value("state"), error: value("error"))))
    }
  }

  private func finish(_ result: Result<Callback, Error>) {
    lock.lock()
    guard !finished, let cont = continuation else {
      lock.unlock()
      return
    }
    finished = true
    continuation = nil
    lock.unlock()
    cont.resume(with: result)
  }
}

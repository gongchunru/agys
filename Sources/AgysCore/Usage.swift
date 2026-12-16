import Foundation

/// 额度查询：与 agy 用同样的接口和请求头。
public enum Usage {
  static let base = "https://daily-cloudcode-pa.googleapis.com/v1internal:"

  public struct Result: Sendable {
    public let email: String
    public let tier: String?
    /// 接口原样返回的 groups（JSON 数组）
    public let groupsJSON: Data
  }

  /// 单个账号；401 时强制刷新 token 再试一次。
  public static func fetch(email: String, store: AgysStore, auth: AuthService = .shared) async throws -> Result {
    var access = try await auth.accessToken(email: email, store: store)
    do {
      return try await fetch(email: email, access: access)
    } catch let e as HTTPFailure where e.code == 401 {
      await auth.invalidate(email: email)
      access = try await auth.accessToken(email: email, store: store, forceRefresh: true)
      return try await fetch(email: email, access: access)
    }
  }

  struct HTTPFailure: Error, Sendable {
    let code: Int
    let body: String
  }

  static func fetch(email: String, access: String) async throws -> Result {
    let ua = await UserAgentCache.shared.value()
    // 会员等级拿不到不算失败，额度才是主数据
    let tier = (try? await post("loadCodeAssist", ["metadata": ["ideType": "ANTIGRAVITY"]], access: access, ua: ua))
      .flatMap(tierName)
    let quota: Any
    do {
      quota = try await post("retrieveUserQuotaSummary", [String: Any](), access: access, ua: ua)
    } catch let e as HTTPFailure where e.code != 401 {
      throw AgysError("usage failed for \(email): HTTP \(e.code): \(e.body)")
    }
    let groups = ((quota as? [String: Any])?["groups"] as? [Any]) ?? []
    return Result(email: email, tier: tier, groupsJSON: try JSONSerialization.data(withJSONObject: groups))
  }

  public static func tierName(from loadCodeAssist: Any) -> String? {
    guard let obj = loadCodeAssist as? [String: Any] else { return nil }
    let paid = (obj["paidTier"] as? [String: Any])?["name"] as? String
    let current = (obj["currentTier"] as? [String: Any])?["name"] as? String
    return [paid, current].compactMap { $0 }.first { !$0.isEmpty }
  }

  static func post(_ method: String, _ body: Any, access: String, ua: String) async throws -> Any {
    var req = URLRequest(url: URL(string: base + method)!)
    req.httpMethod = "POST"
    req.timeoutInterval = 20
    req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue(ua, forHTTPHeaderField: "User-Agent")
    req.httpBody = try JSONSerialization.data(withJSONObject: body)
    let (data, resp) = try await URLSession.shared.data(for: req)
    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(code) else {
      throw HTTPFailure(code: code, body: String(decoding: data.prefix(2000), as: UTF8.self))
    }
    return try JSONSerialization.jsonObject(with: data)
  }

  /// 与旧版 `usage --json` 同结构：[{email, tier, groups}]。
  public static func json(_ results: [Result]) throws -> Data {
    let list: [[String: Any]] = try results.map { r in
      var item: [String: Any] = ["email": r.email]
      if let tier = r.tier { item["tier"] = tier }
      item["groups"] = try JSONSerialization.jsonObject(with: r.groupsJSON)
      return item
    }
    return try JSONSerialization.data(withJSONObject: list, options: [.prettyPrinted, .sortedKeys])
  }

  /// 终端里的可读格式（与旧版一致）。
  public static func text(_ r: Result, active: Bool, now: Date = Date()) -> String {
    var lines = ["\(active ? "●" : "○") \(r.email)  \(r.tier ?? "")"]
    let groups = (try? JSONSerialization.jsonObject(with: r.groupsJSON)) as? [[String: Any]] ?? []
    let names = groups.map { shortName(($0["displayName"] as? String) ?? "") }
    let width = names.map(\.count).max() ?? 0
    for (g, name) in zip(groups, names) {
      let buckets = (g["buckets"] as? [[String: Any]]) ?? []
      for (i, b) in buckets.enumerated() {
        let label = (i == 0 ? name : "").padding(toLength: width, withPad: " ", startingAt: 0)
        let window = ((b["window"] as? String) ?? "").padding(toLength: 6, withPad: " ", startingAt: 0)
        let frac = max(0, min(1, (b["remainingFraction"] as? Double) ?? 0))
        let filled = Int((frac * 28).rounded())
        let bar = String(repeating: "#", count: filled) + String(repeating: ".", count: 28 - filled)
        let pct = String(format: "%3d%%", Int((frac * 100).rounded()))
        let reset = (b["resetTime"] as? String).flatMap(StoredToken.parseExpiry).map { "resets in " + span($0.timeIntervalSince(now)) } ?? "full"
        lines.append("   \(label)  \(window)  [\(bar)] \(pct)  \(frac >= 1 ? "full" : reset)")
      }
    }
    return lines.joined(separator: "\n")
  }

  static func shortName(_ name: String) -> String {
    let lower = name.lowercased()
    if lower.hasPrefix("gemini") { return "Gemini" }
    if lower.contains("claude") || lower.contains("gpt") { return "Claude/GPT" }
    return name
  }

  static func span(_ seconds: TimeInterval) -> String {
    let s = max(0, Int(seconds))
    let d = s / 86400, h = (s % 86400) / 3600, m = (s % 3600) / 60
    if d > 0 { return "\(d)d \(h)h" }
    if h > 0 { return "\(h)h \(m)m" }
    return "\(m)m"
  }
}

actor UserAgentCache {
  static let shared = UserAgentCache()
  private var cached: String?
  func value() -> String {
    if let cached { return cached }
    let ua = AgyLocator.userAgent(version: AgyLocator.version(binary: AgyLocator.binary()))
    cached = ua
    return ua
  }
}

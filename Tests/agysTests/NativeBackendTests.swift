@testable import AgysCore
import XCTest

@testable import agys

final class NativeBackendTests: XCTestCase {
  typealias Entry = AgysStore.Entry

  func testListFormatMatchesAccountParser() {
    let entries = [Entry(email: "a@example.org"), Entry(email: "longer.name@example.org", alias: "work")]
    let parsed = Account.parse(AgysStore.formatList(entries, active: "LONGER.name@example.org"))
    XCTAssertEqual(parsed.map(\.email), ["a@example.org", "longer.name@example.org"])
    XCTAssertEqual(parsed.map(\.number), [1, 2])
    XCTAssertEqual(parsed.map(\.active), [false, true])
    XCTAssertEqual(parsed[1].alias, "work")
    XCTAssertEqual(AgysStore.formatList([], active: nil), Data())
  }

  func testEntriesRoundTripAndResolve() throws {
    let json = #"[{"email":"a@example.org","added":"2026-12-13T17:47:12.789Z"},{"email":"b.two@example.org","alias":"bee"}]"#
    let entries = try XCTUnwrap(AgysStore.parseEntries(Data(json.utf8)))
    XCTAssertEqual(try XCTUnwrap(AgysStore.parseEntries(try AgysStore.encodeEntries(entries))), entries)
    XCTAssertEqual(AgysStore.resolve("2", in: entries)?.email, "b.two@example.org")
    XCTAssertEqual(AgysStore.resolve("bee", in: entries)?.email, "b.two@example.org")
    XCTAssertEqual(AgysStore.resolve("A@example.org", in: entries)?.email, "a@example.org")
    XCTAssertEqual(AgysStore.resolve("b.", in: entries)?.email, "b.two@example.org")
    XCTAssertEqual(AgysStore.resolve("next", in: entries, active: "b.two@example.org")?.email, "a@example.org")
    XCTAssertEqual(AgysStore.resolve("next", in: entries, active: nil)?.email, "a@example.org")
    XCTAssertNil(AgysStore.resolve("9", in: entries))
  }

  func testStoreReadWriteInTempDir() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agys-store-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = AgysStore(directory: dir, service: "agys-test-unused")
    XCTAssertNil(store.entries())
    try store.upsert(email: "a@example.org", alias: nil)
    try store.upsert(email: "b@example.org", alias: "bee")
    try store.upsert(email: "A@example.org", alias: "first")
    XCTAssertEqual(store.entries()?.map(\.email), ["a@example.org", "b@example.org"])
    XCTAssertEqual(store.entries()?.map(\.alias), ["first", "bee"])
    try store.setAlias("", for: "b@example.org")
    XCTAssertEqual(store.entries()?[1].alias, "")
    let attrs = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("accounts.json").path)
    XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
  }

  func testKeychainDecodeFormats() {
    let json = #"{"access_token":"x","expiry":"2026-12-16T07:01:53Z"}"#
    let b64 = "go-keyring-base64:" + Data(json.utf8).base64EncodedString()
    let hex = Data(json.utf8).map { String(format: "%02x", $0) }.joined()
    for raw in [json, b64, hex] {
      XCTAssertEqual(Keychain.decodeJSON(raw)?["access_token"] as? String, "x", raw)
    }
    XCTAssertNil(Keychain.decodeJSON("not json"))
  }

  func testTokenFormats() throws {
    let a = try XCTUnwrap(StoredToken.parseExpiry("2026-12-16T07:01:53.123Z"))
    let b = try XCTUnwrap(StoredToken.parseExpiry("2026-12-16T15:01:53.879108+08:00"))
    let c = try XCTUnwrap(StoredToken.parseExpiry("2026-12-16T07:01:53Z"))
    XCTAssertEqual(a.timeIntervalSince1970, c.timeIntervalSince1970 + 0.123, accuracy: 0.01)
    XCTAssertEqual(b.timeIntervalSince1970, c.timeIntervalSince1970, accuracy: 1)
    let tok = StoredToken(accessToken: "at", refreshToken: "rt", expiry: c, expiresIn: 3599)
    // agys 条目：UTC 毫秒；agy 条目：本地时区微秒。两种都能解析回同一时刻
    XCTAssertEqual(tok.storeJSON()["expiry"] as? String, "2026-12-16T07:01:53.000Z")
    let agyExpiry = try XCTUnwrap(tok.agyJSON()["expiry"] as? String)
    XCTAssertTrue(agyExpiry.contains(".000000"), agyExpiry)
    XCTAssertEqual(StoredToken.parseExpiry(agyExpiry), c)
    XCTAssertEqual(StoredToken(tok.storeJSON()), tok)
  }

  func testAgyCredentialKeepsWriterID() throws {
    let tok = StoredToken(accessToken: "at", refreshToken: "rt", expiry: Date(), expiresIn: 3599)
    let prev = AgyCredential(email: "old@example.org", token: nil, writerID: "W123", authMethod: "consumer")
    let obj = AgyCredential.json(email: "new@example.org", token: tok, previous: prev)
    XCTAssertEqual(obj["id_token_email"] as? String, "new@example.org")
    XCTAssertEqual(obj["writer_id"] as? String, "W123")
    XCTAssertEqual(obj["auth_method"] as? String, "consumer")
    XCTAssertEqual((obj["token"] as? [String: Any])?["refresh_token"] as? String, "rt")
    XCTAssertNil(AgyCredential.json(email: "x", token: tok, previous: nil)["writer_id"])
  }

  func testClientCandidatesFromBinaryBlob() {
    let id1 = "123456789012-abcdefghijklmnopqrstuvwxyz012345.apps.googleusercontent.com"
    let id2 = "987654321098-zyxwvutsrqponmlkjihgfedcba543210.apps.googleusercontent.com"
    let secret = "GOCSPX-" + String(String(repeating: "Ab_-9", count: 6).prefix(28))
    let blob = "\u{0}junk\(id1)more\u{1}\(secret)tail%w\(id2)\(id1)GOCSPX-short"
    let (ids, secrets) = AgyLocator.clientCandidates(in: Data(blob.utf8))
    XCTAssertEqual(ids, [id1, id2])
    XCTAssertEqual(secrets, [secret])
  }

  func testVersionAndUserAgent() {
    XCTAssertEqual(AgyLocator.parseVersion("1.5.31\n"), "1.5.31")
    XCTAssertNil(AgyLocator.parseVersion("dev"))
    XCTAssertTrue(AgyLocator.userAgent(version: "1.5.31").hasPrefix("antigravity/cli/1.5.31 (aidev_client; os_type=darwin; arch="))
  }

  func testUsageJSONMatchesQuotaReader() throws {
    let groups: [[String: Any]] = [[
      "displayName": "Gemini Models",
      "buckets": [
        ["bucketId": "gemini-weekly", "window": "weekly", "remainingFraction": 0.62],
        ["bucketId": "gemini-5h", "window": "5h", "remainingFraction": 1],
      ],
    ]]
    XCTAssertEqual(Usage.tierName(from: ["currentTier": ["name": "Antigravity"], "paidTier": ["name": "Google AI Ultra"]]), "Google AI Ultra")
    XCTAssertEqual(Usage.tierName(from: ["currentTier": ["name": "Antigravity"]]), "Antigravity")
    let r = Usage.Result(email: "a@example.org", tier: "Google AI Ultra", groupsJSON: try JSONSerialization.data(withJSONObject: groups))
    let q = try Quota.read(try Usage.json([r]), email: "a@example.org")
    XCTAssertEqual(q.week?.percent, 62)
    XCTAssertEqual(q.hours?.percent, 100)
    XCTAssertEqual(q.tier, "Google AI Ultra")
    let text = Usage.text(r, active: true)
    XCTAssertTrue(text.hasPrefix("● a@example.org  Google AI Ultra"), text)
    XCTAssertTrue(text.contains(" 62%"), text)
  }

  func testResumeArgsDropsPromptAndConversation() {
    XCTAssertEqual(
      Switcher.resumeArgs(original: ["--model", "m", "-i", "do the task", "-c"], conversation: "abc"),
      ["--model", "m", "--conversation", "abc"])
    XCTAssertEqual(
      Switcher.resumeArgs(original: ["--conversation=old", "--prompt-interactive", "x", "--add-dir", "d"], conversation: nil),
      ["--add-dir", "d", "--continue"])
  }

  func testDetectEnvironmentParsing() {
    let ps = """
      101 /Applications/Antigravity.app/Contents/MacOS/Antigravity
      102 /Users/x/.local/bin/agy --model m
      103 agy
      104 /Users/x/.local/bin/agy --hub
      105 /Applications/Gemini.app/Contents/MacOS/agy
      106 /bin/zsh
      """
    let env = Switcher.parse(ps: ps, selfPID: 999)
    XCTAssertTrue(env.desktopRunning)
    XCTAssertEqual(env.cliSessions, 2)
  }

  /// 钥匙串写读删（只用一个临时的测试条目）：AGYS_LIVE_NATIVE=1
  func testLiveKeychainRoundTrip() throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["AGYS_LIVE_NATIVE"] == "1")
    let service = "agys-selftest", account = "probe@example.org"
    defer { Keychain.delete(service: service, account: account) }
    let tok = StoredToken(accessToken: "a", refreshToken: "r", expiry: Date(timeIntervalSince1970: 2_000_000_000), expiresIn: 3599)
    try Keychain.write(service: service, account: account, json: tok.storeJSON())
    let raw = try XCTUnwrap(Keychain.read(service: service, account: account))
    XCTAssertTrue(raw.hasPrefix("go-keyring-base64:"))
    XCTAssertEqual(Keychain.decodeJSON(raw).flatMap(StoredToken.init), tok)
    var tok2 = tok
    tok2.accessToken = "b"
    try Keychain.write(service: service, account: account, json: tok2.storeJSON())  // -U 覆盖
    XCTAssertEqual(Keychain.read(service: service, account: account).flatMap(Keychain.decodeJSON).flatMap(StoredToken.init), tok2)
    Keychain.delete(service: service, account: account)
    XCTAssertNil(Keychain.read(service: service, account: account))
  }

  /// 实机只读对照（不写任何数据）：AGYS_LIVE_NATIVE=1 swift test --filter NativeBackendTests/testLive
  func testLiveMatchesLegacyCLI() async throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["AGYS_LIVE_NATIVE"] == "1")
    let legacy = "\(AgysStore.realHome)/.local/bin/agys-cli"
    try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: legacy))
    func run(_ exe: String, _ args: [String]) throws -> Data {
      let p = Process()
      p.executableURL = URL(fileURLWithPath: exe)
      p.arguments = args
      let out = Pipe()
      p.standardOutput = out
      p.standardError = FileHandle.nullDevice
      try p.run()
      let d = out.fileHandleForReading.readDataToEndOfFile()
      p.waitUntilExit()
      return d
    }
    let store = try XCTUnwrap(AgysStore.existing())
    let native = Account.parse(try XCTUnwrap(store.listOutput()))
    XCTAssertEqual(native, Account.parse(try run(legacy, ["ls"])))
    let first = try XCTUnwrap(native.first)
    let nq = try Quota.read(try Usage.json([try await Usage.fetch(email: first.email, store: store)]), email: first.email)
    let cq = try Quota.read(try run(legacy, ["usage", first.email, "--json"]), email: first.email)
    XCTAssertEqual(nq.tier, cq.tier)
    XCTAssertEqual(nq.groups.map(\.name), cq.groups.map(\.name))
    XCTAssertEqual(Double(nq.week?.percent ?? -1), Double(cq.week?.percent ?? -1), accuracy: 2)
    // 新命令行二进制的 ls 与旧版一致
    let bin = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent(".build/debug/agys-cli").path
    if FileManager.default.isExecutableFile(atPath: bin) {
      XCTAssertEqual(Account.parse(try run(bin, ["ls"])), native)
    }
    // 真实 agy 程序里能扫到并验证出客户端
    if let raw = Keychain.read(service: store.service, account: "__client__"), let obj = Keychain.decodeJSON(raw),
      let agyBin = AgyLocator.binary()
    {
      let (ids, secrets) = AgyLocator.clientCandidates(in: try Data(contentsOf: URL(fileURLWithPath: agyBin), options: .alwaysMapped))
      XCTAssertTrue(ids.contains(obj["client_id"] as? String ?? "?"))
      XCTAssertTrue(secrets.contains(obj["client_secret"] as? String ?? "?"))
      let rt = try XCTUnwrap(AgyCredential.read()?.token?.refreshToken)
      let found = await AuthService.findWorkingClient(ids: ids, secrets: secrets, refreshToken: rt)
      XCTAssertEqual(found?.id, obj["client_id"] as? String)
    }
  }
}

import SwiftUI
import XCTest

@testable import agys

final class CoreTests: XCTestCase {
  let fixture = Data(
    #"[{"email":"a@example.org","groups":[{"displayName":"Claude and GPT models","buckets":[{"window":"5h","remainingFraction":0.01}]},{"displayName":"Gemini Models","buckets":[{"window":"weekly","remainingFraction":0.83},{"window":"5h","remainingFraction":0.42,"resetTime":"2026-12-15T08:01:02.123Z"}]}]}]"#
      .utf8)
  func testQuota() throws {
    let q = try Quota.read(fixture, email: "a@example.org")
    XCTAssertEqual(q.minPercent, 42)
    XCTAssertEqual(q.week?.percent, 83)
    XCTAssertEqual(q.week?.title, "7d")
    XCTAssertEqual(q.hours?.title, "5h")
    XCTAssertNotNil(q.hours?.reset)
    XCTAssertEqual(q.groups.map(\.name), ["Gemini", "Claude/GPT"])
    XCTAssertEqual(q.groups.first?.buckets.map(\.window), ["weekly", "5h"])
    XCTAssertEqual(q.groups.last?.buckets.first?.percent, 1)
    XCTAssertThrowsError(try Quota.read(fixture, email: "b@example.org"))
  }
  func testList() {
    let accounts = Account.parse(
      Data("  1  a@example.org   Work One\n* 2  b.demo@example.org   \n".utf8))
    XCTAssertEqual(accounts.count, 2)
    XCTAssertEqual(accounts.first?.alias, "Work One")
    XCTAssertEqual(accounts.first?.name, "Work One")
    XCTAssertEqual(accounts.last?.active, true)
    XCTAssertEqual(accounts.last?.name, "b.demo")
  }
  func testTierBadge() {
    XCTAssertEqual(TierBadge.parse("Google AI Ultra"), .ultra)
    XCTAssertEqual(TierBadge.parse("Google AI Pro"), .pro)
    XCTAssertEqual(TierBadge.parse("Antigravity Starter Quota"), .starter)
    XCTAssertEqual(TierBadge.parse("Free"), .free)
    XCTAssertEqual(TierBadge.parse("Google AI Enterprise Quota"), .other("Enterprise"))
    XCTAssertNil(TierBadge.parse(nil))
    XCTAssertNil(TierBadge.parse("   "))
  }
  func testMask() {
    XCTAssertEqual(Mask.name("alice.demo"), "a••••")
    XCTAssertEqual(Mask.name("工作"), "工••••")
    XCTAssertEqual(Mask.name(""), "••••")
    XCTAssertEqual(Mask.email("alice.demo@example.org"), "a••••@example.org")
    XCTAssertEqual(Mask.email("a@example.org"), "a••••@example.org")
    XCTAssertEqual(Mask.email("not-an-email"), "n••••")
  }
  func testResolveCLI() {
    XCTAssertEqual(
      Backend.resolveCLI(
        env: ["AGYS_CLI": "/custom/bin/mycli", "PATH": "/usr/bin"],
        home: "/Users/demo",
        exists: { $0 == "/custom/bin/mycli" }),
      "/custom/bin/mycli"
    )
    XCTAssertEqual(
      Backend.resolveCLI(
        env: ["PATH": "/opt/custom:/usr/bin"],
        home: "/Users/demo",
        exists: { $0 == "/opt/custom/agyx" }),
      "/opt/custom/agyx"
    )
    XCTAssertEqual(
      Backend.resolveCLI(
        env: [:],
        home: "/Users/demo",
        exists: { $0 == "/Users/demo/.local/bin/agys" || $0 == "/Users/demo/.local/bin/agyx" }),
      "/Users/demo/.local/bin/agys"
    )
    XCTAssertEqual(
      Backend.resolveCLI(
        env: [:],
        home: "/Users/demo",
        exists: { $0 == "/Users/demo/.local/bin/agyx" }),
      "/Users/demo/.local/bin/agyx"
    )
    XCTAssertNil(Backend.resolveCLI(env: [:], home: "/Users/demo", exists: { _ in false }))
  }
  func testSchedule() {
    let now = Date()
    var s = Schedule(attempted: now.addingTimeInterval(-901))
    XCTAssertTrue(s.due(active: true, minutes: 15, now: now))
    XCTAssertFalse(s.due(active: false, minutes: 15, now: now))
    XCTAssertFalse(Schedule().due(active: true, minutes: 0))
    s.failures = 1
    XCTAssertFalse(s.due(active: true, minutes: 15, now: now))
  }
  @MainActor func testPreview() async throws {
    let m = Model(cacheURL: nil)
    let tiers = ["Google AI Ultra", "Google AI Pro", "Antigravity Starter Quota"]
    let emails = ["alpha.work@example.org", "longusername14@example.org", "backup03@example.org"]
    for i in 1...3 {
      let a = Account(
        number: i, email: emails[i - 1], alias: i == 1 ? "工作" : "", active: i == 1)
      m.accounts.append(a)
      if i == 3 {
        let starterOnly = #"[{"email":"backup03@example.org","tier":"Antigravity Starter Quota","groups":[{"displayName":"Gemini Models","buckets":[{"window":"weekly","remainingFraction":1.0}]}]}]"#
        m.quotas[a.id] = try Quota.read(Data(starterOnly.utf8), email: a.email)
      } else {
        let sample = String(decoding: fixture, as: UTF8.self)
          .replacingOccurrences(of: "a@example.org", with: a.email)
          .replacingOccurrences(of: "\"groups\"", with: "\"tier\":\"\(tiers[i - 1])\",\"groups\"")
          .replacingOccurrences(of: "0.42", with: ["0.64", "0.12"][i - 1])
          .replacingOccurrences(of: "0.83", with: ["0.83", "0.45"][i - 1])
        m.quotas[a.id] = try Quota.read(Data(sample.utf8), email: a.email)
      }
    }
    let prefs = UserDefaults(suiteName: UUID().uuidString)!
    prefs.set("zh", forKey: "language")
    for compact in [true, false] {
      prefs.set(compact, forKey: "compact")
      for dark in [false, true] {
        let suffix = dark ? "-dark" : ""
        let file = (compact ? "agys-compact" : "agys-preview") + suffix + ".png"
        let view = Panel(model: m).defaultAppStorage(prefs).background(.background).environment(
          \.colorScheme, dark ? .dark : .light)
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        XCTAssertEqual(Int(size.width), 500)
        try rep.representation(using: .png, properties: [:])?.write(
          to: URL(fileURLWithPath: NSTemporaryDirectory() + file))
        print(NSTemporaryDirectory() + file)
      }
    }
    prefs.set(true, forKey: "compact")
    prefs.set(true, forKey: "mail")
    prefs.set(false, forKey: "privacy")
    prefs.set(true, forKey: "rings")
    let ringsRenderer = ImageRenderer(
      content: Panel(model: m, initialExpanded: [emails[0]]).defaultAppStorage(prefs)
        .background(.background).environment(\.colorScheme, .dark))
    ringsRenderer.scale = 2
    let ringsBitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(ringsRenderer.cgImage))
    XCTAssertEqual(ringsBitmap.pixelsWide, 1000)
    try ringsBitmap.representation(using: .png, properties: [:])?.write(
      to: URL(fileURLWithPath: NSTemporaryDirectory() + "agys-rings-expanded-dark.png"))
    print(NSTemporaryDirectory() + "agys-rings-expanded-dark.png")

    let ringsCompactRenderer = ImageRenderer(
      content: Panel(model: m).defaultAppStorage(prefs)
        .background(.background).environment(\.colorScheme, .dark))
    ringsCompactRenderer.scale = 2
    let ringsCompactBitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(ringsCompactRenderer.cgImage))
    XCTAssertEqual(ringsCompactBitmap.pixelsWide, 1000)
    try ringsCompactBitmap.representation(using: .png, properties: [:])?.write(
      to: URL(fileURLWithPath: NSTemporaryDirectory() + "agys-rings-compact-dark.png"))
    print(NSTemporaryDirectory() + "agys-rings-compact-dark.png")

    prefs.set("en", forKey: "language")
    let enRenderer = ImageRenderer(
      content: Panel(model: m).defaultAppStorage(prefs)
        .background(.background).environment(\.colorScheme, .dark))
    enRenderer.scale = 2
    let enBitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(enRenderer.cgImage))
    XCTAssertEqual(enBitmap.pixelsWide, 1000)
    try enBitmap.representation(using: .png, properties: [:])?.write(
      to: URL(fileURLWithPath: NSTemporaryDirectory() + "agys-rings-en-dark.png"))
    print(NSTemporaryDirectory() + "agys-rings-en-dark.png")
    prefs.set("zh", forKey: "language")

    prefs.set(false, forKey: "rings")
    let expandedRenderer = ImageRenderer(
      content: Panel(model: m, initialExpanded: [emails[0]]).defaultAppStorage(prefs)
        .background(.background).environment(\.colorScheme, .dark))
    expandedRenderer.scale = 2
    let expandedBitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(expandedRenderer.cgImage))
    XCTAssertEqual(expandedBitmap.pixelsWide, 1000)
    try expandedBitmap.representation(using: .png, properties: [:])?.write(
      to: URL(fileURLWithPath: NSTemporaryDirectory() + "agys-expanded-one-dark.png"))
    print(NSTemporaryDirectory() + "agys-expanded-one-dark.png")
    prefs.set(true, forKey: "privacy")
    let privacyRenderer = ImageRenderer(
      content: Panel(model: m).defaultAppStorage(prefs).background(.background).environment(
        \.colorScheme, .dark))
    privacyRenderer.scale = 2
    let privacyBitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(privacyRenderer.cgImage))
    XCTAssertEqual(privacyBitmap.pixelsWide, 1000)
    try privacyBitmap.representation(using: .png, properties: [:])?.write(
      to: URL(fileURLWithPath: NSTemporaryDirectory() + "agys-privacy-dark.png"))
    print(NSTemporaryDirectory() + "agys-privacy-dark.png")
  }
}

extension CoreTests {
  @MainActor func testOneAccount() async throws {
    let m = Model(cacheURL: nil)
    var calls: [[String]] = []
    let data = fixture
    m.run = { args in
      calls.append(args)
      return data
    }
    m.accounts = Account.parse(Data("* 1  a@example.org\n  2  b@example.org".utf8))
    m.refresh(m.accounts[0])
    m.refresh(m.accounts[0])
    for _ in 0..<100 where !m.busy.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
    XCTAssertEqual(calls, [["usage", "a@example.org", "--json"]])
    XCTAssertEqual(m.quotas.count, 1)
  }
}

extension CoreTests {
  func testWeeklyOnly() throws {
    let data = Data(
      #"[{"email":"a@example.org","groups":[{"displayName":"Gemini Models","buckets":[{"window":"weekly","remainingFraction":0.38}]}]}]"#
        .utf8)
    let q = try Quota.read(data, email: "a@example.org")
    XCTAssertNil(q.hours)
    XCTAssertEqual(q.minPercent, 38)
  }
  @MainActor func testSelectWithoutTouchingLogin() async throws {
    let m = Model(cacheURL: nil)
    let first = "* 1  a@example.org\n  2  b@example.org"
    let second = "  1  a@example.org\n* 2  b@example.org"
    m.accounts = Account.parse(Data(first.utf8))
    for a in m.accounts { m.schedule[a.id] = Schedule(attempted: Date()) }
    var calls: [[String]] = []
    m.detectRunningCLI = { _ in [] }
    m.run = { args in
      calls.append(args)
      return Data(second.utf8)
    }
    m.select(m.accounts[1])
    for _ in 0..<100 where m.switching != nil || m.listing {
      try await Task.sleep(for: .milliseconds(3))
    }
    XCTAssertEqual(calls, [["use", "b@example.org"], ["ls"]])
    XCTAssertEqual(m.active?.number, 2)
  }
}

extension CoreTests {
  @MainActor func testSixAccountMenuHeight() async {
    let m = Model(cacheURL: nil)
    m.accounts = (1...6).map {
      Account(number: $0, email: "demo\($0)@example.org", alias: "Demo \($0)", active: $0 == 1)
    }
    for compact in [true, false] {
      let prefs = UserDefaults(suiteName: UUID().uuidString)!
      prefs.set(compact, forKey: "compact")
      let host = NSHostingView(rootView: Panel(model: m).defaultAppStorage(prefs))
      let minimum = host.fittingSize.height
      let renderer = ImageRenderer(content: host.rootView)
      renderer.proposedSize = ProposedViewSize(width: 500, height: 100)
      let compressed = renderer.cgImage?.height ?? 0
      print("compressed=\(compressed)")
      XCTAssertGreaterThan(compressed, 300)
      print("compact=\(compact) minimum=\(minimum) intrinsic=\(host.intrinsicContentSize.height)")
      XCTAssertGreaterThan(minimum, 300)
      XCTAssertGreaterThan(host.intrinsicContentSize.height, 300)
    }
  }
  @MainActor func testStatusSummaryFallsBackWhenNoActiveAccount() throws {
    let m = Model(cacheURL: nil)
    let json = { (email: String, f: Double) in
      #"[{"email":"\#(email)","tier":"Google AI Pro","groups":[{"displayName":"Gemini Models","buckets":[{"window":"weekly","remainingFraction":\#(f)}]}]}]"#
    }
    let a = Account(number: 1, email: "a@example.org", alias: "", active: false)
    let b = Account(number: 2, email: "b@example.org", alias: "", active: false)
    m.accounts = [a, b]
    XCTAssertNil(m.statusSummary.percent)
    m.quotas[a.id] = try Quota.read(Data(json(a.email, 0.8).utf8), email: a.email)
    m.quotas[b.id] = try Quota.read(Data(json(b.email, 0.4).utf8), email: b.email)
    // 没有带 * 的当前账号：取所有账号里最低值，而不是显示 —
    XCTAssertEqual(m.statusSummary.percent, 40)
    m.accounts = [Account(number: 1, email: a.email, alias: "", active: true), b]
    XCTAssertEqual(m.statusSummary.percent, 80)
  }
  @MainActor func testStatusSummaryWindowAndAggregate() throws {
    let suite = "agys-test-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let m = Model(cacheURL: nil, defaults: defaults)
    let json = { (email: String, week: Double, hours: Double) in
      #"[{"email":"\#(email)","tier":"Google AI Pro","groups":[{"displayName":"Gemini Models","buckets":[{"window":"weekly","remainingFraction":\#(week)},{"window":"5h","remainingFraction":\#(hours)}]}]}]"#
    }
    let a = Account(number: 1, email: "a@example.org", alias: "", active: true)
    let b = Account(number: 2, email: "b@example.org", alias: "", active: false)
    let c = Account(number: 3, email: "c@example.org", alias: "", active: false)
    m.accounts = [a, b, c]
    m.quotas[a.id] = try Quota.read(Data(json(a.email, 0.6, 0.9).utf8), email: a.email)
    m.quotas[b.id] = try Quota.read(Data(json(b.email, 0.2, 1.0).utf8), email: b.email)
    m.quotas[c.id] = try Quota.read(Data(json(c.email, 0.35, 0.5).utf8), email: c.email)

    XCTAssertEqual(m.statusWindow, .both)  // 默认：当前账号、7d 和 5h 都显示
    XCTAssertEqual(m.statusText, "60%·90%")
    m.statusAggregate = .lowest
    XCTAssertEqual(m.statusText, "20%·50%")  // 两个窗口各自取最低
    m.statusAggregate = .current
    m.statusWindow = .fiveHour
    XCTAssertEqual(m.statusText, "90%")
    XCTAssertEqual(m.statusSummary.percent, 90)
    m.statusWindow = .weekly
    m.statusAggregate = .average
    XCTAssertEqual(m.statusSummary.percent, 38)  // (60+20+35)/3 = 38.3
    m.statusAggregate = .lowest
    XCTAssertEqual(m.statusSummary.percent, 20)
    m.statusAggregate = .highest
    XCTAssertEqual(m.statusSummary.percent, 60)
    m.statusWindow = .fiveHour
    XCTAssertEqual(m.statusSummary.percent, 100)

    // 设置会保存
    let again = Model(cacheURL: nil, defaults: defaults)
    XCTAssertEqual(again.statusAggregate, .highest)
    XCTAssertEqual(again.statusWindow, .fiveHour)
  }
  func testShellCLILookupParse() {
    let out = "Welcome banner\nagys not found\n/Users/x/.nvm/versions/node/v20/bin/agys\n/usr/local/bin/agyx\n"
    XCTAssertEqual(
      ShellCLILookup.parse(out) { $0.hasSuffix("/agys") },
      "/Users/x/.nvm/versions/node/v20/bin/agys")
    XCTAssertEqual(ShellCLILookup.parse(out) { $0.hasSuffix("/agyx") }, "/usr/local/bin/agyx")
    XCTAssertNil(ShellCLILookup.parse("agys not found\n") { _ in true })
  }
  @MainActor func testMenuBarIconRender() throws {
    let cases = [
      ("sparkles", "93%", "agys-menubar-normal.png"),
      ("gauge.with.dots.needle.0percent", "12%", "agys-menubar-low.png"),
      ("exclamationmark.triangle", "—", "agys-menubar-fail.png"),
    ]
    for (symbol, text, file) in cases {
      let img = MenuBarIcon.image(symbol: symbol, text: text)
      XCTAssertTrue(img.isTemplate)
      XCTAssertEqual(img.size.height, 18)
      XCTAssertGreaterThan(img.size.width, 30)
      let rep = try XCTUnwrap(img.representations.first as? NSBitmapImageRep)
      // Verify icon area (left 16pt) actually has non-transparent pixels.
      var iconPixels = 0
      for y in 0..<rep.pixelsHigh {
        for x in 0..<min(32, rep.pixelsWide) {
          if (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.1 { iconPixels += 1 }
        }
      }
      XCTAssertGreaterThan(iconPixels, 20, "expected visible symbol pixels for \(symbol)")
      try rep.representation(using: .png, properties: [:])?.write(
        to: URL(fileURLWithPath: NSTemporaryDirectory() + file))
      print(NSTemporaryDirectory() + file)
    }
  }
  @MainActor func testPopoverTopEdgePinnedOnExpandCollapse() {
    let vis = NSRect(x: 0, y: 0, width: 1512, height: 944)
    let topY: CGFloat = 938
    let midX: CGFloat = 1200
    let heights: [CGFloat] = [424, 540, 424, 591, 424]
    for h in heights {
      let f = StatusBarController.anchoredFrame(
        anchorTopY: topY, anchorMidX: midX, size: NSSize(width: 500, height: h), visibleFrame: vis)
      XCTAssertEqual(f.maxY, topY, accuracy: 0.01)
      XCTAssertEqual(f.height, h, accuracy: 0.01)
      XCTAssertEqual(f.width, 500, accuracy: 0.01)
      XCTAssertGreaterThanOrEqual(f.minX, vis.minX + 8)
      XCTAssertLessThanOrEqual(f.maxX, vis.maxX - 8)
    }
    // Near right edge clamps horizontally while keeping topY pinned.
    let nearRight = StatusBarController.anchoredFrame(
      anchorTopY: topY, anchorMidX: 1500, size: NSSize(width: 500, height: 424), visibleFrame: vis)
    XCTAssertEqual(nearRight.maxY, topY, accuracy: 0.01)
    XCTAssertEqual(nearRight.maxX, vis.maxX - 8, accuracy: 0.01)
    // Invalid initial anchor (e.g. 0) must still anchor near menu bar, never bottom-left (0, 0).
    let fallback = StatusBarController.anchoredFrame(
      anchorTopY: 0, anchorMidX: 1200, size: .zero, visibleFrame: vis)
    XCTAssertEqual(fallback.maxY, vis.maxY - 6, accuracy: 0.01)
    XCTAssertGreaterThan(fallback.minY, 500)
    XCTAssertEqual(fallback.width, 500, accuracy: 0.01)
  }
  @MainActor func testHostingControllerMeasuresFullSixAccountHeight() {
    let m = Model(cacheURL: nil)
    m.accounts = (1...6).map {
      Account(number: $0, email: "demo\($0)@example.org", alias: "", active: $0 == 1)
    }
    let prefs = UserDefaults(suiteName: UUID().uuidString)!
    prefs.set(true, forKey: "compact")
    prefs.set(true, forKey: "mail")
    let hc = NSHostingController(
      rootView: AnyView(Panel(model: m).defaultAppStorage(prefs)))
    hc.sizingOptions = []
    hc.view.frame = NSRect(x: 0, y: 0, width: StatusBarController.panelWidth, height: 200)
    let measured = hc.sizeThatFits(
      in: CGSize(width: StatusBarController.panelWidth, height: .greatestFiniteMagnitude))
    print("sixAccountMeasured=\(measured)")
    XCTAssertEqual(measured.width, StatusBarController.panelWidth, accuracy: 1)
    XCTAssertGreaterThan(
      measured.height, 400, "must fit header + 6 accounts + footer without clipping")
  }
  @MainActor func testCachePersistenceAndAvoidsImmediateRefetch() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let file = dir.appendingPathComponent("cache.json")
    defer { try? FileManager.default.removeItem(at: dir) }

    let q = try Quota.read(fixture, email: "a@example.org")
    let acc = Account(number: 1, email: "a@example.org", alias: "Work", active: true)
    QuotaCache.save(QuotaCache.Snapshot(accounts: [acc], quotas: [acc.id: q], savedAt: Date()), to: file)

    let m = Model(cacheURL: file)
    XCTAssertEqual(m.accounts.count, 1)
    XCTAssertEqual(m.quotas["a@example.org"]?.minPercent, 42)
    XCTAssertEqual(m.quotas["a@example.org"]?.groups.count, 2)
    // Restored attempted timestamp prevents immediate refetch within refresh interval.
    XCTAssertFalse((m.schedule["a@example.org"] ?? Schedule()).due(active: true, minutes: 15))
  }
  @MainActor func testStaggeredSerialRefreshQueue() async throws {
    let m = Model(cacheURL: nil)
    m.accounts = [
      Account(number: 1, email: "a@example.org", alias: "", active: false),
      Account(number: 2, email: "b@example.org", alias: "", active: true),
      Account(number: 3, email: "c@example.org", alias: "", active: false),
    ]
    var inFlight = 0
    var maxInFlight = 0
    var order: [String] = []
    var delays = 0
    m.refreshDelay = {
      await MainActor.run { delays += 1 }
      try? await Task.sleep(for: .milliseconds(5))
    }
    let base = String(decoding: fixture, as: UTF8.self)
    m.run = { args in
      inFlight += 1
      maxInFlight = max(maxInFlight, inFlight)
      let email = args[1]
      order.append(email)
      try await Task.sleep(for: .milliseconds(10))
      inFlight -= 1
      return Data(base.replacingOccurrences(of: "a@example.org", with: email).utf8)
    }
    m.refreshDue(all: true)
    for _ in 0..<200 where order.count < 3 || !m.busy.isEmpty {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(maxInFlight, 1, "queue must refresh strictly serially")
    XCTAssertEqual(order, ["b@example.org", "a@example.org", "c@example.org"])
    XCTAssertEqual(delays, 2, "must stagger between accounts after the first one")
  }
  func testL10nAndResetTooltip() throws {
    let future = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3 * 3600 + 20 * 60))
    let b = Bucket(bucketId: "g-5h", displayName: nil, window: "5h", remainingFraction: 0.62, resetTime: future)
    let zh = L10n(en: false)
    let en = L10n(en: true)
    XCTAssertTrue(zh.bucketTooltip("5h", b).contains("后重置"))
    XCTAssertTrue(en.bucketTooltip("5h", b).contains("Resets in"))
    XCTAssertEqual(zh.bucketTooltip("5h", nil), "5h 暂无数据")
    XCTAssertEqual(en.bucketTooltip("5h", nil), "5h · No data")
    XCTAssertEqual(zh.errorText(.cliNotFound).contains("AGYS_CLI"), true)
    XCTAssertEqual(en.errorText(.cliNotFound).contains("AGYS_CLI"), true)
    XCTAssertTrue(zh.cliWarningTitle(2).contains("2"))
    XCTAssertTrue(en.cliWarningTitle(1).contains("1 running agy CLI session"))
    XCTAssertTrue(en.cliWarningTitle(3).contains("3 running agy CLI sessions"))
  }

  func testCLISessionMonitorParseAndFilter() {
    let ps = """
      21027     1 ??       Mon Dec 14 18:18:35 2026 /Users/demo/Applications/agys.app/Contents/MacOS/agys
      21457 74122 ??       Sat Dec 12 18:31:58 2026 /Applications/Gemini.app/Contents/Helpers/agy --hub --hub-port=53509
      34671 81827 ttys001  Mon Dec 14 15:52:01 2026 agyx run other@example.org -i task
      34675 34671 ttys001  Mon Dec 14 15:52:02 2026 agy -i task
      34873   397 ttys002  Mon Dec 14 15:52:11 2026 agyx run target@example.org -i task
      34879 34873 ttys002  Mon Dec 14 15:52:11 2026 agy -i task
      29406 27244 ttys023  Thu Dec 10 19:10:37 2026 agy --conversation=abc-123
      85171 27247 ttys011  Sun Dec 13 01:56:40 2026 /Users/demo/.local/bin/agy
      90001   500 ttys005  Mon Dec 14 18:00:00 2026 python3 run.py agy
      99999   500 ??       Mon Dec 14 18:10:00 2026 agy
      """
    let sessions = CLISessionMonitor.parse(
      ps,
      targetEmail: "Target@Example.org",
      knownEmailsByPID: [34675: "other@example.org", 34879: "target@example.org"],
      knownEmailsByPPID: [34671: "other@example.org", 34873: "target@example.org"],
      selfPID: 99999
    )
    // 排除 agys、Gemini.app --hub、agyx、python3、selfPID(99999) 和已确认为目标账号的 34879
    XCTAssertEqual(sessions.map(\.pid), [29406, 85171, 34675])
    XCTAssertEqual(sessions[0].tty, "ttys023")
    XCTAssertNil(sessions[0].email)
    XCTAssertEqual(sessions[2].email, "other@example.org")
    XCTAssertNotNil(sessions[0].startedAt)
  }

  @MainActor func testSelectTriggersCLIWarningAndTermination() async throws {
    let m = Model(cacheURL: nil)
    let first = "* 1  a@example.org\n  2  b@example.org"
    let second = "  1  a@example.org\n* 2  b@example.org"
    m.accounts = Account.parse(Data(first.utf8))
    for a in m.accounts { m.schedule[a.id] = Schedule(attempted: Date()) }

    let s1 = RunningCLISession(
      pid: 1001, ppid: 500, tty: "ttys011",
      startedAt: Date(timeIntervalSinceNow: -86400), email: nil)
    let s2 = RunningCLISession(
      pid: 1002, ppid: 501, tty: "ttys023",
      startedAt: Date(timeIntervalSinceNow: -3600), email: "a@example.org")
    var detectedTarget: String?
    m.detectRunningCLI = { target in
      await MainActor.run { detectedTarget = target }
      return [s1, s2]
    }
    var terminatedBatches: [[Int32]] = []
    m.terminateCLI = { pids in
      await MainActor.run { terminatedBatches.append(pids) }
      return Set(pids)
    }
    m.run = { _ in Data(second.utf8) }

    m.select(m.accounts[1])
    for _ in 0..<100 where m.switching != nil || m.listing || m.cliWarningSessions.isEmpty {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(detectedTarget, "b@example.org")
    XCTAssertEqual(m.cliWarningSessions, [s1, s2])

    m.terminateCLISession(s1)
    for _ in 0..<100 where !m.terminatingPIDs.isEmpty || m.cliWarningSessions.count == 2 {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(m.cliWarningSessions, [s2])

    m.terminateAllCLISessions()
    for _ in 0..<100 where !m.terminatingPIDs.isEmpty || !m.cliWarningSessions.isEmpty {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertTrue(m.cliWarningSessions.isEmpty)
    XCTAssertEqual(terminatedBatches, [[1001], [1002]])
  }

  @MainActor func testCLIWarningBannerRender() throws {
    let m = Model(cacheURL: nil)
    m.accounts = [
      Account(number: 1, email: "alpha@example.org", alias: "Alpha", active: true),
      Account(number: 2, email: "beta@example.org", alias: "Beta", active: false),
    ]
    let base = String(decoding: fixture, as: UTF8.self)
    for a in m.accounts {
      m.quotas[a.id] = try Quota.read(
        Data(base.replacingOccurrences(of: "a@example.org", with: a.email).utf8),
        email: a.email)
    }
    m.cliWarningSessions = [
      RunningCLISession(
        pid: 29406, ppid: 27244, tty: "ttys023",
        startedAt: Date(timeIntervalSinceNow: -3 * 86400), email: nil),
      RunningCLISession(
        pid: 85171, ppid: 27247, tty: "ttys011",
        startedAt: Date(timeIntervalSinceNow: -17 * 3600), email: "ultra@example.org"),
    ]

    let prefs = UserDefaults(suiteName: UUID().uuidString)!
    prefs.set(true, forKey: "compact")
    prefs.set(true, forKey: "rings")
    prefs.set(true, forKey: "mail")
    prefs.set(AppLanguage.zh.rawValue, forKey: "language")

    for (expanded, lang, name) in [
      (false, AppLanguage.zh.rawValue, "agys-cli-warn-collapsed-zh.png"),
      (true, AppLanguage.zh.rawValue, "agys-cli-warn-expanded-zh.png"),
      (true, AppLanguage.en.rawValue, "agys-cli-warn-expanded-en.png"),
    ] {
      prefs.set(lang, forKey: "language")
      let renderer = ImageRenderer(
        content: Panel(model: m, initialCLIWarningExpanded: expanded)
          .defaultAppStorage(prefs)
          .background(.background)
          .environment(\.colorScheme, .dark))
      renderer.scale = 2
      let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
      XCTAssertEqual(rep.pixelsWide, 1000)
      try rep.representation(using: .png, properties: [:])?.write(
        to: URL(fileURLWithPath: NSTemporaryDirectory() + name))
      print(NSTemporaryDirectory() + name)
    }
  }

  @MainActor func testPinGuardAutoRestoresOnUnexpectedOverwrite() async {
    let suite = UserDefaults(suiteName: UUID().uuidString)!
    let m = Model(cacheURL: nil, defaults: suite)
    let listA = "* 1  a@example.org\n  2  b@example.org"
    let listB = "  1  a@example.org\n* 2  b@example.org"
    m.accounts = Account.parse(Data(listA.utf8))
    m.lockActiveAccount = true
    XCTAssertEqual(m.pinnedEmail, "a@example.org")

    var currentList = listB
    var calls: [[String]] = []
    m.pinDebounceDelay = {}
    m.readExternalPin = { nil }
    m.run = { args in
      calls.append(args)
      if args == ["use", "a@example.org"] {
        currentList = listA
        return Data()
      }
      return Data(currentList.utf8)
    }

    await m.guardPinnedAccount()
    XCTAssertEqual(calls, [["ls"], ["ls"], ["use", "a@example.org"], ["ls"]])
    XCTAssertEqual(m.active?.email, "a@example.org")
    XCTAssertNotNil(m.lastPinRestoredAt)
  }

  @MainActor func testPinGuardRespectsTransientAgyxRunWindow() async {
    let suite = UserDefaults(suiteName: UUID().uuidString)!
    let m = Model(cacheURL: nil, defaults: suite)
    let listA = "* 1  a@example.org\n  2  b@example.org"
    let listB = "  1  a@example.org\n* 2  b@example.org"
    m.accounts = Account.parse(Data(listA.utf8))
    m.lockActiveAccount = true

    var lsCount = 0
    var calls: [[String]] = []
    m.pinDebounceDelay = {}
    m.readExternalPin = { nil }
    m.run = { args in
      calls.append(args)
      lsCount += 1
      // 第 1 次碰上短暂切换窗口，第 2 次已自动还原
      return Data((lsCount == 1 ? listB : listA).utf8)
    }

    await m.guardPinnedAccount()
    XCTAssertEqual(calls, [["ls"], ["ls"]])
    XCTAssertNil(m.lastPinRestoredAt)
  }

  @MainActor func testPinGuardFollowsExplicitExternalPinChange() async {
    let suite = UserDefaults(suiteName: UUID().uuidString)!
    let m = Model(cacheURL: nil, defaults: suite)
    let listA = "* 1  a@example.org\n  2  b@example.org"
    let listB = "  1  a@example.org\n* 2  b@example.org"
    m.accounts = Account.parse(Data(listA.utf8))
    m.lockActiveAccount = true

    var calls: [[String]] = []
    m.pinDebounceDelay = {}
    let newer = Date().addingTimeInterval(5)
    m.readExternalPin = { ExternalPin(email: "b@example.org", modifiedAt: newer) }
    m.run = { args in
      calls.append(args)
      return Data(listB.utf8)
    }

    await m.guardPinnedAccount()
    XCTAssertEqual(calls, [["ls"]], "explicit external agyx use must not be overwritten")
    XCTAssertEqual(m.pinnedEmail, "b@example.org")
    XCTAssertEqual(m.active?.email, "b@example.org")
    XCTAssertNil(m.lastPinRestoredAt)
  }

  @MainActor func testPinLockUpdatesOnSelectAndPersists() async throws {
    let suite = UserDefaults(suiteName: UUID().uuidString)!
    let m = Model(cacheURL: nil, defaults: suite)
    let listA = "* 1  a@example.org\n  2  b@example.org"
    let listB = "  1  a@example.org\n* 2  b@example.org"
    m.accounts = Account.parse(Data(listA.utf8))
    for a in m.accounts { m.schedule[a.id] = Schedule(attempted: Date()) }
    m.lockActiveAccount = true
    m.detectRunningCLI = { _ in [] }
    m.run = { _ in Data(listB.utf8) }

    m.select(m.accounts[1])
    for _ in 0..<100 where m.switching != nil || m.listing || m.pinnedEmail != "b@example.org" {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(m.pinnedEmail, "b@example.org")

    let reloaded = Model(cacheURL: nil, defaults: suite)
    XCTAssertTrue(reloaded.lockActiveAccount)
    XCTAssertEqual(reloaded.pinnedEmail, "b@example.org")

    reloaded.lockActiveAccount = false
    XCTAssertNil(reloaded.pinnedEmail)
  }

  @MainActor func testLockedAccountVisualRender() throws {
    let suite = UserDefaults(suiteName: UUID().uuidString)!
    let m = Model(cacheURL: nil, defaults: suite)
    m.accounts = [
      Account(number: 1, email: "alpha@example.org", alias: "Alpha", active: true),
      Account(number: 2, email: "beta@example.org", alias: "Beta", active: false),
    ]
    let base = String(decoding: fixture, as: UTF8.self)
    for a in m.accounts {
      m.quotas[a.id] = try Quota.read(
        Data(base.replacingOccurrences(of: "a@example.org", with: a.email).utf8),
        email: a.email)
    }
    m.lockActiveAccount = true
    m.lastPinRestoredAt = Date()
    m.cliWarningSessions = [
      RunningCLISession(
        pid: 29406, ppid: 27244, tty: "ttys023",
        startedAt: Date(timeIntervalSinceNow: -3 * 86400), email: nil)
    ]

    let prefs = UserDefaults(suiteName: UUID().uuidString)!
    prefs.set(true, forKey: "compact")
    prefs.set(true, forKey: "rings")
    prefs.set(true, forKey: "mail")

    for (lang, name) in [
      (AppLanguage.zh.rawValue, "agys-locked-zh.png"),
      (AppLanguage.en.rawValue, "agys-locked-en.png"),
    ] {
      prefs.set(lang, forKey: "language")
      let renderer = ImageRenderer(
        content: Panel(model: m)
          .defaultAppStorage(prefs)
          .background(.background)
          .environment(\.colorScheme, .dark))
      renderer.scale = 2
      let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
      XCTAssertEqual(rep.pixelsWide, 1000)
      try rep.representation(using: .png, properties: [:])?.write(
        to: URL(fileURLWithPath: NSTemporaryDirectory() + name))
      print(NSTemporaryDirectory() + name)
    }
  }

  @MainActor func testRepeatedRefreshAllDoesNotDuplicateRequests() async throws {
    let suite = UserDefaults(suiteName: UUID().uuidString)!
    let m = Model(cacheURL: nil, defaults: suite)
    let lsData = Data("* 1  a@example.org\n  2  b@example.org\n  3  c@example.org".utf8)
    m.accounts = Account.parse(lsData)

    var usageCalls: [String] = []
    var sawQueuedDuringDelay = false
    var sawProgressDuringBatch = false
    let base = String(decoding: fixture, as: UTF8.self)

    m.refreshDelay = {
      await MainActor.run {
        if !m.queuedIDs.isEmpty { sawQueuedDuringDelay = true }
        if m.batchProgress != nil { sawProgressDuringBatch = true }
      }
      // 模拟用户在错峰停顿期间又连点 2 次「刷新全部」
      await m.sync(all: true)
      await MainActor.run { m.refreshDue(all: true) }
      try? await Task.sleep(for: .milliseconds(5))
    }
    m.run = { args in
      if args == ["ls"] { return lsData }
      let email = args[1]
      usageCalls.append(email)
      try await Task.sleep(for: .milliseconds(10))
      return Data(base.replacingOccurrences(of: "a@example.org", with: email).utf8)
    }

    await m.sync(all: true)
    // 队列开始后立刻再触发一次 sync(all: true)
    await m.sync(all: true)
    for _ in 0..<200 where m.isBatchRefreshing || !m.busy.isEmpty {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(
      usageCalls, ["a@example.org", "b@example.org", "c@example.org"],
      "repeated refresh-all clicks during an active batch must not re-queue finished accounts")
    XCTAssertTrue(sawQueuedDuringDelay, "next account must stay queued during stagger delay")
    XCTAssertTrue(sawProgressDuringBatch, "batch progress must be visible during staggered refresh")
    XCTAssertFalse(m.isBatchRefreshing)
    XCTAssertTrue(m.queuedIDs.isEmpty)
    XCTAssertNil(m.batchProgress)
  }

  @MainActor func testRefreshQueueVisualRender() throws {
    let suite = UserDefaults(suiteName: UUID().uuidString)!
    let m = Model(cacheURL: nil, defaults: suite)
    m.accounts = [
      Account(number: 1, email: "alpha@example.org", alias: "Alpha", active: true),
      Account(number: 2, email: "beta@example.org", alias: "Beta", active: false),
      Account(number: 3, email: "gamma@example.org", alias: "Gamma", active: false),
    ]
    let base = String(decoding: fixture, as: UTF8.self)
    for a in m.accounts {
      m.quotas[a.id] = try Quota.read(
        Data(base.replacingOccurrences(of: "a@example.org", with: a.email).utf8),
        email: a.email)
    }
    m.isBatchRefreshing = true
    m.batchTotal = 3
    m.batchDone = 0
    m.busy = ["alpha@example.org"]
    m.queuedIDs = ["beta@example.org", "gamma@example.org"]

    let prefs = UserDefaults(suiteName: UUID().uuidString)!
    prefs.set(true, forKey: "compact")
    prefs.set(true, forKey: "rings")
    prefs.set(true, forKey: "mail")
    prefs.set(AppLanguage.zh.rawValue, forKey: "language")

    let renderer = ImageRenderer(
      content: Panel(model: m)
        .defaultAppStorage(prefs)
        .background(.background)
        .environment(\.colorScheme, .dark))
    renderer.scale = 2
    let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
    XCTAssertEqual(rep.pixelsWide, 1000)
    let out = NSTemporaryDirectory() + "agys-refresh-queue-zh.png"
    try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
    print(out)
  }

  @MainActor func testSyncRetryFailedRefreshesOnlyFailedAccountsOnPanelOpen() async throws {
    let suite = UserDefaults(suiteName: UUID().uuidString)!
    let m = Model(cacheURL: nil, defaults: suite)
    let lsData = Data("* 1  a@example.org\n  2  b@example.org\n  3  c@example.org".utf8)
    m.accounts = Account.parse(lsData)
    let now = Date()
    // 均在刷新间隔内：a 正常，b/c 上次刷新失败（且退避远未到期）
    m.schedule["a@example.org"] = Schedule(attempted: now, failures: 0)
    m.schedule["b@example.org"] = Schedule(attempted: now, failures: 2)
    m.schedule["c@example.org"] = Schedule(attempted: now, failures: 1)

    var usageCalls: [String] = []
    let base = String(decoding: fixture, as: UTF8.self)
    m.refreshDelay = {}
    m.run = { args in
      if args == ["ls"] { return lsData }
      let email = args[1]
      usageCalls.append(email)
      return Data(base.replacingOccurrences(of: "a@example.org", with: email).utf8)
    }

    // 后台定时 sync（retryFailed: false）应遵守指数退避，不触发刷新
    await m.sync()
    for _ in 0..<50 where m.isBatchRefreshing || !m.busy.isEmpty {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(usageCalls, [], "background sync must keep backoff for failed accounts")

    // 仅手动模式：打开面板（retryFailed: true）也不应自动重试失败账号
    m.minutes = 0
    await m.sync(retryFailed: true)
    for _ in 0..<50 where m.isBatchRefreshing || !m.busy.isEmpty {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(usageCalls, [], "manual-only mode must not retry failed accounts on panel open")

    // 开启自动刷新时打开面板：忽略退避，只重试失败账号
    m.minutes = 15
    await m.sync(retryFailed: true)
    for _ in 0..<100 where m.isBatchRefreshing || !m.busy.isEmpty {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(
      usageCalls, ["b@example.org", "c@example.org"],
      "opening menu panel should retry only failed accounts")
    XCTAssertEqual(m.schedule["b@example.org"]?.failures, 0)
    XCTAssertEqual(m.schedule["c@example.org"]?.failures, 0)

    // 恢复成功后再次打开面板，不应无故重复刷新
    usageCalls.removeAll()
    await m.sync(retryFailed: true)
    for _ in 0..<50 where m.isBatchRefreshing || !m.busy.isEmpty {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(usageCalls, [], "recovered accounts must not be refetched on next panel open")
  }

  func testPanelToggleGuardPreventsImmediateReopenAndAllowsFreshClicks() {
    var guardState = PanelToggleGuard(suppressWindow: 0.3)

    // 1. 同一次点击先触发 windowDidResignKey 关闭面板，微秒后触发 togglePanel：必须抑制重弹
    guardState.recordAutoDismiss(uptime: 100.000, eventNumber: 42, nearStatusButton: true)
    XCTAssertTrue(guardState.shouldSuppressReopen(uptime: 100.002, eventNumber: 42))
    // 消费后，紧接着再次点击状态栏按钮应立即打开
    XCTAssertFalse(guardState.shouldSuppressReopen(uptime: 100.060, eventNumber: 43))

    // 2. windowDidResignKey 拿不到 mouseDown 事件号时，只要鼠标在状态栏按钮内且在窗口内仍抑制重弹
    guardState.recordAutoDismiss(uptime: 200.000, eventNumber: nil, nearStatusButton: true)
    XCTAssertTrue(guardState.shouldSuppressReopen(uptime: 200.010, eventNumber: 44))

    // 3. 点击屏幕其他位置关闭面板后，哪怕 100ms 内马上点状态栏按钮也应立即打开
    guardState.recordAutoDismiss(uptime: 300.000, eventNumber: 50, nearStatusButton: false)
    XCTAssertFalse(guardState.shouldSuppressReopen(uptime: 300.100, eventNumber: 51))
    guardState.recordAutoDismiss(uptime: 310.000, eventNumber: nil, nearStatusButton: false)
    XCTAssertFalse(guardState.shouldSuppressReopen(uptime: 310.100, eventNumber: 52))

    // 4. 鼠标在状态栏按钮上因不同事件（例如右键）关闭，紧接着左键点击应正常打开
    guardState.recordAutoDismiss(uptime: 400.000, eventNumber: 60, nearStatusButton: true)
    XCTAssertFalse(guardState.shouldSuppressReopen(uptime: 400.080, eventNumber: 61))

    // 5. 超过抑制时间窗口后应正常打开
    guardState.recordAutoDismiss(uptime: 500.000, eventNumber: nil, nearStatusButton: true)
    XCTAssertFalse(guardState.shouldSuppressReopen(uptime: 500.350, eventNumber: 70))
  }

  func testSemVerAndReleaseParsing() throws {
    XCTAssertLessThan(try XCTUnwrap(SemVer("0.6.2")), try XCTUnwrap(SemVer("0.6.10")))
    XCTAssertLessThan(try XCTUnwrap(SemVer("v0.7.0-rc.1")), try XCTUnwrap(SemVer("0.7.0")))
    XCTAssertEqual(SemVer("v0.7"), SemVer("0.7.0"))
    XCTAssertNil(SemVer("invalid"))

    let validJSON = Data(
      """
      {
        "tag_name": "v0.7.0",
        "html_url": "https://github.com/gongchunru/agys/releases/tag/v0.7.0",
        "body": "Auto update release",
        "draft": false,
        "prerelease": false,
        "assets": [
          {
            "name": "agys-0.7.0-macos-universal.zip",
            "browser_download_url": "https://github.com/gongchunru/agys/releases/download/v0.7.0/agys-0.7.0-macos-universal.zip",
            "digest": "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
          },
          {
            "name": "SHA256SUMS.txt",
            "browser_download_url": "https://github.com/gongchunru/agys/releases/download/v0.7.0/SHA256SUMS.txt"
          }
        ]
      }
      """.utf8)
    let parsed = try XCTUnwrap(try ReleaseInfo.parse(from: validJSON))
    XCTAssertEqual(parsed.version, SemVer("0.7.0"))
    XCTAssertEqual(parsed.zipAssetName, "agys-0.7.0-macos-universal.zip")
    XCTAssertEqual(
      parsed.zipDigestSHA256,
      "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    XCTAssertNotNil(parsed.checksumsURL)

    let sums = Data(
      """
      1111111111111111111111111111111111111111111111111111111111111111  agys-0.7.0-macos-universal.dmg
      bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb *agys-0.7.0-macos-universal.zip
      """.utf8)
    XCTAssertEqual(
      ReleaseInfo.parseChecksum(for: "agys-0.7.0-macos-universal.zip", in: sums),
      "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")

    // 应忽略 prerelease 与不可信域名
    let preJSON = Data(
      """
      {"tag_name":"v0.8.0-beta.1","html_url":"https://github.com/gongchunru/agys/releases/tag/v0.8.0-beta.1","prerelease":true,"assets":[]}
      """.utf8)
    XCTAssertNil(try ReleaseInfo.parse(from: preJSON))

    let untrustedJSON = Data(
      """
      {"tag_name":"v0.8.0","html_url":"https://evil.example.com/release","assets":[]}
      """.utf8)
    XCTAssertNil(try ReleaseInfo.parse(from: untrustedJSON))
  }

  @MainActor func testUpdaterCheckThrottleSkipAndManualOverride() async {
    final class Counter: @unchecked Sendable { var value = 0 }
    let suite = UserDefaults(suiteName: UUID().uuidString)!
    let u = Updater(defaults: suite)
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    let fetches = Counter()
    u.currentVersionProvider = { "0.6.2" }
    u.nowProvider = { now }
    let releaseJSON = Data(
      """
      {
        "tag_name": "v0.7.0",
        "html_url": "https://github.com/gongchunru/agys/releases/tag/v0.7.0",
        "assets": [
          {
            "name": "agys-0.7.0-macos-universal.zip",
            "browser_download_url": "https://github.com/gongchunru/agys/releases/download/v0.7.0/agys-0.7.0-macos-universal.zip",
            "digest": "sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
          }
        ]
      }
      """.utf8)
    u.fetchData = { _ in
      fetches.value += 1
      return releaseJSON
    }

    // 首次自动检查命中新版本
    await u.checkForUpdates(manual: false)
    XCTAssertEqual(fetches.value, 1)
    guard case .available(let found) = u.phase else {
      return XCTFail("expected .available, got \(u.phase)")
    }
    XCTAssertEqual(found.version, SemVer("0.7.0"))

    // 12 小时内的自动检查应被节流
    now = now.addingTimeInterval(3600)
    await u.checkForUpdates(manual: false)
    XCTAssertEqual(fetches.value, 1)

    // 忽略该版本后，超过 12 小时的自动检查不应再次打扰
    u.dismissUpdate()
    XCTAssertEqual(u.phase, .idle)
    now = now.addingTimeInterval(13 * 3600)
    await u.checkForUpdates(manual: false)
    XCTAssertEqual(fetches.value, 2)
    XCTAssertEqual(u.phase, .idle)

    // 手动检查应忽略跳过标记并展示新版本
    await u.checkForUpdates(manual: true)
    XCTAssertEqual(fetches.value, 3)
    if case .available(let manualFound) = u.phase {
      XCTAssertEqual(manualFound.version, SemVer("0.7.0"))
    } else {
      XCTFail("manual check should surface skipped version")
    }
  }

  @MainActor func testUpdaterInstallVerifiesChecksumBundleAndLaunchesReplacer() async throws {
    let fm = FileManager.default
    let workDir = fm.temporaryDirectory.appendingPathComponent(
      "agys-updater-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: workDir) }
    try fm.createDirectory(at: workDir, withIntermediateDirectories: true)

    // 构造一个合法的模拟新版 agys.app 并真实打成 zip
    let fakeApp = workDir.appendingPathComponent("agys.app", isDirectory: true)
    let macosDir = fakeApp.appendingPathComponent("Contents/MacOS", isDirectory: true)
    try fm.createDirectory(at: macosDir, withIntermediateDirectories: true)
    let execURL = macosDir.appendingPathComponent("agys")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: execURL)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execURL.path)
    let plist = """
      <plist version="1.0"><dict>
      <key>CFBundleIdentifier</key><string>io.github.gongchunru.agys</string>
      <key>CFBundleExecutable</key><string>agys</string>
      <key>CFBundleShortVersionString</key><string>0.7.0</string>
      </dict></plist>
      """
    try Data(plist.utf8).write(to: fakeApp.appendingPathComponent("Contents/Info.plist"))

    let zipURL = workDir.appendingPathComponent("agys-0.7.0-macos-universal.zip")
    let zipProc = Process()
    zipProc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    zipProc.arguments = ["-c", "-k", "--keepParent", fakeApp.path, zipURL.path]
    try zipProc.run()
    zipProc.waitUntilExit()
    XCTAssertEqual(zipProc.terminationStatus, 0)

    let expectedHash = try UpdateInstaller.sha256Hex(of: zipURL)
    let sumsData = Data("\(expectedHash)  agys-0.7.0-macos-universal.zip\n".utf8)
    let destApp = workDir.appendingPathComponent("Installed/agys.app")

    final class LaunchState: @unchecked Sendable {
      var launched = false
      var dest: URL?
      var tempRoot: URL?
      var newAppExists = false
    }
    let state = LaunchState()

    let suite = UserDefaults(suiteName: UUID().uuidString)!
    let u = Updater(defaults: suite)
    u.currentVersionProvider = { "0.6.2" }
    u.currentBundleURLProvider = { destApp }
    u.canReplaceInPlaceCheck = { _ in true }
    u.verifyCodeSign = { _ in true }
    u.downloadFile = { _, dst, onProgress in
      onProgress(0.5)
      try FileManager.default.copyItem(at: zipURL, to: dst)
      onProgress(1.0)
      return dst
    }
    u.fetchData = { _ in sumsData }

    let release = ReleaseInfo(
      version: try XCTUnwrap(SemVer("0.7.0")),
      tagName: "v0.7.0",
      htmlURL: URL(string: "https://github.com/gongchunru/agys/releases/tag/v0.7.0")!,
      zipAssetName: "agys-0.7.0-macos-universal.zip",
      zipDownloadURL: URL(
        string:
          "https://github.com/gongchunru/agys/releases/download/v0.7.0/agys-0.7.0-macos-universal.zip"
      )!,
      zipDigestSHA256: expectedHash,
      checksumsURL: URL(
        string: "https://github.com/gongchunru/agys/releases/download/v0.7.0/SHA256SUMS.txt")!,
      notes: ""
    )

    // 1. 校验和不匹配时必须直接拦截，不触发替换
    let badRelease = ReleaseInfo(
      version: release.version, tagName: release.tagName, htmlURL: release.htmlURL,
      zipAssetName: release.zipAssetName, zipDownloadURL: release.zipDownloadURL,
      zipDigestSHA256: String(repeating: "f", count: 64), checksumsURL: nil, notes: "")
    var terminated = false
    u.launchReplaceAndRelaunch = { _, _, _, _ in state.launched = true }
    u.terminateApp = { terminated = true }

    await u.installUpdate(badRelease)
    XCTAssertEqual(u.phase, .failed(.checksumMismatch, badRelease))
    XCTAssertFalse(state.launched)
    XCTAssertFalse(terminated)

    // 2. 路径不可写时应给出清晰错误
    u.canReplaceInPlaceCheck = { _ in false }
    await u.installUpdate(release)
    XCTAssertEqual(u.phase, .failed(.notWritableLocation, release))

    // 3. 完整链路校验通过后触发替换脚本并退出旧进程
    u.canReplaceInPlaceCheck = { _ in true }
    u.launchReplaceAndRelaunch = { _, newApp, dest, tempRoot in
      state.launched = true
      state.dest = dest
      state.tempRoot = tempRoot
      state.newAppExists = FileManager.default.fileExists(atPath: newApp.path)
    }
    await u.installUpdate(release)
    if let tempRoot = state.tempRoot {
      try? fm.removeItem(at: tempRoot)
    }
    XCTAssertTrue(state.launched)
    XCTAssertTrue(state.newAppExists)
    XCTAssertTrue(terminated)
    XCTAssertEqual(state.dest, destApp)
  }

  @MainActor func testUpdateBannerVisualRender() throws {
    let suite = UserDefaults(suiteName: UUID().uuidString)!
    let m = Model(cacheURL: nil, defaults: suite)
    m.accounts = [
      Account(number: 1, email: "alpha@example.org", alias: "Alpha", active: true),
      Account(number: 2, email: "beta@example.org", alias: "Beta", active: false),
    ]
    let base = String(decoding: fixture, as: UTF8.self)
    for a in m.accounts {
      m.quotas[a.id] = try Quota.read(
        Data(base.replacingOccurrences(of: "a@example.org", with: a.email).utf8),
        email: a.email)
    }
    let u = Updater(defaults: suite)
    u.currentVersionProvider = { "0.6.2" }
    u.phase = .available(
      ReleaseInfo(
        version: try XCTUnwrap(SemVer("0.7.0")),
        tagName: "v0.7.0",
        htmlURL: URL(string: "https://github.com/gongchunru/agys/releases/tag/v0.7.0")!,
        zipAssetName: "agys-0.7.0-macos-universal.zip",
        zipDownloadURL: URL(
          string:
            "https://github.com/gongchunru/agys/releases/download/v0.7.0/agys-0.7.0-macos-universal.zip"
        )!,
        zipDigestSHA256: String(repeating: "a", count: 64),
        checksumsURL: nil,
        notes: ""
      )
    )

    let prefs = UserDefaults(suiteName: UUID().uuidString)!
    prefs.set(true, forKey: "compact")
    prefs.set(true, forKey: "rings")
    prefs.set(true, forKey: "mail")
    prefs.set(AppLanguage.zh.rawValue, forKey: "language")

    let renderer = ImageRenderer(
      content: Panel(model: m, updater: u)
        .defaultAppStorage(prefs)
        .background(.background)
        .environment(\.colorScheme, .dark))
    renderer.scale = 2
    let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
    XCTAssertEqual(rep.pixelsWide, 1000)
    let out = NSTemporaryDirectory() + "agys-update-banner-zh.png"
    try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
    print(out)
  }

  func testInspectSwitchImpactDetectsAntigravityDesktopAndCLI() {
    let ps = """
      40911     1 ??       Tue Dec 15 08:46:45 2026 /Applications/Antigravity.app/Contents/MacOS/Antigravity --remote-debugging-port=0
      40945 40911 ??       Tue Dec 15 08:46:46 2026 /Applications/Antigravity.app/Contents/Resources/bin/language_server --standalone
      27257     1 ??       Tue Dec 15 12:07:58 2026 /Users/demo/Applications/agys.app/Contents/MacOS/agys
      29406 27244 ttys023  Thu Dec 10 19:10:37 2026 agy --conversation=abc-123
      """
    let impact = CLISessionMonitor.inspectSwitchImpact(ps, targetEmail: "b@example.org")
    XCTAssertTrue(impact.antigravityRunning)
    XCTAssertEqual(impact.runningCLISessions.map(\.pid), [29406])

    let cleanPS = "27257 1 ?? Tue Dec 15 12:07:58 2026 /Users/demo/Applications/agys.app/Contents/MacOS/agys\n"
    let clean = CLISessionMonitor.inspectSwitchImpact(cleanPS, targetEmail: "b@example.org")
    XCTAssertFalse(clean.antigravityRunning)
    XCTAssertTrue(clean.runningCLISessions.isEmpty)

    let zh = L10n(en: false)
    let en = L10n(en: true)
    XCTAssertTrue(zh.switchConfirmMessage(impact, locked: false).contains("Antigravity"))
    XCTAssertTrue(zh.switchConfirmMessage(impact, locked: false).contains("中断"))
    XCTAssertTrue(zh.switchConfirmMessage(impact, locked: false).contains("1 个运行中的 agy"))
    XCTAssertTrue(en.switchConfirmMessage(impact, locked: true).contains("cancel all active sessions"))
    XCTAssertTrue(en.switchConfirmMessage(clean, locked: false).contains("Cancel"))
  }

  @MainActor func testRequestSelectConfirmAndCancelFlow() async throws {
    let suite = UserDefaults(suiteName: UUID().uuidString)!
    let m = Model(cacheURL: nil, defaults: suite)
    let listA = "* 1  a@example.org\n  2  b@example.org"
    let listB = "  1  a@example.org\n* 2  b@example.org"
    m.accounts = Account.parse(Data(listA.utf8))
    for a in m.accounts { m.schedule[a.id] = Schedule(attempted: Date()) }

    var calls: [[String]] = []
    m.run = { args in
      calls.append(args)
      return Data(listB.utf8)
    }
    m.detectRunningCLI = { _ in [] }
    m.preflightSwitch = { _ in
      SwitchPreflight(antigravityRunning: true, runningCLISessions: [])
    }

    // 1. 发起切换请求后只进入待确认状态，未确认前绝不执行 use
    m.requestSelect(m.accounts[1])
    for _ in 0..<100 where m.preparingSwitch || m.pendingSwitch == nil {
      try await Task.sleep(for: .milliseconds(3))
    }
    XCTAssertEqual(m.pendingSwitch?.account.email, "b@example.org")
    XCTAssertEqual(m.pendingSwitch?.impact.antigravityRunning, true)
    XCTAssertTrue(calls.isEmpty, "must not run agyx use before confirmation")

    // 2. 取消后保持原账号，不执行任何切换
    m.cancelPendingSwitch()
    XCTAssertNil(m.pendingSwitch)
    XCTAssertTrue(calls.isEmpty)
    XCTAssertEqual(m.active?.email, "a@example.org")

    // 3. 再次请求并确认后才真正执行切换
    m.requestSelect(m.accounts[1])
    for _ in 0..<100 where m.preparingSwitch || m.pendingSwitch == nil {
      try await Task.sleep(for: .milliseconds(3))
    }
    m.confirmPendingSwitch()
    for _ in 0..<100 where m.switching != nil || m.listing || m.active?.email != "b@example.org" {
      try await Task.sleep(for: .milliseconds(3))
    }
    XCTAssertNil(m.pendingSwitch)
    XCTAssertEqual(calls, [["use", "b@example.org"], ["ls"]])
    XCTAssertEqual(m.active?.email, "b@example.org")
  }

  func testExtractLoggedInEmailFromLogDataAndHeadLimit() throws {
    let applyLog = Data(
      "I1215 11:26:43.207280 1 server_oauth.go:322] applyAuthResult: email=a@example.org, authMethod=consumer\n"
        .utf8)
    XCTAssertEqual(CLISessionMonitor.extractLoggedInEmail(fromLogData: applyLog), "a@example.org")

    let multiLog = Data(
      """
      I1215 11:26:43.207280 1 server_oauth.go:322] applyAuthResult: email=a@example.org, authMethod=consumer
      I1215 11:26:43.207543 1 server_oauth.go:340] OAuth: authenticated successfully as b@example.org
      """
      .utf8)
    XCTAssertEqual(CLISessionMonitor.extractLoggedInEmail(fromLogData: multiLog), "b@example.org")

    let emptyLog = Data("I1204 08:31:05.188774 142 auth.go:157] ChainedAuth: authenticated via keyring\n".utf8)
    XCTAssertNil(CLISessionMonitor.extractLoggedInEmail(fromLogData: emptyLog))

    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    // 认证记录在 32 KB 头部内：命中且 definitive = true
    let shortFile = dir.appendingPathComponent("short.log")
    try (Data(repeating: 0x20, count: 128) + applyLog).write(to: shortFile)
    let hit = CLISessionMonitor.extractLoggedInEmail(fromLogPath: shortFile.path)
    XCTAssertEqual(hit.email, "a@example.org")
    XCTAssertTrue(hit.definitive)

    // 文件较小且尚无邮箱：definitive = false（允许后续重扫）
    let tinyPendingFile = dir.appendingPathComponent("pending.log")
    try Data("starting up\n".utf8).write(to: tinyPendingFile)
    let pending = CLISessionMonitor.extractLoggedInEmail(fromLogPath: tinyPendingFile.path)
    XCTAssertNil(pending.email)
    XCTAssertFalse(pending.definitive)

    // 超过 maxBytes 且前部无邮箱：只读头部返回 nil 且 definitive = true
    let longFile = dir.appendingPathComponent("long.log")
    let padding = Data(repeating: UInt8(ascii: "x"), count: 40_000)
    try (padding + applyLog).write(to: longFile)
    let truncated = CLISessionMonitor.extractLoggedInEmail(fromLogPath: longFile.path)
    XCTAssertNil(truncated.email)
    XCTAssertTrue(truncated.definitive)
  }

  @MainActor func testLockedAccountSuppressesUnknownOnlyWarningAndTerminatesConfirmedOnly() async throws {
    let suite = UserDefaults(suiteName: UUID().uuidString)!
    let m = Model(cacheURL: nil, defaults: suite)
    let listA = "* 1  a@example.org\n  2  b@example.org"
    let listB = "  1  a@example.org\n* 2  b@example.org"
    m.accounts = Account.parse(Data(listA.utf8))
    for a in m.accounts { m.schedule[a.id] = Schedule(attempted: Date()) }
    m.lockActiveAccount = true

    let unknownOnly = RunningCLISession(
      pid: 2001, ppid: 1, tty: "ttys001", startedAt: Date(), email: nil)
    let confirmedOther = RunningCLISession(
      pid: 2002, ppid: 1, tty: "ttys002", startedAt: Date(), email: "a@example.org")

    m.run = { _ in Data(listB.utf8) }
    m.detectRunningCLI = { _ in [unknownOnly] }
    m.select(m.accounts[1])
    for _ in 0..<100 where m.switching != nil || m.listing || m.active?.email != "b@example.org" {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertTrue(
      m.cliWarningSessions.isEmpty,
      "when account lock is enabled and no confirmed conflict exists, unknown-only sessions should not trigger warning banner")

    var terminatedBatches: [[Int32]] = []
    m.terminateCLI = { pids in
      await MainActor.run { terminatedBatches.append(pids) }
      return Set(pids)
    }
    m.cliWarningSessions = [unknownOnly, confirmedOther]
    m.terminateConflictingCLISessions()
    for _ in 0..<100 where !m.terminatingPIDs.isEmpty || m.cliWarningSessions.count == 2 {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(terminatedBatches, [[2002]])
    XCTAssertEqual(m.cliWarningSessions, [unknownOnly])
  }

  func testTieredCLIWarningAndSwitchConfirmLocalization() {
    let zh = L10n(en: false)
    let en = L10n(en: true)

    XCTAssertEqual(zh.cliWarningTitle(confirmed: 3, unknown: 0), "检测到 3 个旧账号 agy 会话")
    XCTAssertEqual(zh.cliWarningTitle(confirmed: 3, unknown: 1), "检测到 3 个旧账号 agy 会话（另有 1 个未知）")
    XCTAssertEqual(en.cliWarningTitle(confirmed: 1, unknown: 0), "1 other-account agy session detected")
    XCTAssertEqual(en.cliWarningTitle(confirmed: 2, unknown: 1), "2 other-account agy sessions (+1 unknown)")

    let mixedImpact = SwitchPreflight(
      antigravityRunning: false,
      runningCLISessions: [
        RunningCLISession(pid: 101, ppid: 1, tty: "ttys001", startedAt: nil, email: "a@example.org"),
        RunningCLISession(pid: 102, ppid: 1, tty: "ttys002", startedAt: nil, email: nil),
      ])
    XCTAssertTrue(zh.switchConfirmMessage(mixedImpact, locked: true).contains("1 个旧账号"))
    XCTAssertTrue(zh.switchConfirmMessage(mixedImpact, locked: true).contains("1 个未知"))
    XCTAssertTrue(en.switchConfirmMessage(mixedImpact, locked: false).contains("1 other-account"))
    XCTAssertTrue(en.switchConfirmMessage(mixedImpact, locked: false).contains("1 unknown"))
  }

  @MainActor func testAccountIssueParsingAndVerifyLifecycle() async throws {
    // 1. 纯文本 403 Verify 报错（当前 agyx 实际返回形态）
    let plain403 = Data(
      #"[{"email":"v@example.org","groups":[],"error":"retrieveUserQuotaSummary: HTTP 403: Verify your account to continue."}]"#
        .utf8)
    do {
      _ = try Quota.read(plain403, email: "v@example.org")
      XCTFail("expected accountIssue")
    } catch Failure.accountIssue(let issue) {
      XCTAssertTrue(issue.needsVerification)
      XCTAssertNil(issue.verifyURL)
      XCTAssertTrue(issue.message.contains("Verify your account"))
    }

    // 2. 带显式 validationUrl 字段
    let withField = Data(
      #"[{"email":"v@example.org","groups":[],"error":"Verify your account","validationUrl":"https://accounts.google.com/verify?token=abc"}]"#
        .utf8)
    do {
      _ = try Quota.read(withField, email: "v@example.org")
      XCTFail("expected accountIssue")
    } catch Failure.accountIssue(let issue) {
      XCTAssertTrue(issue.needsVerification)
      XCTAssertEqual(issue.verifyURL?.absoluteString, "https://accounts.google.com/verify?token=abc")
    }

    // 3. 报错文本内嵌 https URL（自动剔除结尾标点）且拒绝非 https scheme
    let inline = AccountIssue.parse(
      message: "HTTP 403: Verify at https://accounts.google.com/verify?x=1.")
    XCTAssertEqual(inline?.verifyURL?.absoluteString, "https://accounts.google.com/verify?x=1")
    XCTAssertEqual(inline?.needsVerification, true)

    let badScheme = AccountIssue.parse(
      message: "HTTP 403: Verify your account", explicitURL: "javascript:alert(1)")
    XCTAssertNil(badScheme?.verifyURL)
    XCTAssertEqual(badScheme?.needsVerification, true)

    let nonVerify = AccountIssue.parse(message: "HTTP 503: Service Unavailable")
    XCTAssertEqual(nonVerify?.needsVerification, false)

    // 4. Model 刷新先捕获 issue，恢复后自动清除
    let suite = UserDefaults(suiteName: UUID().uuidString)!
    let m = Model(cacheURL: nil, defaults: suite)
    m.fetchProfileName = { _ in nil }
    m.fetchAvatar = { _ in nil }
    m.accounts = [Account(number: 7, email: "v@example.org", alias: "", active: false)]
    var shouldFail = true
    let okData = Data(
      String(decoding: fixture, as: UTF8.self)
        .replacingOccurrences(of: "a@example.org", with: "v@example.org").utf8)
    m.run = { _ in shouldFail ? plain403 : okData }

    m.refresh(m.accounts[0])
    for _ in 0..<100 where !m.busy.isEmpty || m.issues["v@example.org"] == nil {
      try await Task.sleep(for: .milliseconds(3))
    }
    XCTAssertEqual(m.issues["v@example.org"]?.needsVerification, true)

    shouldFail = false
    m.refresh(m.accounts[0])
    for _ in 0..<100 where !m.busy.isEmpty || m.issues["v@example.org"] != nil {
      try await Task.sleep(for: .milliseconds(3))
    }
    XCTAssertNil(m.issues["v@example.org"])
    XCTAssertEqual(m.quotas["v@example.org"]?.minPercent, 42)
  }

  @MainActor func testVerifyIssueVisualRender() throws {
    let suite = UserDefaults(suiteName: UUID().uuidString)!
    let m = Model(cacheURL: nil, defaults: suite)
    m.accounts = [
      Account(number: 1, email: "alpha@example.org", alias: "Alpha", active: true),
      Account(number: 7, email: "verify7@example.org", alias: "Account 7", active: false),
      Account(number: 8, email: "verify8@example.org", alias: "Account 8", active: false),
    ]
    let base = String(decoding: fixture, as: UTF8.self)
    m.quotas["alpha@example.org"] = try Quota.read(
      Data(base.replacingOccurrences(of: "a@example.org", with: "alpha@example.org").utf8),
      email: "alpha@example.org")
    m.issues["verify7@example.org"] = AccountIssue.parse(
      message: "retrieveUserQuotaSummary: HTTP 403: Verify your account to continue.")
    m.issues["verify8@example.org"] = AccountIssue.parse(
      message: "retrieveUserQuotaSummary: HTTP 403: Verify your account to continue.",
      explicitURL: "https://accounts.google.com/v3/signin/verify?id=demo")

    let prefs = UserDefaults(suiteName: UUID().uuidString)!
    prefs.set(true, forKey: "compact")
    prefs.set(true, forKey: "rings")
    prefs.set(true, forKey: "mail")
    prefs.set(AppLanguage.zh.rawValue, forKey: "language")

    for (expanded, name) in [
      (Set<String>(), "agys-verify-compact-zh.png"),
      (Set<String>(["verify7@example.org", "verify8@example.org"]), "agys-verify-expanded-zh.png"),
    ] {
      let renderer = ImageRenderer(
        content: Panel(model: m, initialExpanded: expanded)
          .defaultAppStorage(prefs)
          .background(.background)
          .environment(\.colorScheme, .dark))
      renderer.scale = 2
      let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
      XCTAssertEqual(rep.pixelsWide, 1000)
      let out = NSTemporaryDirectory() + name
      try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
      print(out)
    }
  }

  func testProfileNameResolverDecodingAndParsing() {
    // 1. 明文 JSON 多种 token 键位
    XCTAssertEqual(
      ProfileNameResolver.decodeAccessToken(from: #"{"access_token":"tok-plain"}"#),
      "tok-plain")
    XCTAssertEqual(
      ProfileNameResolver.decodeAccessToken(from: #"{"accessToken":"tok-camel"}"#),
      "tok-camel")
    XCTAssertEqual(
      ProfileNameResolver.decodeAccessToken(from: #"{"token":{"access_token":"tok-nested"}}"#),
      "tok-nested")

    // 2. go-keyring-base64 格式与 macOS Keychain 返回的 hex(go-keyring-base64(...)) 格式
    let rawJSON = #"{"access_token":"tok-keyring-123","token_type":"Bearer"}"#
    let keyringStr = "go-keyring-base64:" + Data(rawJSON.utf8).base64EncodedString()
    XCTAssertEqual(ProfileNameResolver.decodeAccessToken(from: keyringStr), "tok-keyring-123")
    let hexEncoded = Data(keyringStr.utf8).map { String(format: "%02x", $0) }.joined()
    XCTAssertEqual(ProfileNameResolver.decodeAccessToken(from: hexEncoded), "tok-keyring-123")

    // 3. 非法/空值
    XCTAssertNil(ProfileNameResolver.decodeAccessToken(from: ""))
    XCTAssertNil(ProfileNameResolver.decodeAccessToken(from: "not-json"))
    XCTAssertNil(ProfileNameResolver.decodeAccessToken(from: #"{"access_token":"   "}"#))

    // 4. Google OIDC userinfo 解析
    XCTAssertEqual(
      ProfileNameResolver.parseDisplayName(
        from: Data(#"{"name":"Alex Chen","given_name":"Alex","family_name":"Chen"}"#.utf8)),
      "Alex Chen")
    XCTAssertEqual(
      ProfileNameResolver.parseDisplayName(
        from: Data(#"{"given_name":"Jordan","family_name":"Rivera"}"#.utf8)),
      "Jordan Rivera")
    XCTAssertEqual(
      ProfileNameResolver.parseDisplayName(from: Data(#"{"name":"  ","given_name":"Solo"}"#.utf8)),
      "Solo")
    XCTAssertNil(ProfileNameResolver.parseDisplayName(from: Data(#"{"name":"  "}"#.utf8)))
    XCTAssertNil(ProfileNameResolver.parseDisplayName(from: Data("invalid".utf8)))

    // 5. 付费会员档位判定
    XCTAssertTrue(TierBadge.ultra.isPaidMember)
    XCTAssertTrue(TierBadge.pro.isPaidMember)
    XCTAssertFalse(TierBadge.starter.isPaidMember)
    XCTAssertFalse(TierBadge.free.isPaidMember)
    XCTAssertFalse(TierBadge.other("Basic").isPaidMember)
  }

  @MainActor func testProfileNamesCacheAndMembersOnlyFilter() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let cacheURL = dir.appendingPathComponent("cache.json")
    defer { try? FileManager.default.removeItem(at: dir) }

    let suite = UserDefaults(suiteName: UUID().uuidString)!
    let m = Model(cacheURL: cacheURL, defaults: suite)
    m.refreshDelay = {}
    m.detectRunningCLI = { _ in [] }

    let listOutput = Data(
      """
      *1 u1@example.org
       2 p1@example.org Work Pro
       3 s1@example.org
       4 f1@example.org
       5 pending@example.org
      """.utf8)

    func makeQuotaJSON(email: String, tier: String) -> Data {
      let raw = String(decoding: fixture, as: UTF8.self)
        .replacingOccurrences(
          of: #""email":"a@example.org""#,
          with: #""email":"\#(email)","tier":"\#(tier)""#)
      return Data(raw.utf8)
    }

    m.run = { args in
      if args.first == "ls" { return listOutput }
      if args.first == "usage", args.count >= 2 {
        switch args[1] {
        case "u1@example.org": return makeQuotaJSON(email: "u1@example.org", tier: "Google AI Ultra")
        case "p1@example.org": return makeQuotaJSON(email: "p1@example.org", tier: "Google AI Pro")
        case "s1@example.org": return makeQuotaJSON(email: "s1@example.org", tier: "Starter")
        case "f1@example.org": return makeQuotaJSON(email: "f1@example.org", tier: "Free")
        default: throw Failure.invalid
        }
      }
      return Data()
    }

    actor NameStore {
      var names: [String: String] = [
        "u1@example.org": "Alex Chen",
        "p1@example.org": "Jordan Rivera",
        "s1@example.org": "Taylor Wu",
      ]
      func get(_ email: String) -> String? { names[email] }
      func set(_ email: String, _ name: String) { names[email] = name }
    }
    let store = NameStore()
    m.fetchProfileName = { email in await store.get(email) }
    m.fetchAvatar = { _ in nil }

    await m.sync(all: true)
    for _ in 0..<200
    where m.isBatchRefreshing || !m.busy.isEmpty || m.profileNames["u1@example.org"] == nil
      || m.profileNames["s1@example.org"] == nil
    {
      try await Task.sleep(for: .milliseconds(5))
    }

    // 显示名称优先级：CLI alias > Google 真实账号名 > 邮箱前缀
    let accByEmail = Dictionary(uniqueKeysWithValues: m.accounts.map { ($0.email, $0) })
    let u1 = try XCTUnwrap(accByEmail["u1@example.org"])
    let p1 = try XCTUnwrap(accByEmail["p1@example.org"])
    let s1 = try XCTUnwrap(accByEmail["s1@example.org"])
    let f1 = try XCTUnwrap(accByEmail["f1@example.org"])
    XCTAssertEqual(m.defaultDisplayName(for: u1), "Alex Chen")
    XCTAssertEqual(m.defaultDisplayName(for: p1), "Work Pro")
    XCTAssertEqual(m.defaultDisplayName(for: s1), "Taylor Wu")
    XCTAssertEqual(m.defaultDisplayName(for: f1), "f1")

    // 会员过滤：保留 Ultra / Pro 以及尚未拉取到 tier 的账号，过滤 Starter / Free
    XCTAssertEqual(m.visibleAccounts(membersOnly: false).count, 5)
    let visiblePaid = m.visibleAccounts(membersOnly: true).map(\.email)
    XCTAssertEqual(visiblePaid, ["u1@example.org", "p1@example.org", "pending@example.org"])

    // 单行手动刷新会强制拉取更新后的 Google 账号名
    await store.set("u1@example.org", "Alex Chen Updated")
    m.refresh(u1)
    for _ in 0..<200
    where !m.busy.isEmpty || m.profileNames["u1@example.org"] != "Alex Chen Updated"
    {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(m.defaultDisplayName(for: u1), "Alex Chen Updated")

    // 等待异步缓存落盘并验证重启恢复
    for _ in 0..<200 {
      if let snap = QuotaCache.load(from: cacheURL),
        snap.profileNames?["u1@example.org"] == "Alex Chen Updated"
      {
        break
      }
      try await Task.sleep(for: .milliseconds(5))
    }
    let reloaded = Model(cacheURL: cacheURL, defaults: suite)
    XCTAssertEqual(reloaded.profileNames["u1@example.org"], "Alex Chen Updated")
    XCTAssertEqual(reloaded.profileNames["s1@example.org"], "Taylor Wu")

    // 副标题文案校验
    let zh = L10n(language: AppLanguage.zh.rawValue)
    let en = L10n(language: AppLanguage.en.rawValue)
    XCTAssertEqual(zh.subtitle(count: 7, visible: 5, membersOnly: true), "Gemini 剩余额度 · 5/7 个会员账号")
    XCTAssertEqual(zh.subtitle(count: 7, visible: 7, membersOnly: false), "Gemini 剩余额度 · 7 个账号")
    XCTAssertEqual(en.subtitle(count: 7, visible: 5, membersOnly: true), "Gemini Quota · 5/7 paid accounts")
    XCTAssertEqual(en.subtitle(count: 7, visible: 7, membersOnly: false), "Gemini Quota · 7 accounts")
  }

  @MainActor func testProfileNameAndMembersOnlyVisualRender() throws {
    let base = String(decoding: fixture, as: UTF8.self)
    func quota(_ email: String, tier: String) throws -> Quota {
      let raw = base.replacingOccurrences(
        of: #""email":"a@example.org""#,
        with: #""email":"\#(email)","tier":"\#(tier)""#)
      return try Quota.read(Data(raw.utf8), email: email)
    }

    let suite = UserDefaults(suiteName: UUID().uuidString)!
    let m = Model(cacheURL: nil, defaults: suite)
    m.fetchProfileName = { _ in nil }
    m.fetchAvatar = { _ in nil }
    m.accounts = [
      Account(number: 1, email: "u1.studio@example.org", alias: "", active: true),
      Account(number: 2, email: "p2.dev@example.org", alias: "", active: false),
      Account(number: 3, email: "s3.trial@example.org", alias: "", active: false),
      Account(number: 4, email: "f4.free@example.org", alias: "", active: false),
    ]
    m.quotas["u1.studio@example.org"] = try quota("u1.studio@example.org", tier: "Google AI Ultra")
    m.quotas["p2.dev@example.org"] = try quota("p2.dev@example.org", tier: "Google AI Pro")
    m.quotas["s3.trial@example.org"] = try quota("s3.trial@example.org", tier: "Starter")
    m.quotas["f4.free@example.org"] = try quota("f4.free@example.org", tier: "Free")
    m.profileNames = [
      "u1.studio@example.org": "Alex Chen",
      "p2.dev@example.org": "Jordan Rivera",
      "s3.trial@example.org": "Taylor Wu",
    ]

    let allPrefs = UserDefaults(suiteName: UUID().uuidString)!
    allPrefs.set(true, forKey: "compact")
    allPrefs.set(true, forKey: "rings")
    allPrefs.set(true, forKey: "mail")
    allPrefs.set(false, forKey: "membersOnly")
    allPrefs.set(AppLanguage.zh.rawValue, forKey: "language")

    let paidPrefs = UserDefaults(suiteName: UUID().uuidString)!
    paidPrefs.set(true, forKey: "compact")
    paidPrefs.set(true, forKey: "rings")
    paidPrefs.set(true, forKey: "mail")
    paidPrefs.set(true, forKey: "membersOnly")
    paidPrefs.set(AppLanguage.zh.rawValue, forKey: "language")

    // 空状态场景：全是 Starter 账号且开启仅看会员
    let emptyModel = Model(cacheURL: nil, defaults: UserDefaults(suiteName: UUID().uuidString)!)
    emptyModel.fetchProfileName = { _ in nil }
    emptyModel.accounts = [
      Account(number: 1, email: "s1@example.org", alias: "", active: true),
      Account(number: 2, email: "s2@example.org", alias: "", active: false),
    ]
    emptyModel.quotas["s1@example.org"] = try quota("s1@example.org", tier: "Starter")
    emptyModel.quotas["s2@example.org"] = try quota("s2@example.org", tier: "Free")

    for (targetModel, prefs, fileName) in [
      (m, allPrefs, "agys-profile-all-zh.png"),
      (m, paidPrefs, "agys-profile-members-zh.png"),
      (emptyModel, paidPrefs, "agys-profile-members-empty-zh.png"),
    ] {
      let renderer = ImageRenderer(
        content: Panel(model: targetModel)
          .defaultAppStorage(prefs)
          .background(.background)
          .environment(\.colorScheme, .dark))
      renderer.scale = 2
      let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
      XCTAssertEqual(rep.pixelsWide, 1000)
      let out = NSTemporaryDirectory() + fileName
      try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
      print(out)
    }
  }

  func testQuotaLimitedImportOutputParsing() {
    XCTAssertEqual(Model.quotaLimitedEmail(from: Data("quota-limited a@example.com\n".utf8)), "a@example.com")
    XCTAssertNil(Model.quotaLimitedEmail(from: Data()))
    XCTAssertNil(Model.quotaLimitedEmail(from: Data("saved a@example.com".utf8)))
  }
}

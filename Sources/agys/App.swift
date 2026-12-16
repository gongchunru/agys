import AppKit
import CryptoKit
import SwiftUI

@main struct AgysApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  var body: some Scene {
    Settings { EmptyView() }
  }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
  private var controller: StatusBarController?
  private var refreshTask: Task<Void, Never>?
  private var pinGuardTask: Task<Void, Never>?
  private var updateCheckTask: Task<Void, Never>?

  func applicationDidFinishLaunching(_ notification: Notification) {
    let model = Model()
    let updater = Updater()
    let ctrl = StatusBarController(model: model, updater: updater)
    ctrl.start()
    controller = ctrl
    refreshTask = Task {
      await model.sync()
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(60), tolerance: .seconds(5))
        if model.minutes > 0 { await model.sync() }
      }
    }
    pinGuardTask = Task {
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(10), tolerance: .seconds(2))
        if model.lockActiveAccount {
          await model.guardPinnedAccount()
        }
      }
    }
    updateCheckTask = Task {
      try? await Task.sleep(for: .seconds(15), tolerance: .seconds(3))
      while !Task.isCancelled {
        await updater.checkForUpdates(manual: false)
        try? await Task.sleep(for: .seconds(12 * 60 * 60), tolerance: .seconds(300))
      }
    }
  }

  func applicationWillTerminate(_ notification: Notification) {
    refreshTask?.cancel()
    pinGuardTask?.cancel()
    updateCheckTask?.cancel()
    controller?.stop()
  }
}

final class FloatingPanel: NSPanel {
  var onEscape: (@MainActor () -> Void)?
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
  override func cancelOperation(_ sender: Any?) { onEscape?() }
}

/// 防止点击状态栏图标关闭弹窗时，windowDidResignKey / 外部点击监听先关闭面板，
/// 紧接着同一次点击触发按钮 action 导致弹窗消失后又瞬间重弹。
struct PanelToggleGuard {
  private var lastDismissedUptime: TimeInterval?
  private var lastDismissedEventNumber: Int?
  private var dismissedNearStatusButton = false
  let suppressWindow: TimeInterval

  init(suppressWindow: TimeInterval = 0.3) {
    self.suppressWindow = suppressWindow
  }

  mutating func recordAutoDismiss(
    uptime: TimeInterval,
    eventNumber: Int?,
    nearStatusButton: Bool
  ) {
    lastDismissedUptime = uptime
    lastDismissedEventNumber = eventNumber
    dismissedNearStatusButton = nearStatusButton
  }

  mutating func clear() {
    lastDismissedUptime = nil
    lastDismissedEventNumber = nil
    dismissedNearStatusButton = false
  }

  mutating func shouldSuppressReopen(
    uptime: TimeInterval,
    eventNumber: Int?
  ) -> Bool {
    defer { clear() }
    guard let dismissedAt = lastDismissedUptime else { return false }
    let elapsed = uptime - dismissedAt
    guard elapsed >= 0, elapsed <= suppressWindow else { return false }
    if let prev = lastDismissedEventNumber, let curr = eventNumber, prev != 0, curr != 0 {
      return prev == curr
    }
    return dismissedNearStatusButton
  }
}

@MainActor final class StatusBarController: NSObject, NSWindowDelegate {
  let model: Model
  let updater: Updater
  private var statusItem: NSStatusItem?
  private var panel: FloatingPanel?
  private var hostingController: NSHostingController<AnyView>?
  private var globalMonitor: Any?
  private var anchorTopY: CGFloat = 0
  private var anchorMidX: CGFloat = 0
  private var anchorScreen: NSScreen?
  private var lastMeasuredSize: CGSize?
  private var toggleGuard = PanelToggleGuard()

  init(model: Model, updater: Updater = Updater()) {
    self.model = model
    self.updater = updater
    super.init()
  }

  static let panelWidth: CGFloat = 500

  static func anchoredFrame(
    anchorTopY: CGFloat, anchorMidX: CGFloat, size: NSSize, visibleFrame: NSRect
  ) -> NSRect {
    let w = max(panelWidth, ceil(size.width))
    let maxHeight = max(150, visibleFrame.height - 16)
    let h = max(120, ceil(min(size.height, maxHeight)))
    let rawTopY = anchorTopY > visibleFrame.minY + 100 ? anchorTopY : visibleFrame.maxY - 6
    let topY = max(visibleFrame.minY + h + 8, min(rawTopY, visibleFrame.maxY - 6))
    let x = max(
      visibleFrame.minX + 8,
      min((anchorMidX - w / 2).rounded(), visibleFrame.maxX - w - 8)
    )
    return NSRect(x: x, y: topY - h, width: w, height: h)
  }

  func start() {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    if let button = item.button {
      button.target = self
      button.action = #selector(togglePanel)
      button.sendAction(on: [.leftMouseDown])
    }
    statusItem = item
    buildPanel()
    observeStatusIcon()
  }

  func stop() {
    removeGlobalMonitor()
    panel?.orderOut(nil)
    if let item = statusItem {
      NSStatusBar.system.removeStatusItem(item)
      statusItem = nil
    }
  }

  static func roundedMask(radius: CGFloat) -> NSImage {
    let edge = radius * 2 + 1
    let img = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
      NSColor.black.setFill()
      NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
      return true
    }
    img.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
    img.resizingMode = .stretch
    return img
  }

  private func buildPanel() {
    let p = FloatingPanel(
      contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: 200),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = true
    p.level = .statusBar
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    p.hidesOnDeactivate = false
    p.isMovable = false
    p.delegate = self
    p.onEscape = { [weak self] in self?.closePanel() }

    let visual = NSVisualEffectView(
      frame: NSRect(x: 0, y: 0, width: Self.panelWidth, height: 200))
    visual.material = .popover
    visual.blendingMode = .behindWindow
    visual.state = .active
    visual.autoresizingMask = [.width, .height]
    // 用 maskImage 裁圆角：layer.cornerRadius 裁不掉 behindWindow 模糊层，
    // 四角会露出方形白边，窗口阴影也会按矩形算。
    visual.maskImage = Self.roundedMask(radius: 15)

    let root = AnyView(
      Panel(model: model, updater: updater)
        .overlay(
          RoundedRectangle(cornerRadius: 15)
            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
        )
        .onGeometryChange(for: CGSize.self) { $0.size } action: { [weak self] size in
          self?.applyMeasuredSize(size)
        }
    )
    let hc = NSHostingController(rootView: root)
    hc.sizingOptions = []
    hc.view.frame = visual.bounds
    hc.view.autoresizingMask = [.width, .height]
    visual.addSubview(hc.view)

    p.contentView = visual
    panel = p
    hostingController = hc
  }

  private func observeStatusIcon() {
    withObservationTracking {
      // 菜单栏始终显示 logo（"sparkles" 对应 MenuBarLogo.png），额度高低只看百分比
      statusItem?.button?.image = MenuBarIcon.image(symbol: "sparkles", text: model.statusText)
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        self?.observeStatusIcon()
      }
    }
  }

  @objc private func togglePanel() {
    if panel?.isVisible == true {
      toggleGuard.clear()
      closePanel()
    } else if toggleGuard.shouldSuppressReopen(
      uptime: ProcessInfo.processInfo.systemUptime,
      eventNumber: Self.mouseDownEventNumber(NSApp.currentEvent)
    ) {
      return
    } else {
      openPanel()
    }
  }

  private func openPanel() {
    guard let panel, let button = statusItem?.button, let btnWindow = button.window else { return }
    toggleGuard.clear()
    let btnFrame = btnWindow.convertToScreen(button.convert(button.bounds, to: nil))
    let screen = btnWindow.screen ?? NSScreen.main ?? NSScreen.screens.first
    let vis = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    anchorScreen = screen
    if btnFrame.width > 0 && btnFrame.minY > vis.minY + 100 {
      anchorTopY = min(btnFrame.minY - 6, vis.maxY - 6)
      anchorMidX = btnFrame.midX
    } else {
      anchorTopY = vis.maxY - 6
      if anchorMidX <= vis.minX { anchorMidX = vis.maxX - 240 }
    }

    syncPanelFrame(allowFallback: true)
    NSApp.activate(ignoringOtherApps: true)
    panel.makeKeyAndOrderFront(nil)
    panel.makeFirstResponder(nil)
    panel.invalidateShadow()
    button.highlight(true)
    installGlobalMonitor()
    Task { await model.sync(retryFailed: true) }
    Task { await updater.checkForUpdates(manual: false) }
  }

  private func closePanel() {
    removeGlobalMonitor()
    panel?.orderOut(nil)
    statusItem?.button?.highlight(false)
  }

  private func isMouseInStatusButton() -> Bool {
    guard let button = statusItem?.button, let btnWindow = button.window else { return false }
    let rect = btnWindow.convertToScreen(button.convert(button.bounds, to: nil))
    guard rect.width > 0, rect.height > 0 else { return false }
    return rect.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation)
  }

  private static func mouseDownEventNumber(_ event: NSEvent?) -> Int? {
    guard let event else { return nil }
    switch event.type {
    case .leftMouseDown, .rightMouseDown, .otherMouseDown:
      return event.eventNumber != 0 ? event.eventNumber : nil
    default:
      return nil
    }
  }

  private func closeIfAllowed(event: NSEvent? = NSApp.currentEvent) {
    guard let panel, panel.isVisible else { return }
    guard panel.attachedSheet == nil, NSApp.modalWindow == nil else { return }
    toggleGuard.recordAutoDismiss(
      uptime: ProcessInfo.processInfo.systemUptime,
      eventNumber: Self.mouseDownEventNumber(event),
      nearStatusButton: isMouseInStatusButton()
    )
    closePanel()
  }

  private func applyMeasuredSize(_ size: CGSize) {
    guard size.width > 1, size.height > 1 else { return }
    lastMeasuredSize = size
    if anchorTopY > 0 {
      applyPanelSize(size)
    }
  }

  private func syncPanelFrame(allowFallback: Bool = false) {
    if let hc = hostingController {
      let measured = hc.sizeThatFits(
        in: CGSize(width: Self.panelWidth, height: .greatestFiniteMagnitude))
      if measured.width > 1 && measured.height > 1 {
        lastMeasuredSize = measured
        applyPanelSize(measured)
        return
      }
    }
    if let saved = lastMeasuredSize, saved.width > 1, saved.height > 1 {
      applyPanelSize(saved)
      return
    }
    if allowFallback {
      applyPanelSize(CGSize(width: Self.panelWidth, height: max(220, panel?.frame.height ?? 220)))
    }
  }

  private func applyPanelSize(_ size: CGSize) {
    guard let panel, anchorTopY > 0 else { return }
    let vis =
      (anchorScreen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
      ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    let target = Self.anchoredFrame(
      anchorTopY: anchorTopY,
      anchorMidX: anchorMidX,
      size: size,
      visibleFrame: vis
    )
    if abs(panel.frame.origin.x - target.origin.x) > 0.5
      || abs(panel.frame.origin.y - target.origin.y) > 0.5
      || abs(panel.frame.size.width - target.size.width) > 0.5
      || abs(panel.frame.size.height - target.size.height) > 0.5
    {
      panel.setFrame(target, display: true)
      let bounds = NSRect(origin: .zero, size: target.size)
      panel.contentView?.frame = bounds
      hostingController?.view.frame = bounds
      panel.invalidateShadow()
    }
  }

  private func installGlobalMonitor() {
    removeGlobalMonitor()
    globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
      [weak self] event in
      Task { @MainActor [weak self] in
        self?.closeIfAllowed(event: event)
      }
    }
  }

  private func removeGlobalMonitor() {
    if let monitor = globalMonitor {
      NSEvent.removeMonitor(monitor)
      globalMonitor = nil
    }
  }

  func windowDidResignKey(_ notification: Notification) {
    closeIfAllowed()
  }
}

@MainActor enum MenuBarIcon {
  private static var cache: [String: NSImage] = [:]

  static func image(symbol: String, text: String) -> NSImage {
    let key = "\(symbol)|\(text)"
    if let hit = cache[key] { return hit }
    let img = render(symbol: symbol, text: text)
    if cache.count > 32 { cache.removeAll(keepingCapacity: true) }
    cache[key] = img
    return img
  }

  static func render(symbol: String, text: String) -> NSImage {
    let scale: CGFloat = 2
    let height: CGFloat = 18
    let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
    let attrs: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: NSColor.black,
    ]
    let textSize = (text as NSString).size(withAttributes: attrs)
    let config = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .semibold)
      .applying(.init(paletteColors: [.black]))
    let sym: NSImage? = {
      if symbol == "sparkles", let url = Bundle.main.url(forResource: "MenuBarLogo", withExtension: "png"),
        let logo = NSImage(contentsOf: url)
      {
        // 正常状态用品牌 logo（单色模板，随菜单栏深浅自动变色）；告警状态仍用系统符号
        let h: CGFloat = 14
        logo.size = NSSize(width: (h * logo.size.width / logo.size.height).rounded(), height: h)
        return logo
      }
      return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(config)
    }()
    let symSize = sym?.size ?? .zero
    let gap: CGFloat = symSize.width > 0 ? 4 : 0
    let padX: CGFloat = 1
    let width = ceil(padX * 2 + symSize.width + gap + textSize.width)

    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil,
      pixelsWide: max(1, Int(ceil(width * scale))),
      pixelsHigh: Int(ceil(height * scale)),
      bitsPerSample: 8,
      samplesPerPixel: 4,
      hasAlpha: true,
      isPlanar: false,
      colorSpaceName: .deviceRGB,
      bytesPerRow: 0,
      bitsPerPixel: 0
    )!
    rep.size = NSSize(width: width, height: height)

    if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = ctx
      ctx.imageInterpolation = .high
      if let sym {
        let symRect = NSRect(
          x: padX,
          y: ((height - symSize.height) / 2).rounded(),
          width: symSize.width,
          height: symSize.height
        )
        sym.draw(in: symRect, from: .zero, operation: .sourceOver, fraction: 1)
      }
      let textRect = NSRect(
        x: padX + symSize.width + gap,
        y: ((height - textSize.height) / 2).rounded(),
        width: ceil(textSize.width),
        height: ceil(textSize.height)
      )
      (text as NSString).draw(in: textRect, withAttributes: attrs)
      NSGraphicsContext.restoreGraphicsState()
    }

    let img = NSImage(size: NSSize(width: width, height: height))
    img.addRepresentation(rep)
    img.isTemplate = true
    return img
  }
}

struct Panel: View {
  @Bindable var model: Model
  @Bindable var updater: Updater
  @AppStorage("compact") var compact = false
  @AppStorage("name") var name = true
  @AppStorage("mail") var mail = false
  @AppStorage("membersOnly") var membersOnly = false
  @AppStorage("privacy") var privacy = false
  @AppStorage("rings") var rings = false
  @AppStorage("language") var language = AppLanguage.system.rawValue
  @State var editing: Account?
  @State var nickname = ""
  @State var removing: Account?
  @State var confirm = false
  @State var showingEditor = false
  @State var hoveredHint: String?
  @State var toastMessage: String?
  @State var toastTask: Task<Void, Never>?
  @State var toggled: Set<String>
  @State var cliWarningExpanded: Bool
  var l10n: L10n { L10n(language: language) }
  init(
    model: Model,
    updater: Updater = Updater(),
    initialExpanded: Set<String> = [],
    initialCLIWarningExpanded: Bool = false
  ) {
    self.model = model
    self.updater = updater
    _toggled = State(initialValue: initialExpanded)
    _cliWarningExpanded = State(initialValue: initialCLIWarningExpanded)
  }
  func isExpanded(_ a: Account) -> Bool {
    compact ? toggled.contains(a.id) : !toggled.contains(a.id)
  }
  func toggleExpand(_ a: Account) {
    if toggled.contains(a.id) { toggled.remove(a.id) } else { toggled.insert(a.id) }
  }
  func key(_ a: Account) -> String {
    "nickname." + Data(SHA256.hash(data: Data(a.email.utf8))).base64EncodedString()
  }
  func displayName(for a: Account) -> String {
    let saved = UserDefaults.standard.string(forKey: key(a)) ?? ""
    return saved.isEmpty ? model.defaultDisplayName(for: a) : saved
  }
  func showToast(_ message: String, seconds: Double = 2.8) {
    toastTask?.cancel()
    toastMessage = message
    toastTask = Task {
      try? await Task.sleep(for: .seconds(seconds))
      guard !Task.isCancelled else { return }
      toastMessage = nil
    }
  }
  var body: some View {
    let t = l10n
    let visibleAccounts = model.visibleAccounts(membersOnly: membersOnly)
    VStack(spacing: 12) {
      HStack(spacing: 10) {
        if let logo = NSImage(named: "AppIcon") {
          Image(nsImage: logo).resizable().scaledToFit().frame(width: 34, height: 34)
        } else {
          Image(systemName: "sparkles").font(.title2).foregroundStyle(.blue)
        }
        VStack(alignment: .leading) {
          Text("agys").font(.title3.bold())
          Text(
            t.subtitle(
              count: model.accounts.count, visible: visibleAccounts.count, membersOnly: membersOnly)
          ).font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
        Button {
          privacy.toggle()
        } label: {
          Image(systemName: privacy ? "eye.slash" : "eye")
            .foregroundStyle(privacy ? Color.blue : Color.primary)
            .frame(width: 22, height: 22)
            .contentShape(Rectangle())
        }.help(privacy ? t.tipShowPlain : t.tipMaskPrivacy)
        Button {
          withAnimation(.snappy(duration: 0.18)) {
            rings.toggle()
          }
        } label: {
          Group {
            if rings {
              ZStack {
                Circle()
                  .stroke(Color.secondary.opacity(0.35), lineWidth: 1.6)
                Circle()
                  .trim(from: 0, to: 0.72)
                  .stroke(
                    Color.blue,
                    style: StrokeStyle(lineWidth: 1.6, lineCap: .round)
                  )
                  .rotationEffect(.degrees(-90))
              }
              .frame(width: 14, height: 14)
            } else {
              VStack(alignment: .leading, spacing: 3.5) {
                ZStack(alignment: .leading) {
                  Capsule().fill(Color.secondary.opacity(0.35))
                  Capsule().fill(Color.primary).frame(width: 10.5)
                }
                .frame(width: 14, height: 3.5)
                ZStack(alignment: .leading) {
                  Capsule().fill(Color.secondary.opacity(0.35))
                  Capsule().fill(Color.primary).frame(width: 6.5)
                }
                .frame(width: 14, height: 3.5)
              }
              .frame(width: 14, height: 14)
            }
          }
          .frame(width: 22, height: 22)
          .contentShape(Rectangle())
        }.help(rings ? t.tipSwitchToBars : t.tipSwitchToRings)
        Button {
          compact.toggle()
          toggled.removeAll()
        } label: {
          Image(systemName: compact ? "rectangle.grid.1x2" : "list.bullet")
            .frame(width: 22, height: 22)
            .contentShape(Rectangle())
        }.help(compact ? t.tipExpandAll : t.tipCompactList)
        Button {
          Task { await model.sync(all: true) }
        } label: {
          if model.listing || model.isBatchRefreshing {
            ProgressView()
              .controlSize(.small)
              .frame(width: 22, height: 22)
          } else {
            Image(systemName: "arrow.clockwise")
              .frame(width: 22, height: 22)
              .contentShape(Rectangle())
          }
        }
        .disabled(model.listing || model.isBatchRefreshing || model.switching != nil)
        .help(
          model.batchProgress.map { t.refreshProgress(current: $0.current, total: $0.total) }
            ?? t.tipRefreshAll)
        Menu {
          Button(t.menuAddAccount) { model.add() }.disabled(model.login != nil || model.listing)
          Button(t.menuImportCurrent) { model.manage(["import"]) }
            .disabled(
              model.login != nil || model.listing || !model.busy.isEmpty || model.active != nil
                || model.switching != nil)
          Menu(t.menuRemoveSpare) {
            ForEach(model.accounts.filter { !$0.active }) { a in
              let label = privacy ? Mask.name(displayName(for: a)) : displayName(for: a)
              Button(name ? "#\(a.number) \(label)" : t.accountNumber(a.number)) {
                removing = a
                confirm = true
              }
            }
          }.disabled(
            model.login != nil || model.listing || !model.busy.isEmpty || model.switching != nil)
          Button(CLIInstaller.isInstalled ? t.menuCLIInstalled : t.menuInstallCLI) {
            switch CLIInstaller.install() {
            case .installed(let backup):
              showToast(t.cliInstalled(CLIInstaller.target.path, backup: backup, onPath: CLIInstaller.onPath()))
            case .alreadyInstalled:
              showToast(t.cliInstalled(CLIInstaller.target.path, backup: nil, onPath: CLIInstaller.onPath()))
            case .notBundled:
              showToast(t.cliNotBundled)
            case .failed(let msg):
              showToast(t.cliInstallFailed(msg))
            }
          }
          Divider()
          Toggle(t.menuPrivacyMask, isOn: $privacy)
          Toggle(t.menuRingMode, isOn: $rings)
          Toggle(t.menuShowName, isOn: $name)
          Toggle(t.menuShowEmail, isOn: $mail)
          Toggle(t.menuMembersOnly, isOn: $membersOnly)
          Menu(t.menuStatusBar) {
            Picker(t.menuStatusAggregate, selection: $model.statusAggregate) {
              ForEach(Model.StatusAggregate.allCases, id: \.self) { Text(t.statusAggregateName($0)).tag($0) }
            }.pickerStyle(.inline)
            Picker(t.menuStatusWindow, selection: $model.statusWindow) {
              ForEach(Model.StatusWindow.allCases, id: \.self) { Text(t.statusWindowName($0)).tag($0) }
            }.pickerStyle(.inline)
          }
          Divider()
          Toggle(t.menuLockActiveAccount, isOn: $model.lockActiveAccount)
          Toggle(t.menuAutoCheckUpdates, isOn: $updater.autoCheckUpdates)
          Button(t.menuCheckForUpdates(updater.currentVersion)) {
            Task { await updater.checkForUpdates(manual: true) }
          }.disabled(updater.phase.isBusy)
          Picker(t.menuAutoRefresh, selection: $model.minutes) {
            Text(t.menuManualOnly).tag(0)
            ForEach([5, 15, 30, 60], id: \.self) { n in
              Text(t.menuInterval(n)).tag(n)
            }
          }
          Picker(t.menuLanguage, selection: $language) {
            Text(t.langSystem).tag(AppLanguage.system.rawValue)
            Text("简体中文").tag(AppLanguage.zh.rawValue)
            Text("English").tag(AppLanguage.en.rawValue)
          }
          Divider()
          Button(t.menuQuit) { NSApp.terminate(nil) }.keyboardShortcut("q")
        } label: {
          Image(systemName: "ellipsis.circle")
        }.menuIndicator(.hidden).fixedSize()
      }.buttonStyle(.plain).font(.system(size: 15))
      if model.login != nil {
        HStack {
          Text(t.waitingLogin)
          Spacer()
          Button(t.cancel) { model.login?.cancel() }
        }
      }
      if let error = model.error { Text(t.errorText(error)).foregroundStyle(.orange) }
      if updater.phase != .idle {
        UpdateBanner(updater: updater, l10n: t)
      }
      if !model.cliWarningSessions.isEmpty {
        CLIWarningBanner(
          sessions: model.cliWarningSessions,
          terminatingPIDs: model.terminatingPIDs,
          privacy: privacy,
          locked: model.lockActiveAccount,
          l10n: t,
          expanded: $cliWarningExpanded,
          onCloseOne: { model.terminateCLISession($0) },
          onCloseConflicting: { model.terminateConflictingCLISessions() },
          onCloseAll: { model.terminateAllCLISessions() },
          onDismiss: {
            cliWarningExpanded = false
            model.dismissCLIWarning()
          }
        )
      }
      if model.accounts.isEmpty && model.error == nil {
        Text(model.listing ? t.loadingAccounts : t.emptyAccounts).padding()
      } else if !model.accounts.isEmpty && visibleAccounts.isEmpty && membersOnly {
        VStack(spacing: 8) {
          Text(t.emptyMembersOnly)
            .font(.subheadline)
            .foregroundStyle(.secondary)
          Button(t.showAllAccounts) {
            membersOnly = false
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
      } else if !visibleAccounts.isEmpty {
        // MenuBarExtra may initially propose only the header/footer height.
        // Give the scrolling fallback a real viewport and size the panel intrinsically.
        let limit = max(150, min(490, (NSScreen.main?.visibleFrame.height ?? 800) - 180))
        ViewThatFits(in: .vertical) {
          rows(for: visibleAccounts).fixedSize(horizontal: false, vertical: true)
          ScrollView { rows(for: visibleAccounts) }.frame(height: limit)
        }.frame(maxHeight: limit)
      }
      HStack(spacing: 8) {
        if let toastMessage {
          HStack(spacing: 4) {
            Image(systemName: "checkmark.circle.fill")
            Text(toastMessage)
              .lineLimit(1)
              .truncationMode(.tail)
          }
          .foregroundStyle(.blue)
          Spacer(minLength: 0)
        } else if let hoveredHint {
          Text(hoveredHint)
            .foregroundStyle(.primary)
            .lineLimit(1)
            .truncationMode(.tail)
          Spacer(minLength: 0)
        } else {
          if let progress = model.batchProgress {
            Text(t.refreshProgress(current: progress.current, total: progress.total))
              .foregroundStyle(.blue)
              .monospacedDigit()
              .lineLimit(1)
          } else {
            Text(t.footerSchedule(model.minutes)).lineLimit(1)
          }
          Spacer()
          if let restoredAt = model.lastPinRestoredAt {
            Text(t.footerAutoRestored(restoredAt))
              .foregroundStyle(.blue)
              .lineLimit(1)
          } else {
            Text(t.footerStatus(model.statusAggregate, model.statusWindow)).lineLimit(1)
          }
        }
      }.font(.caption).foregroundStyle(.secondary)
    }.padding(15).frame(width: StatusBarController.panelWidth)
      .fixedSize(horizontal: false, vertical: true)
      .focusEffectDisabled()
      .onChange(of: membersOnly, initial: true) { _, on in model.statusMembersOnly = on }
      .onChange(of: model.quotaLimitedImport) { _, email in
        guard let email else { return }
        showToast(l10n.importQuotaLimited(email), seconds: 10)
        model.quotaLimitedImport = nil
      }
      .onChange(of: model.cliWarningSessions.isEmpty) { _, isEmpty in
        if isEmpty { cliWarningExpanded = false }
      }
      .alert(t.removeConfirmTitle(removing?.number ?? 0), isPresented: $confirm) {
        Button(t.cancel, role: .cancel) {}
        Button(t.remove, role: .destructive) {
          if let a = removing { model.manage(["rm", a.email]) }
        }
      } message: {
        Text(t.removeConfirmMessage)
      }
      .alert(t.nicknameTitle, isPresented: $showingEditor) {
        TextField(t.nicknamePlaceholder, text: $nickname)
        Button(t.cancel, role: .cancel) {}
        Button(t.save) {
          if let a = editing {
            UserDefaults.standard.set(
              nickname.trimmingCharacters(in: .whitespacesAndNewlines), forKey: key(a))
          }
        }
      }
      .alert(
        model.pendingSwitch.map { pending in
          let raw = displayName(for: pending.account)
          let shown = privacy ? Mask.name(raw) : raw
          return t.switchConfirmTitle(
            number: pending.account.number,
            label: name ? shown : t.accountNumber(pending.account.number))
        } ?? "",
        isPresented: Binding(
          get: { model.pendingSwitch != nil },
          set: { if !$0 { model.cancelPendingSwitch() } }
        )
      ) {
        Button(t.cancel, role: .cancel) {
          model.cancelPendingSwitch()
        }
        Button(t.confirmSwitchAction, role: .destructive) {
          model.confirmPendingSwitch()
        }
      } message: {
        if let pending = model.pendingSwitch {
          Text(t.switchConfirmMessage(pending.impact, locked: model.lockActiveAccount))
        }
      }
  }
  func rows(for accounts: [Account]) -> some View {
    let t = l10n
    return VStack(spacing: 7) {
      ForEach(accounts) { a in
        Row(
          model: model, account: a, expanded: isExpanded(a), name: name, mail: mail,
          privacy: privacy, rings: rings, l10n: t, nicknameKey: key(a),
          onHoverHint: { hint in hoveredHint = hint },
          onCopyToast: { msg in showToast(msg) },
          toggleExpand: { toggleExpand(a) },
          onSwitch: { model.requestSelect(a) }
        ) { value in
          nickname = value
          editing = a
          showingEditor = true
        }
      }
    }
  }
}

struct Row: View {
  let model: Model
  let account: Account
  let expanded: Bool
  let name: Bool
  let mail: Bool
  let privacy: Bool
  let rings: Bool
  let l10n: L10n
  let nicknameKey: String
  let onHoverHint: (String?) -> Void
  let onCopyToast: (String) -> Void
  let toggleExpand: () -> Void
  let onSwitch: () -> Void
  let edit: (String) -> Void
  var localName: AppStorage<String> { AppStorage(wrappedValue: "", nicknameKey) }
  var body: some View {
    let a = account
    let q = model.quotas[a.id]
    let issue = model.issues[a.id]
    let failed = (model.schedule[a.id]?.failures ?? 0) > 0 || issue != nil
    let needsVerify = issue?.needsVerification == true
    let showVerifyPill = !expanded && q == nil && needsVerify
    let nickname = localName.wrappedValue
    let displayName = nickname.isEmpty ? model.defaultDisplayName(for: a) : nickname
    let shownName = privacy ? Mask.name(displayName) : displayName
    let shownEmail = privacy ? Mask.email(a.email) : a.email
    VStack(spacing: 9) {
      HStack(spacing: 7) {
        Button {
          edit(nickname)
        } label: {
          avatarBadge
        }.buttonStyle(.plain).help(l10n.tipEditNickname)
        HStack(spacing: 7) {
          if name || mail || q?.badge != nil {
            VStack(alignment: .leading, spacing: 2) {
              if name || q?.badge != nil {
                HStack(spacing: 6) {
                  if name {
                    Text(shownName)
                      .fontWeight(.semibold)
                      .lineLimit(1)
                      .truncationMode(.tail)
                  }
                  if let badge = q?.badge {
                    TierTag(badge: badge)
                      .help(q?.tier ?? badge.title)
                  }
                }
              }
              if mail {
                Text(verbatim: shownEmail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                  .truncationMode(.middle)
              }
            }
          }
          Spacer(minLength: 4)
          if !expanded && !showVerifyPill {
            HStack(spacing: 10) {
              if rings {
                ringSlot("7d", q?.week)
                ringSlot("5h", q?.hours)
              } else {
                barSlot("7d", q?.week)
                barSlot("5h", q?.hours)
              }
            }.fixedSize()
          }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: toggleExpand)
        if showVerifyPill, let issue {
          Menu {
            verifyMenuItems(for: issue, account: a)
          } label: {
            HStack(spacing: 4) {
              Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10))
              Text(l10n.verifyBadge)
                .font(.caption.weight(.semibold))
              Image(systemName: "chevron.down")
                .font(.system(size: 8.5, weight: .bold))
                .opacity(0.75)
            }
            .foregroundStyle(.orange)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.orange.opacity(0.14), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.orange.opacity(0.38), lineWidth: 0.75))
            .contentShape(Capsule())
          }
          .buttonStyle(.plain)
          .menuIndicator(.hidden)
          .fixedSize()
          .help(issue.message)
        } else if failed && !(expanded && needsVerify) {
          if let issue, issue.needsVerification {
            Menu {
              verifyMenuItems(for: issue, account: a)
            } label: {
              Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .frame(width: 20, height: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(issue.message)
          } else {
            Image(systemName: "exclamationmark.triangle.fill")
              .foregroundStyle(.orange)
              .help(issue?.message ?? l10n.tipRefreshFailed)
          }
        }
        Group {
          if model.busy.contains(a.id) {
            ProgressView().controlSize(.small)
          } else if model.queuedIDs.contains(a.id) {
            Image(systemName: "clock")
              .font(.system(size: 12))
              .foregroundStyle(.secondary)
              .frame(width: 22, height: 22)
              .help(l10n.tipRefreshQueued)
          } else {
            Button {
              model.refresh(a)
            } label: {
              Image(systemName: "arrow.clockwise").frame(width: 22, height: 22)
                .contentShape(Rectangle())
            }.buttonStyle(.plain).help(l10n.tipRefreshOne)
          }
        }.frame(width: 22, height: 22)
        Group {
          if a.active {
            let locked = model.isPinned(a)
            HStack(spacing: 3) {
              if locked {
                Image(systemName: "lock.fill")
                  .font(.system(size: 10, weight: .semibold))
              }
              Text(l10n.activeBadge).lineLimit(1)
            }
            .foregroundStyle(.blue)
            .fontWeight(.medium)
            .help(locked ? l10n.tipAccountLocked : "")
          } else {
            Button(model.switching == a.id ? l10n.switchingAction : l10n.switchAction) {
              onSwitch()
            }.controlSize(.small)
              .disabled(
                model.switching != nil || model.preparingSwitch || model.pendingSwitch != nil
                  || model.listing || model.busy.contains(a.id))
          }
        }.frame(width: 60, alignment: .center)
        Button(action: toggleExpand) {
          // 不用 rotationEffect + 隐式动画：面板高度变化时旋转中的图层会错位。
          // 换成两个固定符号，并切断从父视图继承的动画。
          Image(systemName: expanded ? "chevron.up" : "chevron.down")
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 18, height: 22)
            .contentShape(Rectangle())
            .transaction { $0.animation = nil }
        }.buttonStyle(.plain).help(expanded ? l10n.tipCollapseDetails : l10n.tipExpandDetails)
      }
      if expanded {
        Divider().opacity(0.45)
        if let issue, issue.needsVerification {
          verifyDetailCard(issue: issue, account: a)
        }
        if let q, !q.groups.isEmpty {
          VStack(alignment: .leading, spacing: 10) {
            ForEach(q.groups) { group in
              VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                  Circle()
                    .fill(group.isGemini ? Color.blue : Color.indigo)
                    .frame(width: 6, height: 6)
                  Text(group.name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                }
                let pairs = stride(from: 0, to: group.buckets.count, by: 2).map { i in
                  Array(group.buckets[i..<min(i + 2, group.buckets.count)])
                }
                VStack(spacing: 8) {
                  ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
                    HStack(alignment: .top, spacing: 16) {
                      gauge(pair[0], tint: group.isGemini ? Color.blue : Color.indigo)
                      if pair.count > 1 {
                        gauge(pair[1], tint: group.isGemini ? Color.blue : Color.indigo)
                      } else {
                        Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
                      }
                    }
                  }
                }
              }
            }
          }
        } else if issue?.needsVerification != true {
          HStack(spacing: 6) {
            if let issue {
              Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
              Text(issue.message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            } else {
              Text(model.busy.contains(a.id) ? l10n.loadingDetails : l10n.noDetailsYet)
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
          }
        }
        HStack {
          Text(failed ? l10n.refreshFailed : l10n.lastUpdated)
          if let q { Text(q.updated, style: .time) } else { Text("—") }
          Spacer()
          Button(l10n.editNickname) { edit(nickname) }.buttonStyle(.plain)
        }.font(.caption).foregroundStyle(.secondary)
      }
    }.monospacedDigit().padding(expanded ? 12 : 9)
      .background(
        a.active ? Color.blue.opacity(0.09) : Color.primary.opacity(0.045),
        in: RoundedRectangle(cornerRadius: 13))
  }

  /// 有头像（且未开隐私模式）显示头像，右下角带编号小角标；否则保持原来的数字圆圈。
  @ViewBuilder private var avatarBadge: some View {
    let a = account
    if !privacy, let img = model.avatars[a.id] {
      Image(nsImage: img)
        .resizable().scaledToFill()
        .frame(width: 30, height: 30)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(a.active ? Color.blue : Color.clear, lineWidth: 2))
        .overlay(alignment: .bottomTrailing) {
          Text(String(format: "%02d", a.number))
            .font(.system(size: 8, weight: .bold, design: .rounded))
            .padding(.horizontal, 3).padding(.vertical, 1)
            .background(a.active ? Color.blue : Color.black.opacity(0.7), in: Capsule())
            .foregroundStyle(.white)
            .offset(x: 4, y: 3)
        }
    } else {
      Text(String(format: "%02d", a.number)).font(
        .system(size: 12, weight: .semibold, design: .rounded)
      )
      .frame(width: 30, height: 30).background(
        a.active ? Color.blue : Color.secondary.opacity(0.14), in: Circle()
      )
      .foregroundStyle(a.active ? Color.white : Color.primary)
    }
  }

  private func copyToClipboard(_ text: String, toast: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    onCopyToast(toast)
  }

  @ViewBuilder
  private func verifyMenuItems(for issue: AccountIssue, account a: Account) -> some View {
    Text(issue.message)
    Divider()
    if let url = issue.verifyURL {
      Button(l10n.verifyOpenLink) {
        NSWorkspace.shared.open(url)
      }
      Button(l10n.verifyCopyLink) {
        copyToClipboard(url.absoluteString, toast: l10n.copiedVerifyLink)
      }
    } else {
      let cli = Backend.cliCommandName
      Button(l10n.verifyCopyCommand(a.number, cli: cli)) {
        let cmd = "\(cli) \(a.number)"
        copyToClipboard(cmd, toast: l10n.copiedCommand(cmd))
      }
      Button(l10n.verifyOpenGoogleSecurity) {
        if let url = URL(string: "https://myaccount.google.com/security") {
          NSWorkspace.shared.open(url)
        }
      }
    }
    Divider()
    Button(l10n.verifyCopyError) {
      copyToClipboard(issue.message, toast: l10n.copiedErrorDetails)
    }
    Button(l10n.verifyRetryRefresh) {
      model.refresh(a)
    }
  }

  private func verifyDetailCard(issue: AccountIssue, account a: Account) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(alignment: .top, spacing: 6) {
        Image(systemName: "exclamationmark.triangle.fill")
          .font(.caption)
          .foregroundStyle(.orange)
          .padding(.top, 2)
        VStack(alignment: .leading, spacing: 2) {
          Text(l10n.verifyRequiredTitle)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.primary)
          Text(issue.message)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
          if issue.verifyURL == nil {
            Text(l10n.verifyNoURLHint(a.number, cli: Backend.cliCommandName))
              .font(.caption2)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        Spacer(minLength: 0)
      }
      HStack(spacing: 8) {
        if let url = issue.verifyURL {
          Button(l10n.verifyOpenLink) {
            NSWorkspace.shared.open(url)
          }
          .buttonStyle(.bordered)
          .tint(.orange)
          .controlSize(.small)
          Button(l10n.verifyCopyLink) {
            copyToClipboard(url.absoluteString, toast: l10n.copiedVerifyLink)
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
        } else {
          let cli = Backend.cliCommandName
          Button(l10n.verifyCopyCommand(a.number, cli: cli)) {
            let cmd = "\(cli) \(a.number)"
            copyToClipboard(cmd, toast: l10n.copiedCommand(cmd))
          }
          .buttonStyle(.bordered)
          .tint(.orange)
          .controlSize(.small)
          Button(l10n.verifyOpenGoogleSecurity) {
            if let url = URL(string: "https://myaccount.google.com/security") {
              NSWorkspace.shared.open(url)
            }
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
        }
        Spacer(minLength: 0)
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
    .overlay(
      RoundedRectangle(cornerRadius: 9)
        .strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.75)
    )
  }
  func barSlot(_ label: String, _ b: Bucket?) -> some View {
    let tip = l10n.bucketTooltip(label, b)
    let pct = b?.percent
    let frac = pct.map { max(0, min(1, CGFloat($0) / 100)) } ?? 0
    let fillColor = QuotaTone.color(pct)
    return VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 2) {
        Text(label)
          .font(.system(size: 10.5))
          .foregroundStyle(.secondary)
          .lineLimit(1)
        Spacer(minLength: 2)
        Text(pct.map { "\($0)%" } ?? "—")
          .font(.system(size: 11.5, weight: .semibold))
          .monospacedDigit()
          .lineLimit(1)
          .foregroundStyle(pct == nil ? Color.secondary : (fillColor == .blue ? Color.primary : fillColor))
      }
      ZStack(alignment: .leading) {
        if b == nil {
          Capsule()
            .strokeBorder(
              Color.secondary.opacity(0.28),
              style: StrokeStyle(lineWidth: 1, dash: [2.5, 2.5])
            )
        } else {
          Capsule()
            .fill(Color.secondary.opacity(0.20))
          if frac > 0 {
            Capsule()
              .fill(fillColor)
              .frame(width: max(4, 58 * frac))
          }
        }
      }
      .frame(width: 58, height: 4.5)
    }
    .frame(width: 58)
    .fixedSize()
    .contentShape(Rectangle())
    .onHover { hovering in onHoverHint(hovering ? tip : nil) }
    .help(tip)
  }
  func ringSlot(_ label: String, _ b: Bucket?) -> some View {
    let tip = l10n.bucketTooltip(label, b)
    return HStack(spacing: 5) {
      Text(label)
        .font(.system(size: 10.5))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .frame(width: 16, alignment: .trailing)
      QuotaRing(bucket: b, size: 32, lineWidth: 2.6)
    }
    .frame(width: 53, alignment: .trailing)
    .fixedSize()
    .contentShape(Rectangle())
    .onHover { hovering in onHoverHint(hovering ? tip : nil) }
    .help(tip)
  }
  func gauge(_ b: Bucket, tint: Color = .blue) -> some View {
    let tip = l10n.bucketTooltip(b.title, b)
    let meta = l10n.resetBadge(b)
    return Group {
      if rings {
        HStack(spacing: 10) {
          QuotaRing(bucket: b, size: 36, lineWidth: 3.0, tint: tint)
          VStack(alignment: .leading, spacing: 2) {
            Text(b.title).font(.caption.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
            Text(meta).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
          }
          Spacer(minLength: 0)
        }
      } else {
        VStack(alignment: .leading, spacing: 5) {
          HStack(spacing: 4) {
            Text(b.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Text("\(b.percent)%").font(.caption.weight(.semibold)).foregroundStyle(
              QuotaTone.color(b.percent, normal: .primary))
            Spacer(minLength: 4)
            Text(meta).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
          }
          GeometryReader { proxy in
            Capsule().fill(Color.secondary.opacity(0.18)).overlay(alignment: .leading) {
              Capsule().fill(QuotaTone.color(b.percent, normal: tint))
                .frame(width: proxy.size.width * CGFloat(b.percent) / 100)
            }
          }.frame(height: 5)
        }
      }
    }
    .contentShape(Rectangle())
    .onHover { hovering in onHoverHint(hovering ? tip : nil) }
    .help(tip)
  }
}

/// 剩余额度着色：≤10% 红，≤30% 橙，其余用传入的常态色（默认蓝）。阈值固定，不提供配置。
enum QuotaTone {
  static func color(_ percent: Int?, normal: Color = .blue) -> Color {
    guard let percent else { return .secondary }
    if percent <= 10 { return .red }
    if percent <= 30 { return .orange }
    return normal
  }
}

struct QuotaRing: View {
  let bucket: Bucket?
  let size: CGFloat
  let lineWidth: CGFloat
  var tint: Color = .blue

  var body: some View {
    let pct = bucket?.percent
    let frac = pct.map { max(0, min(1, CGFloat($0) / 100)) } ?? 0
    let color = QuotaTone.color(pct, normal: tint)
    let valueText = pct.map { "\($0)" } ?? "—"
    let fontSize = (pct ?? 0) >= 100 ? size * 0.28 : size * 0.33
    ZStack {
      if bucket == nil {
        Circle()
          .stroke(
            Color.secondary.opacity(0.28),
            style: StrokeStyle(lineWidth: lineWidth, dash: [2.2, 2.2])
          )
      } else {
        Circle()
          .stroke(Color.secondary.opacity(0.18), lineWidth: lineWidth)
        if frac > 0 {
          Circle()
            .trim(from: 0, to: frac)
            .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            .rotationEffect(.degrees(-90))
        }
      }
      Text(valueText)
        .font(.system(size: fontSize, weight: .bold, design: .rounded))
        .foregroundStyle(bucket == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(color == tint ? Color.primary : color))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
    .frame(width: size, height: size)
  }
}

struct TierTag: View {
  let badge: TierBadge
  var body: some View {
    Group {
      switch badge {
      case .ultra:
        HStack(spacing: 3) {
          Image(systemName: "sparkles").font(.system(size: 8.5, weight: .bold))
          Text(badge.title)
        }
        .font(.system(size: 10.5, weight: .bold, design: .rounded))
        .tracking(0.2)
        .foregroundStyle(.white)
        .padding(.horizontal, 6.5)
        .padding(.vertical, 2)
        .background(
          LinearGradient(
            colors: [
              Color(red: 0.47, green: 0.24, blue: 0.96),
              Color(red: 0.78, green: 0.20, blue: 0.76),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing),
          in: Capsule()
        )
        .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.5))
      case .pro:
        Text(badge.title)
          .font(.system(size: 10.5, weight: .bold, design: .rounded))
          .tracking(0.2)
          .foregroundStyle(.white)
          .padding(.horizontal, 6.5)
          .padding(.vertical, 2)
          .background(
            LinearGradient(
              colors: [
                Color(red: 0.08, green: 0.46, blue: 0.95),
                Color(red: 0.05, green: 0.62, blue: 0.88),
              ],
              startPoint: .topLeading,
              endPoint: .bottomTrailing),
            in: Capsule()
          )
          .overlay(Capsule().strokeBorder(.white.opacity(0.2), lineWidth: 0.5))
      case .starter, .free, .other:
        Text(badge.title)
          .font(.system(size: 10, weight: .semibold, design: .rounded))
          .foregroundStyle(.secondary)
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .background(Color.secondary.opacity(0.14), in: Capsule())
          .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.22), lineWidth: 0.5))
      }
    }
    .fixedSize()
    .layoutPriority(1)
  }
}

struct CLIWarningBanner: View {
  let sessions: [RunningCLISession]
  let terminatingPIDs: Set<Int32>
  let privacy: Bool
  let locked: Bool
  let l10n: L10n
  @Binding var expanded: Bool
  let onCloseOne: (RunningCLISession) -> Void
  let onCloseConflicting: () -> Void
  let onCloseAll: () -> Void
  let onDismiss: () -> Void

  private var confirmedSessions: [RunningCLISession] {
    sessions.filter(\.isConfirmedConflict)
  }

  private var unknownCount: Int {
    sessions.count - confirmedSessions.count
  }

  private var hasMixedSessions: Bool {
    !confirmedSessions.isEmpty && unknownCount > 0
  }

  private var orderedSessions: [RunningCLISession] {
    confirmedSessions + sessions.filter { !$0.isConfirmedConflict }
  }

  private var isClosingBatch: Bool {
    let targets = hasMixedSessions ? confirmedSessions : sessions
    return !targets.isEmpty && targets.allSatisfy { terminatingPIDs.contains($0.pid) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top, spacing: 8) {
        Image(systemName: "exclamationmark.triangle.fill")
          .font(.system(size: 13))
          .foregroundStyle(.orange)
          .padding(.top, 2)
        VStack(alignment: .leading, spacing: 2) {
          Text(l10n.cliWarningTitle(confirmed: confirmedSessions.count, unknown: unknownCount))
            .font(.callout.weight(.medium))
            .lineLimit(1)
            .truncationMode(.tail)
          Text(locked ? l10n.cliWarningSubtitleLocked : l10n.cliWarningSubtitle)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 4)
        HStack(spacing: 6) {
          Button {
            expanded.toggle()
          } label: {
            HStack(spacing: 2) {
              Text(expanded ? l10n.cliWarningHide : l10n.cliWarningDetails)
              Image(systemName: expanded ? "chevron.up" : "chevron.down")
                .font(.system(size: 9, weight: .semibold))
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)

          Button(
            isClosingBatch
              ? l10n.cliWarningClosing
              : (hasMixedSessions ? l10n.cliWarningCloseConflicting : l10n.cliWarningCloseAll)
          ) {
            if hasMixedSessions {
              onCloseConflicting()
            } else {
              onCloseAll()
            }
          }
          .buttonStyle(.bordered)
          .tint(.orange)
          .controlSize(.small)
          .disabled(isClosingBatch)

          Button {
            onDismiss()
          } label: {
            Image(systemName: "xmark")
              .font(.system(size: 10, weight: .semibold))
              .foregroundStyle(.secondary)
              .frame(width: 18, height: 18)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .help(l10n.tipDismissWarning)
        }
      }

      if expanded {
        Divider().overlay(Color.orange.opacity(0.22))
        let list = VStack(alignment: .leading, spacing: 5) {
          ForEach(orderedSessions) { session in
            let closing = terminatingPIDs.contains(session.pid)
            let started = session.startedText()
            HStack(spacing: 6) {
              Image(systemName: "terminal")
                .font(.caption2)
                .foregroundStyle(.secondary)
              Text(verbatim: "PID \(session.pid)")
                .font(.caption.monospacedDigit().weight(.medium))
              if !session.tty.isEmpty {
                Text(session.tty)
                  .font(.caption2.monospaced())
                  .foregroundStyle(.secondary)
              }
              if let email = session.email, !email.isEmpty {
                Text(privacy ? Mask.email(email) : email)
                  .font(.caption2)
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
                  .truncationMode(.middle)
              } else {
                Text(l10n.cliUnknownAccount)
                  .font(.caption2)
                  .foregroundStyle(.tertiary)
                  .lineLimit(1)
              }
              Spacer(minLength: 4)
              if !started.isEmpty {
                Text(l10n.cliStarted(started))
                  .font(.caption2.monospacedDigit())
                  .foregroundStyle(.secondary)
              }
              if closing {
                ProgressView().controlSize(.mini).frame(width: 18, height: 18)
              } else {
                Button {
                  onCloseOne(session)
                } label: {
                  Image(systemName: "xmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(l10n.tipCloseProcess)
              }
            }
          }
        }
        if sessions.count > 4 {
          ScrollView { list }.frame(height: 108)
        } else {
          list
        }
      }
    }
    .padding(.horizontal, 11)
    .padding(.vertical, 9)
    .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
    .overlay(
      RoundedRectangle(cornerRadius: 10)
        .strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.75)
    )
  }
}

struct UpdateBanner: View {
  let updater: Updater
  let l10n: L10n

  var body: some View {
    switch updater.phase {
    case .idle:
      EmptyView()
    case .checking:
      HStack(spacing: 8) {
        ProgressView().controlSize(.small)
        Text(l10n.updateChecking).font(.callout)
        Spacer()
      }
      .padding(.horizontal, 11)
      .padding(.vertical, 8)
      .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
      .overlay(
        RoundedRectangle(cornerRadius: 10)
          .strokeBorder(Color.blue.opacity(0.22), lineWidth: 0.75)
      )
    case .upToDate(let version):
      HStack(spacing: 8) {
        Image(systemName: "checkmark.circle.fill")
          .font(.system(size: 13))
          .foregroundStyle(.green)
        Text(l10n.updateUpToDate(version)).font(.callout)
        Spacer()
        Button {
          updater.dismissUpdate()
        } label: {
          Image(systemName: "xmark")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 18, height: 18)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
      }
      .padding(.horizontal, 11)
      .padding(.vertical, 8)
      .background(Color.green.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
      .overlay(
        RoundedRectangle(cornerRadius: 10)
          .strokeBorder(Color.green.opacity(0.24), lineWidth: 0.75)
      )
    case .available(let release):
      HStack(alignment: .center, spacing: 8) {
        Image(systemName: "arrow.down.circle.fill")
          .font(.system(size: 14))
          .foregroundStyle(.blue)
        VStack(alignment: .leading, spacing: 2) {
          Text(l10n.updateAvailableTitle(release.version.description))
            .font(.callout.weight(.medium))
            .lineLimit(1)
          Text(l10n.updateAvailableSubtitle(updater.currentVersion))
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 4)
        HStack(spacing: 6) {
          Button {
            updater.openReleasePage(release)
          } label: {
            Image(systemName: "arrow.up.right.square")
              .font(.system(size: 12))
              .foregroundStyle(.secondary)
              .frame(width: 20, height: 20)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .help(l10n.tipViewReleaseNotes)

          Button(l10n.updateNowAction) {
            Task { await updater.installUpdate(release) }
          }
          .buttonStyle(.borderedProminent)
          .controlSize(.small)

          Button {
            updater.dismissUpdate()
          } label: {
            Image(systemName: "xmark")
              .font(.system(size: 10, weight: .semibold))
              .foregroundStyle(.secondary)
              .frame(width: 18, height: 18)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .help(l10n.tipDismissUpdate)
        }
      }
      .padding(.horizontal, 11)
      .padding(.vertical, 9)
      .background(Color.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
      .overlay(
        RoundedRectangle(cornerRadius: 10)
          .strokeBorder(Color.blue.opacity(0.28), lineWidth: 0.75)
      )
    case .downloading(let release, let progress):
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text(l10n.updateDownloading(release.version.description, progress: progress))
            .font(.callout.weight(.medium))
            .monospacedDigit()
          Spacer()
        }
        if let progress {
          ProgressView(value: progress)
            .progressViewStyle(.linear)
            .tint(.blue)
        } else {
          ProgressView()
            .progressViewStyle(.linear)
            .tint(.blue)
        }
      }
      .padding(.horizontal, 11)
      .padding(.vertical, 9)
      .background(Color.blue.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
      .overlay(
        RoundedRectangle(cornerRadius: 10)
          .strokeBorder(Color.blue.opacity(0.25), lineWidth: 0.75)
      )
    case .verifying(let release):
      HStack(spacing: 8) {
        ProgressView().controlSize(.small)
        Text(l10n.updateVerifying(release.version.description))
          .font(.callout.weight(.medium))
        Spacer()
      }
      .padding(.horizontal, 11)
      .padding(.vertical, 9)
      .background(Color.blue.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
      .overlay(
        RoundedRectangle(cornerRadius: 10)
          .strokeBorder(Color.blue.opacity(0.25), lineWidth: 0.75)
      )
    case .installing(let release):
      HStack(spacing: 8) {
        ProgressView().controlSize(.small)
        Text(l10n.updateInstalling(release.version.description))
          .font(.callout.weight(.medium))
        Spacer()
      }
      .padding(.horizontal, 11)
      .padding(.vertical, 9)
      .background(Color.blue.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
      .overlay(
        RoundedRectangle(cornerRadius: 10)
          .strokeBorder(Color.blue.opacity(0.25), lineWidth: 0.75)
      )
    case .failed(let reason, let release):
      HStack(alignment: .center, spacing: 8) {
        Image(systemName: "exclamationmark.triangle.fill")
          .font(.system(size: 13))
          .foregroundStyle(.orange)
        Text(l10n.updateErrorText(reason))
          .font(.caption)
          .foregroundStyle(.primary)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 4)
        HStack(spacing: 6) {
          if reason == .checkFailed {
            Button(l10n.updateRetryAction) {
              Task { await updater.checkForUpdates(manual: true) }
            }
            .buttonStyle(.bordered)
            .tint(.orange)
            .controlSize(.small)
          } else if let release, reason == .installFailed || reason == .checksumMismatch {
            Button(l10n.updateRetryAction) {
              Task { await updater.installUpdate(release) }
            }
            .buttonStyle(.bordered)
            .tint(.orange)
            .controlSize(.small)
          }
          if reason != .checkFailed {
            Button(l10n.updateOpenReleaseAction) {
              updater.openReleasePage(release)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
          }
          Button {
            updater.dismissUpdate()
          } label: {
            Image(systemName: "xmark")
              .font(.system(size: 10, weight: .semibold))
              .foregroundStyle(.secondary)
              .frame(width: 18, height: 18)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
      }
      .padding(.horizontal, 11)
      .padding(.vertical, 9)
      .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
      .overlay(
        RoundedRectangle(cornerRadius: 10)
          .strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.75)
      )
    }
  }
}

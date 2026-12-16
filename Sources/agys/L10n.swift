import Foundation

enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
  case system
  case zh
  case en

  var id: String { rawValue }

  var isEnglish: Bool {
    switch self {
    case .en: return true
    case .zh: return false
    case .system:
      let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
      return !preferred.hasPrefix("zh")
    }
  }
}

enum ModelError: Equatable, Sendable {
  case cliNotFound
  case listFailed
  case loginIncomplete
  case actionFailed
  case switchUnconfirmed
  case switchFailed
}

struct L10n: Sendable {
  let en: Bool

  init(language: String) {
    let parsed = AppLanguage(rawValue: language) ?? .system
    self.en = parsed.isEnglish
  }

  init(en: Bool) { self.en = en }

  func subtitle(count: Int, visible: Int? = nil, membersOnly: Bool = false) -> String {
    if membersOnly, let visible, visible < count {
      return en
        ? "Gemini Quota · \(visible)/\(count) paid accounts"
        : "Gemini 剩余额度 · \(visible)/\(count) 个会员账号"
    }
    if membersOnly {
      return en
        ? "Gemini Quota · \(count) paid \(count == 1 ? "account" : "accounts")"
        : "Gemini 剩余额度 · \(count) 个会员账号"
    }
    return en
      ? "Gemini Quota · \(count) \(count == 1 ? "account" : "accounts")"
      : "Gemini 剩余额度 · \(count) 个账号"
  }

  var tipShowPlain: String { en ? "Show names & emails" : "显示账号和名字" }
  var tipMaskPrivacy: String { en ? "Mask names & emails" : "打码账号和名字" }
  var tipSwitchToBars: String { en ? "Switch to progress bar view" : "切换为进度条展示" }
  var tipSwitchToRings: String { en ? "Switch to ring view" : "切换为圆环展示" }
  var tipExpandAll: String { en ? "Expand all accounts" : "全部展开" }
  var tipCompactList: String { en ? "Switch to compact list" : "切换为简洁列表" }
  var tipRefreshAll: String { en ? "Refresh all accounts" : "刷新全部" }
  var tipEditNickname: String { en ? "Edit local nickname" : "设置本地昵称" }
  var tipRefreshOne: String { en ? "Refresh this account" : "仅刷新此账号" }
  var tipRefreshQueued: String {
    en ? "Queued for staggered refresh…" : "排队等待错峰刷新…"
  }
  func refreshProgress(current: Int, total: Int) -> String {
    en ? "Refreshing \(current)/\(total)…" : "正在错峰刷新 \(current)/\(total)…"
  }
  var tipRefreshFailed: String {
    en ? "Refresh failed; showing cached data" : "刷新失败，保留上次结果"
  }
  var tipCollapseDetails: String { en ? "Collapse details" : "收起详细额度" }
  var tipExpandDetails: String { en ? "Expand quota details" : "展开查看各项额度" }

  var menuAddAccount: String { en ? "Add Google Account…" : "添加 Google 账号…" }
  var menuImportCurrent: String { en ? "Import Current agy Account" : "导入 agy 当前登录账号" }
  var menuRemoveSpare: String { en ? "Remove Spare Account" : "移除备用账号" }
  var menuPrivacyMask: String { en ? "Mask Names & Emails" : "打码账号和名字" }
  var menuRingMode: String { en ? "Ring Quota Style" : "圆环展示额度" }
  var menuShowName: String { en ? "Show Account Name" : "显示账号名" }
  var menuShowEmail: String { en ? "Show Full Email" : "显示邮箱（完整）" }
  func importQuotaLimited(_ email: String) -> String {
    en
      ? "\(email) came from agy's new sign-in, which can't show quota. Use Add Account and sign in with this account."
      : "\(email) 是在新版 agy 里登录的，查不到额度。请点「添加账号」，用这个账号重新登录一次。"
  }
  var menuInstallCLI: String { en ? "Install Command Line Tool (agys)" : "安装命令行工具 agys" }
  var menuCLIInstalled: String { en ? "Command Line Tool Installed ✓" : "命令行工具 agys 已安装 ✓" }
  func cliInstalled(_ path: String, backup: String?, onPath: Bool) -> String {
    var s = en ? "agys installed at \(path)" : "已安装 agys 到 \(path)"
    if let backup { s += en ? " (old one saved as \((backup as NSString).lastPathComponent))" : "（旧的已备份为 \((backup as NSString).lastPathComponent)）" }
    if !onPath { s += en ? ". Add ~/.local/bin to your PATH." : "。请把 ~/.local/bin 加入 PATH。" }
    return s
  }
  var cliNotBundled: String {
    en ? "This build has no bundled command line tool." : "当前构建未包含命令行工具。"
  }
  func cliInstallFailed(_ msg: String) -> String { en ? "Install failed: \(msg)" : "安装失败：\(msg)" }
  var menuMembersOnly: String { en ? "Paid Accounts Only" : "只展示会员账号" }
  var emptyMembersOnly: String {
    en ? "No paid accounts found" : "暂无会员账号"
  }
  var showAllAccounts: String { en ? "Show All Accounts" : "显示全部账号" }
  var menuLockActiveAccount: String {
    en ? "Lock Active Account (Anti-Overwrite)" : "锁定当前账号（防旧终端覆写）"
  }
  var menuAutoRefresh: String { en ? "Auto Refresh" : "自动刷新" }
  var menuManualOnly: String { en ? "Manual Only" : "仅手动" }
  var menuLanguage: String { en ? "Language" : "语言 / Language" }
  var langSystem: String { en ? "Follow System" : "跟随系统" }
  var menuQuit: String { en ? "Quit agys" : "退出 agys" }

  func menuInterval(_ n: Int) -> String {
    let other = max(60, n * 4)
    return en ? "Active \(n)m · Others \(other)m" : "当前 \(n) 分钟 · 其他 \(other) 分钟"
  }

  func footerSchedule(_ minutes: Int) -> String {
    if minutes == 0 { return en ? "Manual refresh only" : "仅手动刷新" }
    return menuInterval(minutes)
  }

  var footerHint: String { en ? "Menu bar shows lowest Gemini" : "菜单栏显示 Gemini 最低值" }
  var menuStatusBar: String { en ? "Menu Bar Shows" : "菜单栏显示" }
  var menuStatusWindow: String { en ? "Limit" : "额度窗口" }
  var menuStatusAggregate: String { en ? "Accounts" : "账号" }
  func statusWindowName(_ w: Model.StatusWindow) -> String {
    switch w {
    case .both: return en ? "Both 7d and 5h" : "7d 和 5h 都显示"
    case .weekly: return en ? "7d (weekly)" : "7d 周限"
    case .fiveHour: return en ? "5h" : "5h 限制"
    }
  }
  func statusAggregateName(_ a: Model.StatusAggregate) -> String {
    switch a {
    case .current: return en ? "Current account" : "当前账号"
    case .average: return en ? "Average" : "平均"
    case .lowest: return en ? "Lowest" : "最低"
    case .highest: return en ? "Highest" : "最高"
    }
  }
  func footerStatus(_ a: Model.StatusAggregate, _ w: Model.StatusWindow) -> String {
    let win: String
    switch w {
    case .both: win = "7d·5h"
    case .weekly: win = "7d"
    case .fiveHour: win = "5h"
    }
    return en
      ? "Menu bar: \(statusAggregateName(a).lowercased()), Gemini \(win)"
      : "菜单栏：\(statusAggregateName(a)) · Gemini \(win)"
  }
  var waitingLogin: String { en ? "Waiting for browser sign-in…" : "等待浏览器登录…" }
  var cancel: String { en ? "Cancel" : "取消" }
  var remove: String { en ? "Remove" : "移除" }
  var save: String { en ? "Save" : "保存" }
  var loadingAccounts: String { en ? "Loading accounts…" : "正在读取账号…" }
  var emptyAccounts: String {
    en ? "Add a Google account from the menu" : "请从右上角菜单添加 Google 账号"
  }
  var activeBadge: String { en ? "Active" : "当前" }
  var switchAction: String { en ? "Switch" : "切换" }
  var switchingAction: String { en ? "…" : "切换中" }
  var loadingDetails: String { en ? "Loading quota details…" : "正在读取详细额度…" }
  var noDetailsYet: String {
    en ? "No quota details yet. Click refresh." : "暂无详细额度，点击刷新获取"
  }
  var refreshFailed: String { en ? "Refresh failed" : "刷新失败" }
  var verifyBadge: String { en ? "Verify" : "需验证" }
  var verifyRequiredTitle: String {
    en ? "Account verification required" : "该账号需要完成身份验证"
  }
  var verifyOpenLink: String { en ? "Open Verify Link" : "打开验证链接" }
  var verifyCopyLink: String { en ? "Copy Verify Link" : "复制验证链接" }
  func verifyCopyCommand(_ number: Int, cli: String = "agys") -> String {
    en ? "Copy Command (\(cli) \(number))" : "复制获取链接命令 (\(cli) \(number))"
  }
  var verifyOpenGoogleSecurity: String {
    en ? "Open Google Account Security" : "打开 Google 账号安全页"
  }
  var verifyCopyError: String { en ? "Copy Error Details" : "复制报错详情" }
  var verifyRetryRefresh: String { en ? "Retry Refresh" : "重新刷新额度" }
  func verifyNoURLHint(_ number: Int, cli: String = "agys") -> String {
    en
      ? "\(cli) CLI did not expose a direct verify URL. Run \(cli) \(number) in terminal to trigger and print the official verification link."
      : "当前 \(cli) CLI 未返回具体验证链接，可在终端运行 \(cli) \(number) 触发并获取官方验证地址。"
  }
  var copiedVerifyLink: String { en ? "Copied verify link" : "已复制验证链接" }
  func copiedCommand(_ cmd: String) -> String {
    en ? "Copied: \(cmd)" : "已复制命令：\(cmd)"
  }
  var copiedErrorDetails: String { en ? "Copied error details" : "已复制报错详情" }
  var lastUpdated: String { en ? "Updated" : "上次更新" }
  var editNickname: String { en ? "Nickname" : "编辑昵称" }
  var nicknameTitle: String { en ? "Local Nickname" : "本地昵称" }
  var nicknamePlaceholder: String { en ? "Leave empty for default" : "留空恢复默认" }
  func accountNumber(_ n: Int) -> String { en ? "Account #\(n)" : "账号 #\(n)" }
  func removeConfirmTitle(_ n: Int) -> String { en ? "Remove Account #\(n)?" : "移除账号 #\(n)？" }
  var removeConfirmMessage: String {
    en
      ? "Removes only the local login entry; your Google account is unaffected."
      : "仅移除本地登录记录，不会注销 Google 账号。"
  }

  func switchConfirmTitle(number: Int, label: String) -> String {
    en ? "Switch to #\(number) (\(label))?" : "切换到 #\(number)（\(label)）？"
  }
  var confirmSwitchAction: String { en ? "Switch Account" : "确认切换" }
  func switchConfirmMessage(_ impact: SwitchPreflight, locked: Bool) -> String {
    var parts: [String] = []
    if impact.antigravityRunning {
      parts.append(
        en
          ? "Antigravity desktop is running: switching accounts will reload auth and cancel all active sessions and background tasks."
          : "检测到 Antigravity 桌面端正在运行：切号后会自动重载登录态，并中断当前所有执行中的会话与后台任务。"
      )
    }
    let confirmedCount = impact.runningCLISessions.filter(\.isConfirmedConflict).count
    let unknownCount = impact.runningCLISessions.count - confirmedCount
    if confirmedCount > 0 {
      if en {
        let noun = confirmedCount == 1 ? "session" : "sessions"
        let extra = unknownCount > 0 ? " (plus \(unknownCount) unknown)" : ""
        parts.append(
          locked
            ? "Also detected \(confirmedCount) other-account agy CLI \(noun)\(extra) (account lock is on; you can still close idle sessions after switching)."
            : "Also detected \(confirmedCount) other-account agy CLI \(noun)\(extra), which may overwrite Keychain when auto-refreshing tokens (~55m)."
        )
      } else {
        let extra = unknownCount > 0 ? "（另有 \(unknownCount) 个未知）" : ""
        parts.append(
          locked
            ? "同时检测到 \(confirmedCount) 个旧账号 agy 终端会话\(extra)（已开启账号锁定，切号后也可按需关闭闲置会话）。"
            : "同时检测到 \(confirmedCount) 个旧账号 agy 终端会话\(extra)，约 55 分钟后自动刷新 token 时可能覆写当前账号。"
        )
      }
    } else if unknownCount > 0 {
      if en {
        let noun = unknownCount == 1 ? "session" : "sessions"
        parts.append(
          locked
            ? "Also detected \(unknownCount) running agy CLI \(noun) (account lock is on; you can still close idle sessions after switching)."
            : "Also detected \(unknownCount) running agy CLI \(noun), which may overwrite Keychain when auto-refreshing tokens (~55m)."
        )
      } else {
        parts.append(
          locked
            ? "同时检测到 \(unknownCount) 个运行中的 agy 终端会话（已开启账号锁定，切号后也可按需关闭闲置会话）。"
            : "同时检测到 \(unknownCount) 个运行中的 agy 终端会话，约 55 分钟后自动刷新 token 时可能覆写当前账号。"
        )
      }
    }
    if parts.isEmpty {
      return en
        ? "Switch the local active account now? Click Cancel to keep the current account."
        : "将立即切换本地全局登录账号。如不确认请点「取消」，保持当前账号不变。"
    }
    return parts.joined(separator: "\n\n")
  }

  func cliWarningTitle(_ count: Int) -> String {
    en
      ? "\(count) running agy CLI \(count == 1 ? "session" : "sessions") detected"
      : "检测到 \(count) 个运行中的 agy 终端会话"
  }
  func cliWarningTitle(confirmed: Int, unknown: Int) -> String {
    if confirmed > 0 && unknown > 0 {
      return en
        ? "\(confirmed) other-account agy \(confirmed == 1 ? "session" : "sessions") (+\(unknown) unknown)"
        : "检测到 \(confirmed) 个旧账号 agy 会话（另有 \(unknown) 个未知）"
    }
    if confirmed > 0 {
      return en
        ? "\(confirmed) other-account agy \(confirmed == 1 ? "session" : "sessions") detected"
        : "检测到 \(confirmed) 个旧账号 agy 会话"
    }
    return cliWarningTitle(unknown)
  }
  var cliWarningSubtitle: String {
    en
      ? "May overwrite the active account when auto-refreshing tokens (~55m)"
      : "约 55 分钟后自动刷新 token 时可能覆写当前账号"
  }
  var cliWarningSubtitleLocked: String {
    en
      ? "Account lock is on (auto-restores if overwritten); close idle sessions if unneeded"
      : "已开启账号锁定（被覆写将自动恢复），也可按需关闭闲置会话"
  }
  var tipAccountLocked: String {
    en
      ? "Active account is locked; auto-restores if an older agy CLI overwrites Keychain"
      : "已锁定当前账号，若被旧 agy 进程刷新覆写将自动恢复"
  }
  func footerAutoRestored(_ date: Date) -> String {
    let time = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    return en ? "Auto-restored at \(time)" : "已于 \(time) 自动防覆写恢复"
  }
  var cliWarningDetails: String { en ? "Details" : "详情" }
  var cliWarningHide: String { en ? "Hide" : "收起" }
  var cliWarningCloseAll: String { en ? "Close All" : "全部关闭" }
  var cliWarningCloseConflicting: String { en ? "Close Old" : "关闭旧账号" }
  var cliWarningClosing: String { en ? "Closing…" : "关闭中…" }
  var cliUnknownAccount: String { en ? "Unknown" : "未知账号" }
  var tipCloseProcess: String { en ? "Close this agy process" : "关闭此 agy 进程" }
  var tipDismissWarning: String { en ? "Dismiss warning" : "忽略提醒" }
  func cliStarted(_ text: String) -> String { en ? "Started \(text)" : "启动于 \(text)" }

  var menuAutoCheckUpdates: String {
    en ? "Automatically Check for Updates" : "自动检查更新"
  }
  func menuCheckForUpdates(_ version: String) -> String {
    en ? "Check for Updates… (v\(version))" : "检查更新… (v\(version))"
  }
  var updateChecking: String { en ? "Checking for updates…" : "正在检查更新…" }
  func updateUpToDate(_ version: String) -> String {
    en ? "You're up to date (v\(version))" : "当前已是最新版本 (v\(version))"
  }
  func updateAvailableTitle(_ version: String) -> String {
    en ? "Update available: v\(version)" : "发现新版本 v\(version)"
  }
  func updateAvailableSubtitle(_ current: String) -> String {
    en
      ? "Current v\(current) · Downloads, verifies SHA-256, and relaunches"
      : "当前 v\(current) · 下载并校验 SHA-256 后自动替换重启"
  }
  var updateNowAction: String { en ? "Update & Relaunch" : "更新并重启" }
  var updateRetryAction: String { en ? "Retry" : "重试" }
  var updateOpenReleaseAction: String { en ? "Download Page" : "打开下载页" }
  var tipViewReleaseNotes: String { en ? "View release notes on GitHub" : "在 GitHub 查看更新日志" }
  var tipDismissUpdate: String { en ? "Skip this version" : "忽略此版本" }
  func updateDownloading(_ version: String, progress: Double?) -> String {
    if let progress {
      let pct = Int((progress * 100).rounded())
      return en ? "Downloading v\(version) (\(pct)%)…" : "正在下载 v\(version) (\(pct)%)…"
    }
    return en ? "Downloading v\(version)…" : "正在下载 v\(version)…"
  }
  func updateVerifying(_ version: String) -> String {
    en ? "Verifying v\(version) package…" : "正在校验 v\(version) 安装包…"
  }
  func updateInstalling(_ version: String) -> String {
    en ? "Installing v\(version) and relaunching…" : "正在安装 v\(version) 并重启…"
  }
  func updateErrorText(_ error: UpdateFailure) -> String {
    switch error {
    case .checkFailed:
      return en ? "Could not check for updates. Check network." : "检查更新失败，请检查网络连接"
    case .missingPackage:
      return en ? "No downloadable zip package found in release." : "该版本未提供自动更新压缩包，请手动下载"
    case .missingChecksum:
      return en ? "Release checksum missing; please update manually." : "缺少安装包校验和，为安全起见请手动下载"
    case .checksumMismatch:
      return en ? "SHA-256 verification failed. Update aborted." : "安装包 SHA-256 校验不通过，已中止更新"
    case .invalidPackage:
      return en ? "Downloaded app bundle is invalid." : "下载的应用包校验无效，已中止更新"
    case .signatureInvalid:
      return en ? "App signature verification failed." : "安装包代码签名验证失败，已中止更新"
    case .notWritableLocation:
      return en
        ? "Current app folder is read-only. Download and drag manually."
        : "当前应用所在目录不可写，请打开下载页手动替换"
    case .installFailed:
      return en ? "Update failed. Try again or download manually." : "更新安装失败，请重试或手动下载"
    }
  }

  func errorText(_ error: ModelError) -> String {
    switch error {
    case .cliNotFound:
      return en
        ? "agys CLI not found. Install agys (or the legacy agyx) or set AGYS_CLI."
        : "未找到 agys CLI，请先安装 agys（或旧版 agyx），或设置 AGYS_CLI"
    case .listFailed:
      return en ? "Failed to read accounts from agys CLI" : "无法读取账号列表，请检查 agys CLI"
    case .loginIncomplete:
      return en ? "Sign-in was not completed. Please try again." : "登录未完成，请重试"
    case .actionFailed:
      return en ? "Operation failed. Check current sign-in status." : "操作失败，请检查当前登录状态"
    case .switchUnconfirmed:
      return en ? "Switch not confirmed. Refresh accounts." : "未确认切换，请重新读取账号"
    case .switchFailed:
      return en ? "Switch failed. Check account sign-in." : "切换失败，请检查账号登录状态"
    }
  }

  func countdown(_ bucket: Bucket, now: Date = Date()) -> String? {
    guard let reset = bucket.reset else { return nil }
    let secs = Int(reset.timeIntervalSince(now).rounded())
    guard secs > 0 else { return nil }
    if secs < 60 { return en ? "<1m" : "<1分" }
    let mins = (secs + 30) / 60
    let d = mins / 1440
    let h = (mins % 1440) / 60
    let m = mins % 60
    if d > 0 { return en ? "\(d)d \(h)h" : "\(d)天 \(h)时" }
    if h > 0 { return en ? "\(h)h \(m)m" : "\(h)时 \(m)分" }
    return en ? "\(m)m" : "\(m)分"
  }

  func resetBadge(_ bucket: Bucket, now: Date = Date()) -> String {
    if bucket.percent == 100 && bucket.reset == nil { return en ? "Full" : "已满" }
    if let cd = countdown(bucket, now: now) {
      return en ? "Resets in \(cd)" : "\(cd)后重置"
    }
    if let reset = bucket.reset {
      let formatted = reset.formatted(.dateTime.month(.twoDigits).day().hour().minute())
      return en ? "Resets \(formatted)" : "重置 \(formatted)"
    }
    return bucket.percent == 100 ? (en ? "Full" : "已满") : "—"
  }

  func bucketTooltip(_ label: String, _ bucket: Bucket?, now: Date = Date()) -> String {
    guard let bucket else {
      return en ? "\(label) · No data" : "\(label) 暂无数据"
    }
    let header = en ? "\(label) \(bucket.percent)% left" : "\(label) 剩余 \(bucket.percent)%"
    if let cd = countdown(bucket, now: now), let reset = bucket.reset {
      let at = reset.formatted(.dateTime.month(.twoDigits).day().hour().minute())
      return en ? "\(header) · Resets in \(cd) (\(at))" : "\(header) · \(cd)后重置 (\(at))"
    }
    if let reset = bucket.reset {
      let at = reset.formatted(.dateTime.month(.twoDigits).day().hour().minute())
      return en ? "\(header) · Resets \(at)" : "\(header) · 重置于 \(at)"
    }
    if bucket.percent == 100 {
      return en ? "\(header) · Full" : "\(header) · 额度已满"
    }
    return en ? "\(header) · Reset time unknown" : "\(header) · 重置时间未知"
  }
}

import Darwin
import Foundation

/// 切号、导入、启动 agy、会话内重启。
func eprint(_ s: String) {
  FileHandle.standardError.write(Data((s + "\n").utf8))
}

public enum Switcher {
  /// 把账号写成 agy 的登录态（下次启动 agy 生效），并写 pin 让菜单栏 App 跟随。
  public static func use(_ entry: AgysStore.Entry, store: AgysStore, auth: AuthService = .shared) async throws {
    let token: StoredToken
    do {
      token = try await auth.freshToken(email: entry.email, store: store)
    } catch let e as AgysError {
      // 统一登录的 token 交给 agy 自己续期：续不了也照样写回去
      guard let saved = store.token(for: entry.email), saved.unified else { throw e }
      token = saved
    }
    try AgyCredential.write(email: entry.email, token: token)
    writePin(entry.email, store: store)
  }

  public static func writePin(_ email: String, store: AgysStore) {
    try? FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
    try? Data((email + "\n").utf8).write(to: store.directory.appendingPathComponent("pin"), options: .atomic)
  }

  public struct ImportResult: Sendable, Equatable {
    public let email: String
    /// 存下的是统一登录的 token：查额度只有"All Models"，需改用 `agys add` 登录这个账号
    public let quotaLimited: Bool
  }

  /// 把 agy 当前登录的账号存进 agys。
  @discardableResult
  public static func importCurrent(alias: String?, store: AgysStore) throws -> ImportResult {
    guard let cred = AgyCredential.read() else {
      throw AgysError("agy is not signed in (no keychain item or token file found); sign in with `agy` first")
    }
    guard let email = cred.email, let token = cred.token else {
      throw AgysError("agy's sign-in has no refresh token or email")
    }
    let keep = keepsExisting(current: token, existing: store.token(for: email))
    if !keep { try store.saveToken(token, for: email) }
    try store.upsert(email: email, alias: alias)
    return ImportResult(email: email, quotaLimited: token.unified && !keep)
  }

  /// 统一登录的 token 查额度时只返回"All Models"、没有周/5 小时窗口和会员等级（已实测），
  /// 所以已有普通 token 时保留普通的；切到该账号时写旧轨道，agy 照常可用。
  static func keepsExisting(current: StoredToken, existing: StoredToken?) -> Bool {
    guard current.unified, let existing else { return false }
    return !existing.unified
  }

  // MARK: 切号确认（并入原 agy-switch-guard.sh）

  public struct Environment: Sendable {
    public let desktopRunning: Bool
    public let cliSessions: Int
  }

  public static func detectEnvironment() -> Environment {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/ps")
    p.arguments = ["-axo", "pid=,args="]
    var env = ProcessInfo.processInfo.environment
    env["LC_ALL"] = "C"
    p.environment = env
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return Environment(desktopRunning: false, cliSessions: 0) }
    let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    return parse(ps: text, selfPID: getpid())
  }

  static func parse(ps text: String, selfPID: Int32) -> Environment {
    var desktop = false
    var count = 0
    for raw in text.split(separator: "\n") {
      let line = raw.trimmingCharacters(in: .whitespaces)
      guard let space = line.firstIndex(of: " "), let pid = Int32(line[..<space]) else { continue }
      let args = line[space...].trimmingCharacters(in: .whitespaces)
      if args.range(of: #"Antigravity\.app/Contents/(MacOS/Antigravity|Resources/bin/language_server)"#, options: .regularExpression) != nil {
        desktop = true
      }
      if pid == selfPID || args.contains("--hub") || args.contains(".app/Contents/") { continue }
      let exe = args.split(separator: " ").first.map { ($0 as Substring).split(separator: "/").last ?? "" } ?? ""
      if exe == "agy" { count += 1 }
    }
    return Environment(desktopRunning: desktop, cliSessions: count)
  }

  /// 交互确认；非交互终端默认不切。返回 true 表示继续。
  public static func confirm(command: String, target: String, env: Environment, isTTY: Bool, readLine: () -> String?) -> Bool {
    eprint("")
    eprint("⚠️  即将切换账号：agys \(command) \(target)")
    if env.desktopRunning {
      eprint("  • 检测到 Antigravity 桌面端正在运行：切号后桌面端会自动重载登录态，并中断当前所有执行中的会话与后台任务。")
    }
    if env.cliSessions > 0 {
      eprint("  • 同时检测到 \(env.cliSessions) 个运行中的 agy 终端会话，约 55 分钟后自动刷新 token 时可能覆写全局账号。")
    }
    if !env.desktopRunning && env.cliSessions == 0 {
      eprint("  • 将立即修改本地全局登录凭据（Keychain）。")
    }
    guard isTTY else {
      eprint("已取消切换（非交互终端默认不切）。请向用户确认后附带 --yes（或 AGYS_SKIP_CONFIRM=1）再执行。")
      return false
    }
    FileHandle.standardError.write(Data("确认切换到「\(target)」吗？[y/N] ".utf8))
    let reply = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    if reply == "y" || reply == "yes" { return true }
    eprint("已取消切换（默认不切）。")
    return false
  }

  // MARK: 启动 agy，并支持会话内重启

  struct RunRecord: Codable {
    var email: String
    var pid: Int32
    var child: Int32
    var cwd: String
    var restart: Restart?
    struct Restart: Codable {
      var email: String
      var conversation: String?
      var after: Double
    }
  }

  static func recordURL(_ pid: Int32, store: AgysStore) -> URL {
    store.runDirectory.appendingPathComponent("\(pid).json")
  }

  /// 以当前登录账号启动 agy；agy 退出时若有重启请求，就用新账号接着原对话再启动。
  public static func runAgy(args: [String], email: String, store: AgysStore) throws -> Int32 {
    guard let agy = AgyLocator.binary() else { throw AgysError("agy not found in PATH or ~/.local/bin") }
    try FileManager.default.createDirectory(at: store.runDirectory, withIntermediateDirectories: true)
    let me = getpid()
    let url = recordURL(me, store: store)
    defer { try? FileManager.default.removeItem(at: url) }
    signal(SIGINT, SIG_IGN)  // Ctrl-C 交给前台的 agy
    var currentArgs = args
    var currentEmail = email
    while true {
      let child = try spawnInForeground(agy, args: currentArgs)
      var record = RunRecord(
        email: currentEmail, pid: me, child: child,
        cwd: FileManager.default.currentDirectoryPath, restart: nil)
      try? JSONEncoder().encode(record).write(to: url, options: .atomic)
      let watcher = watchRestart(url: url, child: child)
      let status = waitForExit(child)
      watcher.cancel()
      guard let data = try? Data(contentsOf: url),
        let latest = try? JSONDecoder().decode(RunRecord.self, from: data),
        let req = latest.restart
      else { return status }
      record = latest
      currentEmail = req.email
      currentArgs = resumeArgs(original: args, conversation: req.conversation)
      FileHandle.standardError.write(Data("\nagys: restarting agy as \(req.email)…\n".utf8))
    }
  }

  /// 启动子进程并留在当前进程组里。Foundation 的 `Process` 会把子进程放进新的进程组，
  /// 交互式 agy 一读写终端就会被 SIGTTIN/SIGTTOU 暂停（ps 状态 T），界面一直空白。
  /// 子进程的信号处理恢复默认（父进程忽略了 SIGINT），信号屏蔽清空。
  static func spawnInForeground(_ path: String, args: [String]) throws -> pid_t {
    var attr: posix_spawnattr_t?
    posix_spawnattr_init(&attr)
    defer { posix_spawnattr_destroy(&attr) }
    var defaults = sigset_t()
    sigemptyset(&defaults)
    for s in [SIGINT, SIGQUIT, SIGTSTP, SIGTTIN, SIGTTOU, SIGPIPE, SIGTERM, SIGHUP] { sigaddset(&defaults, s) }
    posix_spawnattr_setsigdefault(&attr, &defaults)
    var mask = sigset_t()
    sigemptyset(&mask)
    posix_spawnattr_setsigmask(&attr, &mask)
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
    let argv: [UnsafeMutablePointer<CChar>?] = ([path] + args).map { strdup($0) } + [nil]
    let envp: [UnsafeMutablePointer<CChar>?] =
      ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer {
      argv.forEach { free($0) }
      envp.forEach { free($0) }
    }
    var pid: pid_t = 0
    let rc = posix_spawn(&pid, path, nil, &attr, argv, envp)
    guard rc == 0 else { throw AgysError("failed to start agy: \(String(cString: strerror(rc)))") }
    return pid
  }

  /// 等子进程退出，返回 shell 风格的退出码（被信号结束时为 128+信号）。
  static func waitForExit(_ pid: pid_t) -> Int32 {
    var status: Int32 = 0
    while waitpid(pid, &status, 0) == -1 {
      if errno != EINTR { return 1 }
    }
    let sig = status & 0x7f
    return sig == 0 ? (status >> 8) & 0xff : 128 + sig
  }

  /// 重启时去掉会重新触发初始提示或冲突的参数，再接上原对话。
  static func resumeArgs(original: [String], conversation: String?) -> [String] {
    let withValue: Set<String> = ["--conversation", "-r", "--resume", "-i", "--prompt-interactive", "-p", "--print", "--prompt"]
    let flags: Set<String> = ["-c", "--continue"]
    var out: [String] = []
    var i = 0
    while i < original.count {
      let a = original[i]
      let name = a.split(separator: "=", maxSplits: 1).first.map(String.init) ?? a
      if withValue.contains(name) {
        i += a.contains("=") ? 1 : 2
        continue
      }
      if flags.contains(a) {
        i += 1
        continue
      }
      out.append(a)
      i += 1
    }
    if let conversation, !conversation.isEmpty { return out + ["--conversation", conversation] }
    return out + ["--continue"]
  }

  private static func watchRestart(url: URL, child: Int32) -> DispatchSourceTimer {
    let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "agys.restart-watch"))
    final class Box: @unchecked Sendable { var signalled: Date? }
    let box = Box()
    timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
    timer.setEventHandler {
      guard let data = try? Data(contentsOf: url),
        let rec = try? JSONDecoder().decode(RunRecord.self, from: data), let req = rec.restart
      else { return }
      let now = Date().timeIntervalSince1970
      if box.signalled == nil, now >= req.after {
        kill(child, SIGTERM)
        box.signalled = Date()
      } else if let s = box.signalled, Date().timeIntervalSince(s) > 8 {
        kill(child, SIGKILL)
      }
    }
    timer.resume()
    return timer
  }

  /// 在 agy 会话里调用：找到启动这个 agy 的 `agys run/start`，请求它换号后接着原对话重启。
  public static func requestRestart(
    to entry: AgysStore.Entry, delay: Double, force: Bool, store: AgysStore
  ) async throws {
    guard let (url, record) = findOwningRecord(store: store) else {
      throw AgysError("restart needs agy started by agys (`agys run` / `agys start`); none found for this session")
    }
    let conversation = ProcessInfo.processInfo.environment["ANTIGRAVITY_CONVERSATION_ID"]
    if conversation?.isEmpty != false && !force {
      throw AgysError("could not tell which conversation to resume (ANTIGRAVITY_CONVERSATION_ID is not set); use --force to restart with --continue")
    }
    try await use(entry, store: store)
    var rec = record
    rec.restart = RunRecord.Restart(
      email: entry.email, conversation: conversation, after: Date().timeIntervalSince1970 + max(0, delay))
    try JSONEncoder().encode(rec).write(to: url, options: .atomic)
  }

  static func findOwningRecord(store: AgysStore) -> (URL, RunRecord)? {
    let files = (try? FileManager.default.contentsOfDirectory(at: store.runDirectory, includingPropertiesForKeys: nil)) ?? []
    var byChild: [Int32: (URL, RunRecord)] = [:]
    for f in files where f.pathExtension == "json" {
      if let d = try? Data(contentsOf: f), let r = try? JSONDecoder().decode(RunRecord.self, from: d) {
        byChild[r.child] = (f, r)
      }
    }
    var pid = getppid()
    for _ in 0..<32 {
      if let hit = byChild[pid] { return hit }
      guard let parent = parentPID(of: pid), parent > 1, parent != pid else { return nil }
      pid = parent
    }
    return nil
  }

  static func parentPID(of pid: Int32) -> Int32? {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
    return info.kp_eproc.e_ppid
  }

  /// 清理已经不存在的进程留下的运行记录。
  public static func pruneRunRecords(store: AgysStore) {
    let files = (try? FileManager.default.contentsOfDirectory(at: store.runDirectory, includingPropertiesForKeys: nil)) ?? []
    for f in files where f.pathExtension == "json" {
      guard let pid = Int32(f.deletingPathExtension().lastPathComponent) else { continue }
      if kill(pid, 0) != 0 && errno == ESRCH { try? FileManager.default.removeItem(at: f) }
    }
  }
}

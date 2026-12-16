import AgysCore
import Darwin
import Foundation

/// 打包在 agys.app/Contents/MacOS 里时，取 App 的版本号（经 ~/.local/bin/agys 符号链接调用也能找到）。
let version: String = {
  // 用进程真实路径（经 PATH 里的符号链接调用时 argv[0] 只是 "agys"）
  var buf = [CChar](repeating: 0, count: 4096)
  let n = proc_pidpath(getpid(), &buf, UInt32(buf.count))
  let path = n > 0 ? String(cString: buf) : CommandLine.arguments[0]
  let exe = URL(fileURLWithPath: path).resolvingSymlinksInPath()
  let plist = exe.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
  let info = NSDictionary(contentsOf: plist)
  return (info?["CFBundleShortVersionString"] as? String) ?? "dev"
}()

let help = """
  agys: switch the account agy signs in with

  Usage:
    agys add [--alias NAME] [--hint EMAIL] [--no-browser]
                                   sign in a Google account in the browser and save it
                                   (--no-browser: only print the link, to open it in any browser)
    agys import [--alias NAME]     save the account agy is signed in with right now
    agys ls                        list saved accounts (* = agy's current account)
    agys usage [ACCOUNT…] [--json] quota left for every account (or some)
    agys use ACCOUNT [-y]          make ACCOUNT agy's account for the next launch
    agys run ACCOUNT [AGY ARGS]    switch to ACCOUNT and start agy right away
    agys ACCOUNT [AGY ARGS]        same as run
    agys start [AGY ARGS]          start agy as the current account (alias agy to this)
    agys restart ACCOUNT [--delay S] [--force] [-y]
                                   inside an agy session: switch and restart agy on
                                   the same conversation (needs agy started by agys)
    agys alias ACCOUNT NAME        set a short name for an account ("" removes it)
    agys rm ACCOUNT                forget an account
    agys --version

  ACCOUNT is a number from 'agys ls', an alias, an email, a unique prefix, or 'next'
  (the account after the one agy uses now).

  Running agy sessions keep their own account but write their refreshed token back to
  agy's keychain item about once an hour. The agys menu bar app puts the chosen
  account back when that happens; without it, prefer 'agys ACCOUNT' over 'use'.
  """

func fail(_ message: String, code: Int32 = 1) -> Never {
  FileHandle.standardError.write(Data("agys: \(message)\n".utf8))
  exit(code)
}

func out(_ s: String) {
  FileHandle.standardOutput.write(Data((s.hasSuffix("\n") ? s : s + "\n").utf8))
}

/// 取出 `--name value` / `--name=value`，返回剩余参数。
func option(_ name: String, in args: inout [String]) -> String? {
  if let i = args.firstIndex(where: { $0 == name }), i + 1 < args.count {
    let v = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return v
  }
  if let i = args.firstIndex(where: { $0.hasPrefix(name + "=") }) {
    let v = String(args[i].dropFirst(name.count + 1))
    args.remove(at: i)
    return v
  }
  return nil
}

func flag(_ names: [String], in args: inout [String]) -> Bool {
  let hit = args.contains { names.contains($0) }
  args.removeAll { names.contains($0) }
  return hit
}

let store = AgysStore.current()

func confirmSwitch(_ command: String, _ target: AgysStore.Entry, skip: Bool) -> Bool {
  if skip || ProcessInfo.processInfo.environment["AGYS_SKIP_CONFIRM"] == "1" { return true }
  if store.activeEmail()?.caseInsensitiveCompare(target.email) == .orderedSame { return true }
  return Switcher.confirm(
    command: command, target: target.email, env: Switcher.detectEnvironment(),
    isTTY: isatty(0) == 1, readLine: { Swift.readLine() })
}

func main() async -> Int32 {
  var args = Array(CommandLine.arguments.dropFirst())
  guard let cmd = args.first else {
    out(help)
    return 0
  }
  args.removeFirst()
  do {
    switch cmd {
    case "-h", "--help", "help":
      out(help)

    case "--version", "version":
      out("agys \(version)")

    case "ls", "list":
      out(String(decoding: store.listOutput() ?? Data(), as: UTF8.self))

    case "usage":
      let json = flag(["--json"], in: &args)
      let entries = store.entries() ?? []
      let targets = try args.isEmpty ? entries : args.map { try store.resolve($0) }
      let active = store.activeEmail()
      let results = await withTaskGroup(of: (Int, Result<Usage.Result, Error>).self) { group in
        for (i, e) in targets.enumerated() {
          group.addTask {
            do { return (i, .success(try await Usage.fetch(email: e.email, store: store))) } catch {
              return (i, .failure(error))
            }
          }
        }
        var all: [(Int, Result<Usage.Result, Error>)] = []
        for await r in group { all.append(r) }
        return all.sorted { $0.0 < $1.0 }.map(\.1)
      }
      var ok: [Usage.Result] = []
      var failed = false
      for r in results {
        switch r {
        case .success(let u): ok.append(u)
        case .failure(let e):
          failed = true
          FileHandle.standardError.write(Data("agys: \(e.localizedDescription)\n".utf8))
        }
      }
      if json {
        out(String(decoding: try Usage.json(ok), as: UTF8.self))
      } else {
        out(ok.map { Usage.text($0, active: $0.email.caseInsensitiveCompare(active ?? "") == .orderedSame) }
          .joined(separator: "\n\n"))
      }
      return failed && ok.isEmpty ? 1 : 0

    case "use":
      let yes = flag(["-y", "--yes"], in: &args)
      guard let key = args.first else { fail("usage: agys use ACCOUNT") }
      let target = try store.resolve(key)
      guard confirmSwitch("use", target, skip: yes) else { return 1 }
      try await Switcher.use(target, store: store)
      out("agy will use \(target.email) from its next launch")

    case "run":
      guard let key = args.first else { fail("usage: agys run ACCOUNT [AGY ARGS]") }
      let target = try store.resolve(key)
      try await Switcher.use(target, store: store)
      return try Switcher.runAgy(args: Array(args.dropFirst()), email: target.email, store: store)

    case "start":
      guard let email = store.activeEmail() else { fail("agy is not signed in; run `agys use ACCOUNT` first") }
      return try Switcher.runAgy(args: args, email: email, store: store)

    case "restart":
      let yes = flag(["-y", "--yes"], in: &args)
      let force = flag(["--force"], in: &args)
      let delay = option("--delay", in: &args).flatMap(Double.init) ?? 2
      guard let key = args.first else { fail("usage: agys restart ACCOUNT [--delay S] [--force]") }
      let target = try store.resolve(key)
      guard confirmSwitch("restart", target, skip: yes) else { return 1 }
      try await Switcher.requestRestart(to: target, delay: delay, force: force, store: store)
      out("agy will restart as \(target.email) in \(Int(delay))s and resume this conversation")

    case "add":
      let alias = option("--alias", in: &args)
      let hint = option("--hint", in: &args)
      let noBrowser = flag(["--no-browser"], in: &args)
      let result = try await AuthService.shared.login(
        store: store, hint: hint, openBrowser: !noBrowser,
        printURL: { url in
          FileHandle.standardError.write(
            Data("\(noBrowser ? "Open this link to sign in" : "Opening the browser to sign in. If it does not open, use this link"):\n\(url.absoluteString)\n".utf8))
        })
      try store.saveToken(result.token, for: result.email)
      try store.upsert(email: result.email, alias: alias)
      out("saved \(result.email)")

    case "import":
      let alias = option("--alias", in: &args)
      let r = try Switcher.importCurrent(alias: alias, store: store)
      out("saved \(r.email)")
      if r.quotaLimited {
        FileHandle.standardError.write(Data("""
          note: this sign-in came from agy's new login (agy 1.5.30+). Google returns no Gemini / Claude quota \
          for it, so agys cannot show this account's quota.
          Run `agys add` and sign in with \(r.email) to fix it.

          """.utf8))
      }

    case "alias":
      guard args.count >= 2 else { fail("usage: agys alias ACCOUNT NAME") }
      let target = try store.resolve(args[0])
      try store.setAlias(args[1], for: target.email)
      out(args[1].isEmpty ? "removed the alias of \(target.email)" : "\(target.email) is now \"\(args[1])\"")

    case "rm", "remove":
      guard let key = args.first else { fail("usage: agys rm ACCOUNT") }
      let target = try store.resolve(key)
      try store.remove(email: target.email)
      out("forgot \(target.email)")

    default:
      // agys ACCOUNT [AGY ARGS] == agys run ACCOUNT [AGY ARGS]
      let target = try store.resolve(cmd)
      try await Switcher.use(target, store: store)
      return try Switcher.runAgy(args: args, email: target.email, store: store)
    }
  } catch {
    fail((error as? AgysError)?.message ?? error.localizedDescription)
  }
  return 0
}

Switcher.pruneRunRecords(store: store)
exit(await main())

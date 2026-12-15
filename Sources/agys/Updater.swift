import AppKit
import CryptoKit
import Foundation
import SwiftUI

struct SemVer: Equatable, Comparable, Sendable, CustomStringConvertible {
  let major: Int
  let minor: Int
  let patch: Int
  let prerelease: String?

  var description: String {
    let base = "\(major).\(minor).\(patch)"
    if let prerelease, !prerelease.isEmpty {
      return "\(base)-\(prerelease)"
    }
    return base
  }

  init?(_ raw: String) {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.hasPrefix("v") || text.hasPrefix("V") {
      text.removeFirst()
    }
    if let plus = text.firstIndex(of: "+") {
      text = String(text[..<plus])
    }
    let pre: String?
    if let dash = text.firstIndex(of: "-") {
      let suffix = String(text[text.index(after: dash)...])
      pre = suffix.isEmpty ? nil : suffix
      text = String(text[..<dash])
    } else {
      pre = nil
    }
    let parts = text.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count >= 2, parts.count <= 3 else { return nil }
    guard let maj = Int(parts[0]), let min = Int(parts[1]), maj >= 0, min >= 0 else { return nil }
    let pat: Int
    if parts.count == 3 {
      guard let parsed = Int(parts[2]), parsed >= 0 else { return nil }
      pat = parsed
    } else {
      pat = 0
    }
    self.major = maj
    self.minor = min
    self.patch = pat
    self.prerelease = pre
  }

  static func < (lhs: SemVer, rhs: SemVer) -> Bool {
    if lhs.major != rhs.major { return lhs.major < rhs.major }
    if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
    if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
    switch (lhs.prerelease, rhs.prerelease) {
    case (nil, nil): return false
    case (_?, nil): return true
    case (nil, _?): return false
    case (let l?, let r?): return l.localizedStandardCompare(r) == .orderedAscending
    }
  }
}

struct ReleaseInfo: Equatable, Sendable {
  let version: SemVer
  let tagName: String
  let htmlURL: URL
  let zipAssetName: String?
  let zipDownloadURL: URL?
  let zipDigestSHA256: String?
  let checksumsURL: URL?
  let notes: String

  private struct RawRelease: Decodable {
    let tag_name: String
    let html_url: String
    let body: String?
    let draft: Bool?
    let prerelease: Bool?
    let assets: [RawAsset]?
  }

  private struct RawAsset: Decodable {
    let name: String
    let browser_download_url: String
    let digest: String?
  }

  static let allowedHosts: Set<String> = [
    "github.com",
    "api.github.com",
    "objects.githubusercontent.com",
    "release-assets.githubusercontent.com",
    "github-releases.githubusercontent.com",
  ]

  static func isTrustedURL(_ url: URL) -> Bool {
    guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else {
      return false
    }
    return allowedHosts.contains(host)
  }

  static func normalizeSHA256(_ raw: String?) -> String? {
    guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
      !text.isEmpty
    else { return nil }
    if text.hasPrefix("sha256:") {
      text.removeFirst("sha256:".count)
    }
    guard text.count == 64, text.allSatisfy({ $0.isHexDigit }) else { return nil }
    return text
  }

  static func parse(from data: Data) throws -> ReleaseInfo? {
    let raw = try JSONDecoder().decode(RawRelease.self, from: data)
    if raw.draft == true || raw.prerelease == true { return nil }
    guard let version = SemVer(raw.tag_name),
      let htmlURL = URL(string: raw.html_url),
      isTrustedURL(htmlURL)
    else { return nil }

    let assets = raw.assets ?? []
    let zipAsset =
      assets.first(where: {
        $0.name.lowercased().hasSuffix("-universal.zip")
      })
      ?? assets.first(where: {
        $0.name.lowercased().hasSuffix(".zip")
      })

    let zipURL: URL?
    if let z = zipAsset, let url = URL(string: z.browser_download_url), isTrustedURL(url) {
      zipURL = url
    } else {
      zipURL = nil
    }

    let checksumsAsset = assets.first(where: {
      $0.name.caseInsensitiveCompare("SHA256SUMS.txt") == .orderedSame
    })
    let checksumsURL: URL?
    if let c = checksumsAsset, let url = URL(string: c.browser_download_url), isTrustedURL(url) {
      checksumsURL = url
    } else {
      checksumsURL = nil
    }

    return ReleaseInfo(
      version: version,
      tagName: raw.tag_name,
      htmlURL: htmlURL,
      zipAssetName: zipAsset?.name,
      zipDownloadURL: zipURL,
      zipDigestSHA256: normalizeSHA256(zipAsset?.digest),
      checksumsURL: checksumsURL,
      notes: raw.body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    )
  }

  static func parseChecksum(for filename: String, in data: Data) -> String? {
    let text = String(decoding: data, as: UTF8.self)
    for rawLine in text.split(whereSeparator: \.isNewline) {
      let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !line.isEmpty else { continue }
      let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
      guard parts.count == 2 else { continue }
      guard let hash = normalizeSHA256(String(parts[0])) else { continue }
      var name = String(parts[1]).trimmingCharacters(in: .whitespaces)
      if name.hasPrefix("*") { name.removeFirst() }
      if name == filename || URL(fileURLWithPath: name).lastPathComponent == filename {
        return hash
      }
    }
    return nil
  }
}

enum UpdateFailure: Equatable, Sendable {
  case checkFailed
  case missingPackage
  case missingChecksum
  case checksumMismatch
  case invalidPackage
  case signatureInvalid
  case notWritableLocation
  case installFailed
}

enum UpdatePhase: Equatable {
  case idle
  case checking
  case upToDate(String)
  case available(ReleaseInfo)
  case downloading(ReleaseInfo, Double?)
  case verifying(ReleaseInfo)
  case installing(ReleaseInfo)
  case failed(UpdateFailure, ReleaseInfo?)

  var isBusy: Bool {
    switch self {
    case .checking, .downloading, .verifying, .installing: return true
    default: return false
    }
  }

  var release: ReleaseInfo? {
    switch self {
    case .available(let r), .downloading(let r, _), .verifying(let r), .installing(let r):
      return r
    case .failed(_, let r):
      return r
    default:
      return nil
    }
  }
}

enum UpdateInstaller {
  static let expectedBundleID = "io.github.gongchunru.agys"

  static func sha256Hex(of fileURL: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: fileURL)
    defer { try? handle.close() }
    var hasher = SHA256()
    while true {
      let chunk = try handle.read(upToCount: 65536) ?? Data()
      if chunk.isEmpty { break }
      hasher.update(data: chunk)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }

  static func canReplaceInPlace(
    bundleURL: URL,
    fileManager: FileManager = .default
  ) -> Bool {
    guard bundleURL.pathExtension == "app" else { return false }
    let path = bundleURL.standardizedFileURL.path
    if path.contains("/AppTranslocation/") || path.hasPrefix("/Volumes/") {
      return false
    }
    let parent = bundleURL.deletingLastPathComponent().path
    return fileManager.isWritableFile(atPath: parent) && fileManager.isWritableFile(atPath: path)
  }

  static func validateExtractedApp(
    at appURL: URL,
    expectedBundleID: String = expectedBundleID,
    minimumVersion: SemVer?
  ) -> SemVer? {
    let infoURL = appURL.appendingPathComponent("Contents/Info.plist")
    guard let data = try? Data(contentsOf: infoURL),
      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any],
      let bundleID = plist["CFBundleIdentifier"] as? String,
      bundleID == expectedBundleID,
      let versionString = plist["CFBundleShortVersionString"] as? String,
      let version = SemVer(versionString),
      let executableName = plist["CFBundleExecutable"] as? String,
      !executableName.isEmpty
    else { return nil }

    let execURL = appURL.appendingPathComponent("Contents/MacOS/\(executableName)")
    guard FileManager.default.isExecutableFile(atPath: execURL.path) else { return nil }
    if let minimumVersion, version < minimumVersion { return nil }
    return version
  }

  static func extractZip(_ zipURL: URL, to destinationDir: URL) async throws {
    try await Task.detached(priority: .userInitiated) {
      let p = Process()
      p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
      p.arguments = ["-x", "-k", zipURL.path, destinationDir.path]
      let errPipe = Pipe()
      p.standardOutput = FileHandle.nullDevice
      p.standardError = errPipe
      try p.run()
      p.waitUntilExit()
      guard p.terminationStatus == 0 else {
        throw NSError(
          domain: "agys.updater", code: Int(p.terminationStatus),
          userInfo: [NSLocalizedDescriptionKey: "ditto extract failed"])
      }
    }.value
  }

  static func verifyCodeSign(of appURL: URL) async -> Bool {
    await Task.detached(priority: .userInitiated) {
      let p = Process()
      p.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
      p.arguments = ["--verify", "--deep", "--strict", appURL.path]
      p.standardOutput = FileHandle.nullDevice
      p.standardError = FileHandle.nullDevice
      do {
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus == 0
      } catch {
        return false
      }
    }.value
  }

  /// 启动脱离当前进程的更新脚本：等待主进程退出 → 同目录拷贝暂存 → 原子替换（失败自动回滚）→ 清理隔离属性并重启新版。
  static func launchReplaceAndRelaunch(
    pid: Int32,
    newAppURL: URL,
    destinationAppURL: URL,
    tempRootURL: URL
  ) throws {
    let script = """
      PID="$1"
      NEW_APP="$2"
      DEST_APP="$3"
      TMP_ROOT="$4"
      STAGE_NEW="${DEST_APP}.agys-new-$$"
      BACKUP_APP="${DEST_APP}.agys-old-$$"

      i=0
      while kill -0 "$PID" 2>/dev/null && [ "$i" -lt 100 ]; do
        sleep 0.1
        i=$((i + 1))
      done

      rm -rf "$STAGE_NEW" "$BACKUP_APP"
      if /usr/bin/ditto "$NEW_APP" "$STAGE_NEW"; then
        if mv "$DEST_APP" "$BACKUP_APP"; then
          if mv "$STAGE_NEW" "$DEST_APP"; then
            /usr/bin/xattr -dr com.apple.quarantine "$DEST_APP" 2>/dev/null || true
            rm -rf "$BACKUP_APP" "$TMP_ROOT"
            /usr/bin/open "$DEST_APP"
            exit 0
          else
            mv "$BACKUP_APP" "$DEST_APP" 2>/dev/null || true
          fi
        fi
      fi

      rm -rf "$STAGE_NEW" "$TMP_ROOT"
      /usr/bin/open "$DEST_APP" 2>/dev/null || true
      exit 1
      """
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = [
      "-c", script, "agys-updater",
      String(pid),
      newAppURL.path,
      destinationAppURL.path,
      tempRootURL.path,
    ]
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run()
  }
}

private final class FileDownloadSessionDelegate: NSObject, URLSessionDownloadDelegate,
  @unchecked Sendable
{
  private let lock = NSLock()
  private var continuation: CheckedContinuation<URL, Error>?
  private let destinationURL: URL
  private let onProgress: @Sendable (Double?) -> Void

  init(destinationURL: URL, onProgress: @escaping @Sendable (Double?) -> Void) {
    self.destinationURL = destinationURL
    self.onProgress = onProgress
  }

  func attach(_ continuation: CheckedContinuation<URL, Error>) {
    lock.lock()
    self.continuation = continuation
    lock.unlock()
  }

  private func finish(_ result: Result<URL, Error>) {
    lock.lock()
    let cont = continuation
    continuation = nil
    lock.unlock()
    cont?.resume(with: result)
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    if request.url?.scheme?.lowercased() == "https" {
      completionHandler(request)
    } else {
      completionHandler(nil)
    }
  }

  func urlSession(
    _ session: URLSession,
    downloadTask: URLSessionDownloadTask,
    didWriteData bytesWritten: Int64,
    totalBytesWritten: Int64,
    totalBytesExpectedToWrite: Int64
  ) {
    if totalBytesExpectedToWrite > 0 {
      let progress = min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
      onProgress(progress)
    } else {
      onProgress(nil)
    }
  }

  func urlSession(
    _ session: URLSession,
    downloadTask: URLSessionDownloadTask,
    didFinishDownloadingTo location: URL
  ) {
    do {
      if let http = downloadTask.response as? HTTPURLResponse,
        !(200...299).contains(http.statusCode)
      {
        throw URLError(.badServerResponse)
      }
      let fm = FileManager.default
      if fm.fileExists(atPath: destinationURL.path) {
        try fm.removeItem(at: destinationURL)
      }
      try fm.moveItem(at: location, to: destinationURL)
      finish(.success(destinationURL))
    } catch {
      finish(.failure(error))
    }
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    didCompleteWithError error: Error?
  ) {
    if let error {
      finish(.failure(error))
    }
  }
}

@MainActor @Observable final class Updater {
  static let latestReleaseAPI = URL(
    string: "https://api.github.com/repos/gongchunru/agys/releases/latest")!
  static let releasesPageURL = URL(string: "https://github.com/gongchunru/agys/releases/latest")!
  static let autoCheckInterval: TimeInterval = 12 * 60 * 60

  private let defaults: UserDefaults
  private var upToDateResetTask: Task<Void, Never>?

  var phase: UpdatePhase = .idle

  var autoCheckUpdates: Bool {
    didSet {
      defaults.set(autoCheckUpdates, forKey: "autoCheckUpdates")
    }
  }

  var currentVersion: String { currentVersionProvider() }

  var currentVersionProvider: () -> String = {
    (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.0.0"
  }
  var currentBundleURLProvider: () -> URL = { Bundle.main.bundleURL }
  var canReplaceInPlaceCheck: (URL) -> Bool = { UpdateInstaller.canReplaceInPlace(bundleURL: $0) }
  var nowProvider: () -> Date = { Date() }

  var fetchData: @Sendable (URL) async throws -> Data = { url in
    var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
    req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    let ver = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.0.0"
    req.setValue("agys/\(ver)", forHTTPHeaderField: "User-Agent")
    let (data, response) = try await URLSession.shared.data(for: req)
    if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
      throw URLError(.badServerResponse)
    }
    return data
  }

  var downloadFile: @Sendable (URL, URL, @escaping @Sendable (Double?) -> Void) async throws -> URL =
    { url, destinationURL, onProgress in
      let delegate = FileDownloadSessionDelegate(
        destinationURL: destinationURL, onProgress: onProgress)
      let config = URLSessionConfiguration.ephemeral
      config.timeoutIntervalForRequest = 30
      config.timeoutIntervalForResource = 300
      let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
      var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
      let ver = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.0.0"
      req.setValue("agys/\(ver)", forHTTPHeaderField: "User-Agent")
      let task = session.downloadTask(with: req)
      defer { session.finishTasksAndInvalidate() }
      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          delegate.attach(continuation)
          task.resume()
        }
      } onCancel: {
        task.cancel()
      }
    }

  var extractZip: @Sendable (URL, URL) async throws -> Void = { zipURL, destDir in
    try await UpdateInstaller.extractZip(zipURL, to: destDir)
  }
  var verifyCodeSign: @Sendable (URL) async -> Bool = { appURL in
    await UpdateInstaller.verifyCodeSign(of: appURL)
  }
  var launchReplaceAndRelaunch: @Sendable (Int32, URL, URL, URL) throws -> Void = {
    pid, newApp, destApp, tempRoot in
    try UpdateInstaller.launchReplaceAndRelaunch(
      pid: pid, newAppURL: newApp, destinationAppURL: destApp, tempRootURL: tempRoot)
  }
  var terminateApp: @MainActor () -> Void = { NSApp.terminate(nil) }

  private var lastCheckedAt: Date? {
    get {
      let ts = defaults.double(forKey: "lastUpdateCheckAt")
      return ts > 0 ? Date(timeIntervalSince1970: ts) : nil
    }
    set {
      if let newValue {
        defaults.set(newValue.timeIntervalSince1970, forKey: "lastUpdateCheckAt")
      } else {
        defaults.removeObject(forKey: "lastUpdateCheckAt")
      }
    }
  }

  private var skippedVersion: String? {
    get { defaults.string(forKey: "skippedUpdateVersion") }
    set {
      if let newValue, !newValue.isEmpty {
        defaults.set(newValue, forKey: "skippedUpdateVersion")
      } else {
        defaults.removeObject(forKey: "skippedUpdateVersion")
      }
    }
  }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    if defaults.object(forKey: "autoCheckUpdates") == nil {
      self.autoCheckUpdates = true
    } else {
      self.autoCheckUpdates = defaults.bool(forKey: "autoCheckUpdates")
    }
  }

  func checkForUpdates(manual: Bool) async {
    guard !phase.isBusy else { return }
    let now = nowProvider()
    if !manual {
      guard autoCheckUpdates else { return }
      if let last = lastCheckedAt, now.timeIntervalSince(last) < Self.autoCheckInterval {
        return
      }
    }
    upToDateResetTask?.cancel()
    if manual {
      phase = .checking
    }

    do {
      let data = try await fetchData(Self.latestReleaseAPI)
      lastCheckedAt = now
      guard let release = try ReleaseInfo.parse(from: data),
        let current = SemVer(currentVersion)
      else {
        if manual { showUpToDateTemporarily() }
        return
      }
      if release.version > current {
        if !manual, skippedVersion == release.version.description {
          return
        }
        if manual {
          skippedVersion = nil
        }
        phase = .available(release)
      } else if manual {
        showUpToDateTemporarily()
      } else if case .available = phase {
        phase = .idle
      }
    } catch {
      if manual {
        phase = .failed(.checkFailed, nil)
      }
    }
  }

  func dismissUpdate() {
    upToDateResetTask?.cancel()
    if case .available(let release) = phase {
      skippedVersion = release.version.description
    }
    phase = .idle
  }

  func openReleasePage(_ release: ReleaseInfo? = nil) {
    let url = release?.htmlURL ?? phase.release?.htmlURL ?? Self.releasesPageURL
    NSWorkspace.shared.open(url)
  }

  func installUpdate(_ release: ReleaseInfo) async {
    guard !phase.isBusy else { return }
    guard let zipURL = release.zipDownloadURL, let zipName = release.zipAssetName else {
      phase = .failed(.missingPackage, release)
      return
    }
    let destAppURL = currentBundleURLProvider()
    guard canReplaceInPlaceCheck(destAppURL) else {
      phase = .failed(.notWritableLocation, release)
      return
    }
    guard release.checksumsURL != nil || release.zipDigestSHA256 != nil else {
      phase = .failed(.missingChecksum, release)
      return
    }

    let fm = FileManager.default
    let tempRoot = fm.temporaryDirectory.appendingPathComponent(
      "agys-update-\(UUID().uuidString)", isDirectory: true)
    var handoffToHelper = false
    defer {
      if !handoffToHelper {
        try? fm.removeItem(at: tempRoot)
      }
    }

    do {
      try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
      let downloadedZip = tempRoot.appendingPathComponent(zipName)
      phase = .downloading(release, 0)
      _ = try await downloadFile(zipURL, downloadedZip) { [weak self] progress in
        Task { @MainActor [weak self] in
          guard let self, case .downloading(let current, _) = self.phase, current == release else {
            return
          }
          self.phase = .downloading(release, progress)
        }
      }

      phase = .verifying(release)

      // 优先从 SHA256SUMS.txt 核验；若同时带 API digest 则双校验一致
      var expectedSHA256: String?
      if let checksumsURL = release.checksumsURL {
        let checksumsData = try await fetchData(checksumsURL)
        expectedSHA256 = ReleaseInfo.parseChecksum(for: zipName, in: checksumsData)
      }
      if let apiDigest = release.zipDigestSHA256 {
        if let fileDigest = expectedSHA256, fileDigest != apiDigest {
          phase = .failed(.checksumMismatch, release)
          return
        }
        expectedSHA256 = expectedSHA256 ?? apiDigest
      }
      guard let expectedSHA256 else {
        phase = .failed(.missingChecksum, release)
        return
      }
      let actualSHA256 = try UpdateInstaller.sha256Hex(of: downloadedZip)
      guard actualSHA256 == expectedSHA256 else {
        phase = .failed(.checksumMismatch, release)
        return
      }

      let extractDir = tempRoot.appendingPathComponent("extracted", isDirectory: true)
      try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
      try await extractZip(downloadedZip, extractDir)

      let newAppURL = extractDir.appendingPathComponent("agys.app")
      guard
        let extractedVersion = UpdateInstaller.validateExtractedApp(
          at: newAppURL, minimumVersion: release.version),
        let current = SemVer(currentVersion),
        extractedVersion > current
      else {
        phase = .failed(.invalidPackage, release)
        return
      }

      guard await verifyCodeSign(newAppURL) else {
        phase = .failed(.signatureInvalid, release)
        return
      }

      phase = .installing(release)
      try launchReplaceAndRelaunch(
        ProcessInfo.processInfo.processIdentifier,
        newAppURL,
        destAppURL,
        tempRoot
      )
      handoffToHelper = true
      terminateApp()
    } catch {
      phase = .failed(.installFailed, release)
    }
  }

  private func showUpToDateTemporarily() {
    phase = .upToDate(currentVersion)
    upToDateResetTask?.cancel()
    upToDateResetTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(4))
      guard !Task.isCancelled else { return }
      if case .upToDate = self?.phase {
        self?.phase = .idle
      }
    }
  }
}

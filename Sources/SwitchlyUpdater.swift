import AppKit
import Combine
import CryptoKit

enum UpdateFailure: LocalizedError {
    case release, download, timeout, checksum, location, permissions, incompatible, installation

    var errorDescription: String? {
        switch self {
        case .release: "暂时无法检查更新"
        case .download: "下载失败，请重试"
        case .timeout: "多次下载超时，请稍后重试"
        case .checksum: "安装包校验失败，请重新下载"
        case .location: "请先将 Switchly 移到「应用程序」再打开"
        case .permissions: "没有权限替换应用，请手动安装"
        case .incompatible: "安装包版本或签名不匹配"
        case .installation: "安装失败，请重试"
        }
    }
}

@MainActor
final class UpdateDownload: NSObject, URLSessionTaskDelegate {
    private weak var active: URLSessionTask?

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                                newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let github = ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"]
        guard task.originalRequest?.url?.host == "github.com", let url = request.url, url.scheme == "https",
              let host = url.host, github.contains(host), url.user == nil, url.password == nil else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    nonisolated func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        Task { @MainActor in self.active = task }
    }

    func start(session: URLSession, url: URL, expectedSize: Int?,
               onProgress: @escaping @MainActor (UpdateDownloadProgress) -> Void) async throws -> (URL, URLResponse) {
        var last = UpdateDownloadProgress(received: 0, total: expectedSize.map(Int64.init))
        onProgress(last)
        let monitor = Task {
            while !Task.isCancelled {
                try await Task.sleep(for: .milliseconds(125))
                try Task.checkCancellation()
                guard let active else { continue }
                let expected = active.countOfBytesExpectedToReceive
                let total = last.total ?? (expected > 0 ? expected : nil)
                let current = UpdateDownloadProgress(received: active.countOfBytesReceived, total: total)
                if current != last {
                    last = current
                    onProgress(current)
                }
            }
        }
        defer { monitor.cancel() }
        let result = try await session.download(from: url, delegate: self)
        if let size = try? result.0.resourceValues(forKeys: [.fileSizeKey]).fileSize {
            onProgress(UpdateDownloadProgress(received: Int64(size), total: last.total ?? Int64(size)))
        }
        return result
    }
}

struct GitHubUpdate: Sendable {
    private struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let state: String
            let browser_download_url: URL
            let digest: String?
            let size: Int
        }
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
    }

    let version: String
    let url: URL
    let byteCount: Int?
    let sha256: String
    private static let releases = "https://github.com/AntonVanke/Switchly/releases"
    private static let validSize = 1...(128 * 1024 * 1024)

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 12
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 300
        config.httpAdditionalHeaders = ["User-Agent": "Switchly-Updater"]
        return URLSession(configuration: config)
    }()

    static func imageURL(version: String) -> URL {
        URL(string: releases + "/download/v" + version + "/Switchly.dmg")!
    }

    static func latest(currentVersion: String, mirror: UpdateMirror? = nil) async throws -> GitHubUpdate? {
        try await UpdateMirror.preferGitHub(mirror: mirror) {
            try await githubLatest(currentVersion: currentVersion)
        } fallback: { server in
            try await server.latest(session: session, currentVersion: currentVersion)
        }
    }

    private static func githubLatest(currentVersion: String) async throws -> GitHubUpdate? {
        let endpoint = URL(string: "https://api.github.com/repos/AntonVanke/Switchly/releases/latest")!
        var request = URLRequest(url: endpoint, timeoutInterval: 7)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.url == endpoint else { throw UpdateFailure.release }
        if http.statusCode == 403 || http.statusCode == 429 {
            return try await latestFromWebsite(currentVersion: currentVersion)
        }
        guard http.statusCode == 200 else { throw UpdateFailure.release }
        return try parse(data, currentVersion: currentVersion)
    }

    private static func newerVersion(tag: String, than currentVersion: String) throws -> String? {
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard let current = UpdateVersion(currentVersion), let latest = UpdateVersion(version) else {
            throw UpdateFailure.release
        }
        return latest > current ? version : nil
    }

    // On a shared IP GitHub may rate-limit anonymous API requests. Its release page also publishes the asset digest.
    private static func latestFromWebsite(currentVersion: String) async throws -> GitHubUpdate? {
        let (_, page) = try await session.data(for: URLRequest(url: URL(string: releases + "/latest")!, timeoutInterval: 7))
        guard (page as? HTTPURLResponse)?.statusCode == 200, let tag = page.url?.lastPathComponent,
              page.url?.absoluteString == releases + "/tag/" + tag else { throw UpdateFailure.release }
        guard let version = try newerVersion(tag: tag, than: currentVersion) else { return nil }
        let assets = URL(string: releases + "/expanded_assets/" + tag)!
        let (data, response) = try await session.data(for: URLRequest(url: assets, timeoutInterval: 7))
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url == assets else {
            throw UpdateFailure.release
        }
        let url = URL(string: releases + "/download/" + tag + "/Switchly.dmg")!
        let html = String(decoding: data, as: UTF8.self)
        let digest = try websiteDigest(html, path: url.path)
        return GitHubUpdate(version: version, url: url, byteCount: nil, sha256: digest)
    }

    static func websiteDigest(_ html: String, path: String) throws -> String {
        guard let link = html.range(of: "href=\"\(path)\""),
              let end = html[link.upperBound...].range(of: "</li>"),
              let digest = html[link.upperBound..<end.lowerBound].firstMatch(of: /sha256:([0-9a-f]{64})</) else {
            throw UpdateFailure.release
        }
        return String(digest.1)
    }

    static func parse(_ data: Data, currentVersion: String) throws -> GitHubUpdate? {
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard !release.draft, !release.prerelease else { return nil }
        let tag = release.tag_name
        guard let version = try newerVersion(tag: tag, than: currentVersion) else { return nil }
        let assetURL = releases + "/download/\(tag)/Switchly.dmg"
        guard let asset = release.assets.first(where: { $0.name == "Switchly.dmg" && $0.state == "uploaded" }),
              asset.browser_download_url.absoluteString == assetURL,
              validSize.contains(asset.size),
              let digest = asset.digest, digest.hasPrefix("sha256:") else { throw UpdateFailure.release }
        let hash = String(digest.dropFirst("sha256:".count))
        guard hash.count == 64, hash.allSatisfy(\.isHexDigit) else { throw UpdateFailure.release }
        return GitHubUpdate(version: version, url: asset.browser_download_url, byteCount: asset.size, sha256: hash.lowercased())
    }

    func verify(_ image: URL) throws {
        guard let size = try image.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              Self.validSize.contains(size), byteCount == nil || size == byteCount else { throw UpdateFailure.checksum }
        let bytes = try Data(contentsOf: image, options: .mappedIfSafe)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        guard digest == sha256 else { throw UpdateFailure.checksum }
    }

    static func downloadWithRetry(_ download: () async throws -> (URL, URLResponse),
                                  onRetry: (Int, Int) async -> Void) async throws -> (URL, URLResponse) {
        let maxRetries = 2
        var retries = 0
        while true {
            try Task.checkCancellation()
            do {
                return try await download()
            } catch let error as URLError where error.code == .timedOut {
                guard retries < maxRetries else { throw UpdateFailure.timeout }
                retries += 1
                await onRetry(retries, maxRetries)
                try await Task.sleep(for: .seconds(retries))
            }
        }
    }

    func verifiedDownload(mirror: UpdateMirror?, download: (URL) async throws -> (URL, URLResponse)) async throws -> URL {
        func fetch(_ source: URL) async throws -> URL {
            let (file, response) = try await download(source)
            do {
                try Task.checkCancellation()
                guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https",
                      source == url || response.url == source else { throw UpdateFailure.download }
                try verify(file)
                return file
            } catch {
                try? FileManager.default.removeItem(at: file)
                throw error
            }
        }
        return try await UpdateMirror.preferGitHub(mirror: mirror) {
            try await fetch(url)
        } fallback: { server in
            // The exact digest from the selected release binds both sources to the same bytes.
            try await fetch(server.image(version: version))
        }
    }

    func downloadAndStage(installer: URL, mirror: UpdateMirror? = nil,
                          onStatus: @escaping @MainActor @Sendable (String, UpdateDownloadProgress?) -> Void) async throws {
        let file = try await verifiedDownload(mirror: mirror) { source in
            let start = {
                try await UpdateDownload().start(session: Self.session, url: source, expectedSize: byteCount) { progress in
                    onStatus("正在下载 Switchly \(version)", progress)
                }
            }
            if mirror != nil && source == url { return try await start() }
            return try await Self.downloadWithRetry(start) { retry, total in
                await onStatus("下载超时，正在重试（\(retry)/\(total)）…", nil)
            }
        }
        let fm = FileManager.default
        defer { try? fm.removeItem(at: file) }
        try Task.checkCancellation()
        await onStatus("正在安装 Switchly \(version)…", nil)
        let work = fm.temporaryDirectory.appendingPathComponent("Switchly-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let image = work.appendingPathComponent("Switchly.dmg")
        let mount = work.appendingPathComponent("volume", isDirectory: true)
        defer {
            try? fm.removeItem(at: image)
            rmdir(mount.path)
            rmdir(work.path)
        }
        try fm.moveItem(at: file, to: image)
        try fm.createDirectory(at: mount, withIntermediateDirectories: false)
        let hdiutil = URL(fileURLWithPath: "/usr/bin/hdiutil")
        let attach = try run(hdiutil, ["attach", "-readonly", "-quiet", "-nobrowse", "-noautoopen",
                                      "-mountpoint", mount.path, image.path])
        guard attach == 0 else { throw UpdateFailure.installation }
        defer { _ = try? run(hdiutil, ["detach", "-quiet", mount.path]) }
        let app = mount.appendingPathComponent("Switchly.app", isDirectory: true)
        guard try app.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw UpdateFailure.incompatible
        }
        switch try run(installer, ["--update", app.path, version]) {
        case 0: return
        case 3: throw UpdateFailure.permissions
        case 4: throw UpdateFailure.incompatible
        default: throw UpdateFailure.installation
        }
    }

    private func run(_ executable: URL, _ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
}

@MainActor
final class SwitchlyUpdater: ObservableObject {
    @Published private(set) var state: UpdateState
    @Published private(set) var showFeedback = false
    private let preferences: UserDefaults
    private let canInstall: () -> Bool
    private let mirror: () -> UpdateMirror?
    private var release: GitHubUpdate?
    private var schedule: Task<Void, Never>?
    private var feedback: Task<Void, Never>?

    init(preferences: UserDefaults, mirror: @escaping () -> UpdateMirror? = { nil }, canInstall: @escaping () -> Bool) {
        self.mirror = mirror
        self.preferences = preferences
        self.canInstall = canInstall
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        state = UpdateState(currentVersion: version ?? "")
    }

    func scheduleChecks() {
        schedule?.cancel()
        guard WorkspaceSettingsPreferences(defaults: preferences).automaticallyCheckUpdates else { return }
        schedule = Task { [weak self] in
            while self != nil && !Task.isCancelled {
                let previousCheck = self?.state.lastChecked
                await self?.check(automatic: true)
                let hours = self?.state.lastChecked == previousCheck ? 1 : 12
                try? await Task.sleep(for: .seconds(hours * 3600))
            }
        }
    }

    func check() {
        Task { await check(automatic: false) }
    }

    private func check(automatic: Bool) async {
        guard !state.checking, !state.installing else { return }
        state.checking = true
        state.message = "正在检查更新…"
        showFeedback = !automatic
        feedback?.cancel()
        defer { state.checking = false }
        do {
            try await refreshRelease()
        } catch {
            state.message = Task.isCancelled ? nil : UpdateFailure.release.localizedDescription
        }
        if !automatic { finishFeedback() }
    }

    private func refreshRelease() async throws {
        let latest = try await GitHubUpdate.latest(currentVersion: state.currentVersion, mirror: mirror())
        try Task.checkCancellation()
        release = latest
        state.availableVersion = latest?.version
        state.lastChecked = .now
        state.message = latest == nil ? "已是最新版本" : nil
    }

    func install() {
        guard !state.checking, !state.installing, release != nil else { return }
        guard canInstall() else {
            state.message = "请等待当前操作完成"
            finishFeedback()
            return
        }
        let app = Bundle.main.bundleURL
        guard app.standardizedFileURL.path == "/Applications/Switchly.app" else {
            state.message = UpdateFailure.location.localizedDescription
            finishFeedback()
            return
        }
        feedback?.cancel()
        showFeedback = true
        state.installing = true
        let installer = app.appendingPathComponent("Contents/Helpers/InstallUpdate")
        Task {
            do {
                if let last = state.lastChecked, last.timeIntervalSinceNow < -300 {
                    state.message = "正在核对最新版…"
                    try await refreshRelease()
                }
                guard let selected = release else {
                    state.installing = false
                    finishFeedback()
                    return
                }
                try await selected.downloadAndStage(installer: installer, mirror: mirror()) { message, progress in
                    if self.state.message != message { self.state.message = message }
                    self.state.download = progress
                }
                state.message = "正在重启…"
                state.installing = false
                NSApp.terminate(nil)
            } catch {
                state.download = nil
                state.installing = false
                let failure = error as? UpdateFailure ?? (error is URLError ? .download : .installation)
                state.message = failure.localizedDescription
                finishFeedback()
            }
        }
    }

    private func finishFeedback() {
        feedback?.cancel()
        showFeedback = state.message != nil
        feedback = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            self?.showFeedback = false
        }
    }
}

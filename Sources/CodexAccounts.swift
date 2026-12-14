import Darwin
import Foundation

struct CodexQuotaWindow: Codable, Equatable, Sendable {
    let remainingPercent: Int
    let minutes: Int?
    let resetsAt: Date?
}

/// Only the available count and the expiry instants are needed for recommendations.
/// A backend can return just a count, or a capped list of details.
struct CodexResetCredits: Codable, Equatable, Sendable {
    let undatedCount: Int
    let expirations: [Date]

    init?(summary: Any?) {
        guard let summary = summary as? [String: Any],
              let number = summary["availableCount"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let count = Int(exactly: number), count >= 0 else { return nil }
        guard let rows = summary["credits"] as? [Any] else {
            guard summary["credits"] == nil || summary["credits"] is NSNull else { return nil }
            undatedCount = count
            expirations = []
            return
        }
        var undated = rows.isEmpty ? 0 : max(0, count - rows.count)
        var dated: [Date] = []
        var seen: Set<String> = []
        for item in rows {
            guard let row = item as? [String: Any], row["status"] as? String == "available",
                  row["resetType"] as? String == "codexRateLimits",
                  let id = row["id"] as? String, !id.isEmpty, seen.insert(id).inserted,
                  undated + dated.count < count else { continue }
            if let timestamp = row["expiresAt"] as? NSNumber, CFGetTypeID(timestamp) != CFBooleanGetTypeID(),
               let seconds = Int64(exactly: timestamp) {
                dated.append(Date(timeIntervalSince1970: TimeInterval(seconds)))
            } else if row["expiresAt"] == nil || row["expiresAt"] is NSNull {
                undated += 1
            }
        }
        undatedCount = undated
        expirations = dated.sorted()
    }

    func count(at now: Date) -> Int {
        undatedCount + expirations.filter { $0 > now }.count
    }

    func nextExpiry(after now: Date) -> Date? {
        expirations.first { $0 > now }
    }
}

struct CodexAccountSnapshot: Codable, Equatable, Sendable {
    var requiresReauthorization: Bool = false
    var hasActiveLogin: Bool { signedIn && !requiresReauthorization }
    let email: String?
    var plan: String?
    let primary: CodexQuotaWindow?
    let secondary: CodexQuotaWindow?
    let fetchedAt: Date
    let signedIn: Bool
    let ordinaryUsageAllowed: Bool?
    let quotaError: String?
    var accountID: String? = nil
    var userID: String? = nil
    var avatarURL: URL? = nil
    // nil on older clients and on an unattributable or failed metadata read.
    var avatarVerified: Bool? = nil
    // The end of the paid period recorded at sign-in. This field says nothing about auto-renewal.
    var subscriptionActiveUntil: Date? = nil
    var subscriptionCheckedAt: Date? = nil
    var subscriptionIssuedAt: Date? = nil
    var resetCredits: CodexResetCredits? = nil
    var spendRestricted: Bool? = nil

    static func signedOut(at date: Date = Date()) -> Self {
        Self(email: nil, plan: nil, primary: nil, secondary: nil, fetchedAt: date, signedIn: false,
             ordinaryUsageAllowed: nil, quotaError: nil)
    }

    static func isUsableAvatarURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased(),
              url.absoluteString.utf8.count <= 4096 else { return false }
        // Account metadata can include a user-supplied URL. Fetch only from known image providers.
        let exact = ["chatgpt.com", "cdn.openai.com", "images.openai.com", "cdn.auth0.com",
                     "avatars.githubusercontent.com", "gravatar.com", "www.gravatar.com",
                     "secure.gravatar.com", "s.gravatar.com"]
        return exact.contains(host) || ["oaistatic.com", "oaiusercontent.com", "googleusercontent.com", "ggpht.com"]
            .contains { host == $0 || host.hasSuffix("." + $0) }
    }

    fileprivate func matchesPerson(user: String?, email candidate: String?) -> Bool {
        let localEmail = email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let otherEmail = candidate?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let userID, let user, userID != user { return false }
        if let localEmail, let otherEmail, localEmail != otherEmail { return false }
        return (user?.isEmpty == false && user == userID) ||
            (otherEmail?.isEmpty == false && otherEmail == localEmail)
    }
}

enum CodexAccountError: LocalizedError {
    case invalidSlot, unsafeDirectory, unavailable, invalidReply, timeout, stopped
    case unsafeLoginPage, loginFailed, notChatGPT, busy, unsupportedMethod, interrupted
    case rpc(Int), signInRequired, network, unsupportedFileSwitch

    var errorDescription: String? {
        switch self {
        case .unsupportedFileSwitch: return "此登录配置未提供可验证的普通文件型个人授权。可使用「添加账号」查询额度。"
        case .invalidSlot: return "账号标识无效，请重新选择。"
        case .unsafeDirectory: return "账号目录不可用。请检查Switchly 的账号文件夹权限。"
        case .unavailable: return "找不到可用的 Codex。请安装带有 Codex 的 ChatGPT 桌面客户端。"
        case .invalidReply: return "Codex 返回了无法识别的数据。请检查客户端版本。"
        case .timeout: return "等待 Codex 超时，请重试。"
        case .stopped: return "Codex 后端已退出，请重试。"
        case .unsafeLoginPage: return "Codex 没有返回可识别的官方登录页面。"
        case .loginFailed: return "官方登录未完成。可重新打开浏览器授权。"
        case .notChatGPT: return "此配置当前使用其他授权方式，请通过 ChatGPT 登录。"
        case .busy: return "账号授权正在进行，请等待完成或取消后重试。"
        case .unsupportedMethod: return "此操作超出账号查询范围。"
        case .interrupted: return "操作已取消。"
        case .rpc(-32603): return "Codex 服务暂时出错，请稍后刷新。"
        case .rpc(let code): return "Codex 未完成请求（\(code)）。"
        case .signInRequired: return "账号授权已失效，请重新登录。"
        case .network: return "暂时无法连接 Codex 服务，可稍后刷新。"
        }
    }
}

struct UsageIdentity: Hashable, Codable, Sendable {
    let userID: String?
    let accountID: String?
    let email: String?

    init(userID: String?, accountID: String?, email: String?) {
        func normalized(_ text: String?) -> String? {
            let value = text?.trimmingCharacters(in: .whitespacesAndNewlines)
            return value?.isEmpty == false ? value : nil
        }
        self.userID = normalized(userID)
        self.accountID = normalized(accountID)
        self.email = normalized(email)?.lowercased()
    }

    fileprivate init(response: [String: Any]) throws {
        guard let account = response["account"] as? [String: Any], account["type"] as? String == "chatgpt" else {
            throw CodexAccountError.signInRequired
        }
        self.init(userID: response["userId"] as? String,
                  accountID: (response["workspaceRouting"] as? [String: Any])?["chatgptAccountId"] as? String,
                  email: account["email"] as? String)
    }

    func matches(_ actual: Self) -> Bool {
        if let accountID, accountID != actual.accountID { return false }
        if let userID { return actual.userID == userID }
        return email != nil && email == actual.email
    }
}

struct CodexAccounts: Sendable {
    private let baseDirectory: URL
    private let executable: URL?
    private static let logins = LoginGate()

    init(baseDirectory: URL? = nil, executable: URL? = nil) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.baseDirectory = baseDirectory ?? support.appendingPathComponent("GPT20X/Profiles", isDirectory: true)
        self.executable = executable
    }

    func home(for slot: Int) throws -> URL {
        guard slot > 0 else { throw CodexAccountError.invalidSlot }
        try Self.ensureDirectory(baseDirectory)
        let directory = baseDirectory.appendingPathComponent(Self.folderName(slot), isDirectory: true)
        try configure(directory)
        return directory
    }

    fileprivate static func folderName(_ id: Int) -> String { id < 10 ? "0" + String(id) : String(id) }

    private static func ensureDirectory(_ path: URL) throws {
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var metadata = stat()
        guard lstat(path.path, &metadata) == 0, (metadata.st_mode & S_IFMT) == S_IFDIR,
              metadata.st_uid == getuid(), chmod(path.path, 0o700) == 0 else {
            throw CodexAccountError.unsafeDirectory
        }
    }

    private func configure(_ directory: URL) throws {
        try Self.ensureDirectory(directory)
        let config = directory.appendingPathComponent("config.toml")
        let contents = Data("cli_auth_credentials_store = \"file\"\n".utf8)
        let descriptor = open(config.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        if descriptor >= 0 {
            let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try file.write(contentsOf: contents)
            try file.close()
        } else {
            var metadata = stat()
            guard errno == EEXIST, lstat(config.path, &metadata) == 0,
                  (metadata.st_mode & S_IFMT) == S_IFREG, metadata.st_uid == getuid() else {
                throw CodexAccountError.unsafeDirectory
            }
        }
    }

    func hasProfile(for slot: Int) -> Bool {
        guard slot > 0 else { return false }
        let directory = baseDirectory.appendingPathComponent(Self.folderName(slot), isDirectory: true)
        var folder = stat(), config = stat()
        return lstat(directory.path, &folder) == 0 && (folder.st_mode & S_IFMT) == S_IFDIR &&
            folder.st_uid == getuid() && lstat(directory.appendingPathComponent("config.toml").path, &config) == 0 &&
            (config.st_mode & S_IFMT) == S_IFREG && config.st_uid == getuid()
    }

    func profileIDs() -> Set<Int> {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: baseDirectory.path)) ?? []
        return Set(entries.compactMap { name in
            guard let id = Int(name), id > 0, Self.folderName(id) == name, hasProfile(for: id) else { return nil }
            return id
        })
    }

    func removeSavedProfile(_ id: Int, preserving originalHome: URL?) throws {
        guard id > 0 else { throw CodexAccountError.invalidSlot }
        let profile = baseDirectory.appendingPathComponent(Self.folderName(id), isDirectory: true)
        var info = stat()
        if lstat(profile.path, &info) != 0, errno == ENOENT { return }
        let original = originalHome ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        let location = profile.resolvingSymlinksInPath().standardizedFileURL.path
        let active = original.resolvingSymlinksInPath().standardizedFileURL.path
        guard lstat(baseDirectory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(),
              location != active, !active.hasPrefix(location + "/"), hasProfile(for: id) else {
            throw CodexAccountError.unsafeDirectory
        }
        try FileManager.default.removeItem(at: profile)
    }

    func accountUsagePayload(home: URL, expected: UsageIdentity) async throws -> (UsageIdentity, Data) {
        try await withSession(home: home) { session in
            func identity() throws -> UsageIdentity {
                try UsageIdentity(response: session.request("account/read", ["refreshToken": false]))
            }
            guard session.confirmedHome else { throw CodexAccountError.unsafeDirectory }
            let before = try identity()
            guard expected.matches(before) else { throw CodexAccountError.invalidReply }
            let usage = try session.request("account/usage/read", [:], timeout: 15)
            let after = try identity()
            guard before == after else { throw CodexAccountError.invalidReply }
            return (before, try JSONSerialization.data(withJSONObject: usage))
        }
    }

    func read(slot: Int) async throws -> CodexAccountSnapshot {
        let directory = try home(for: slot)
        return try await withSession(home: directory) { session in try Self.snapshot(using: session) }
    }

    /// Query the default local Codex identity using the official process.
    func readOriginal(home override: URL? = nil) async throws -> CodexAccountSnapshot {
        let probe = try await probeOriginal(home: override, needsDetails: { _ in true })
        return probe.details ?? probe.identity
    }

    func probeOriginal(home override: URL?, needsDetails: @escaping @Sendable (CodexAccountSnapshot) -> Bool) async throws
            -> (identity: CodexAccountSnapshot, details: CodexAccountSnapshot?) {
        let home = override ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
        do {
            guard try home.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                throw CodexAccountError.unsafeDirectory
            }
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            let signedOut = CodexAccountSnapshot.signedOut()
            return (signedOut, needsDetails(signedOut) ? signedOut : nil)
        }
        return try await withSession(home: home) { session in
            let identity = try Self.originalIdentity(using: session, requireExplicitLogout: false)
            guard needsDetails(identity) else { return (identity, nil) }
            return (identity, try Self.details(for: identity, using: session))
        }
    }

    func login(slot: Int, openURL: @escaping @Sendable (URL) -> Void) async throws -> CodexAccountSnapshot {
        let directory = try home(for: slot)
        return try await login(in: directory, openURL: openURL)
    }

    func authorizeProfile(linkDidExpire: @escaping @Sendable () -> Void = {},
                          openURL: @escaping @Sendable (URL) -> Void) async throws -> PendingCodexProfile {
        try Self.ensureDirectory(baseDirectory)
        let temporary = baseDirectory.appendingPathComponent(".oauth-" + UUID().uuidString, isDirectory: true)
        guard mkdir(temporary.path, 0o700) == 0 else { throw CodexAccountError.unsafeDirectory }
        let staged = try StagedDirectory(temporary)
        do {
            try configure(temporary)
            let snapshot = try await login(in: temporary, linkDidExpire: linkDidExpire, openURL: openURL)
            try Task.checkCancellation()
            guard staged.owns(temporary) else { throw CodexAccountError.unsafeDirectory }
            return PendingCodexProfile(staged: staged, snapshot: snapshot)
        } catch {
            staged.discard()
            throw error
        }
    }

    /// Create a fresh file-backed home for an opaque copy of an already verified local login.
    func stageLocalProfile(_ fill: @Sendable (URL) async throws -> CodexAccountSnapshot) async throws -> PendingCodexProfile {
        try Self.ensureDirectory(baseDirectory)
        let directory = baseDirectory.appendingPathComponent(".local-" + UUID().uuidString, isDirectory: true)
        guard mkdir(directory.path, 0o700) == 0 else { throw CodexAccountError.unsafeDirectory }
        let staged = try StagedDirectory(directory)
        do {
            try configure(directory)
            let snapshot = try await fill(directory)
            try Task.checkCancellation()
            guard staged.owns(directory) else { throw CodexAccountError.unsafeDirectory }
            return PendingCodexProfile(staged: staged, snapshot: snapshot)
        } catch {
            staged.discard()
            throw error
        }
    }

    /// Resolve the storage policy and the account using the same initialized backend.
    /// Identity-only checks skip quota/network and avatar reads during the file transaction.
    enum FileRead { case identity, switchSource, verifyLogin }

    func fileStoreAccount(home: URL, purpose: FileRead) async throws -> CodexAccountSnapshot {
        try await withSession(home: home) { session in
            guard session.confirmedHome else { throw CodexAccountError.unsafeDirectory }
            let result = try session.request("config/read", ["includeLayers":true])
            let requirements = try session.request("configRequirements/read", [:])
            guard let config = result["config"] as? [String: Any],
                  let layers = result["layers"] as? [[String: Any]],
                  requirements["requirements"] is NSNull,
                  config["cli_auth_credentials_store"] as? String == "file",
                  config["forced_chatgpt_workspace_id"] as? String == nil,
                  config["forced_login_method"] as? String == nil,
                  (config["model_provider"] as? String ?? "openai") == "openai",
                  layers.allSatisfy({ layer in
                      guard let name = layer["name"] as? [String:Any], let type = name["type"] as? String else { return false }
                      return ["user", "system", "project", "sessionFlags"].contains(type)
                  })
            else { throw CodexAccountError.unsupportedFileSwitch }
            if purpose == .switchSource { return try Self.originalIdentity(using: session, requireExplicitLogout: true) }
            return try Self.snapshot(using: session, includeUsage: purpose == .verifyLogin)
        }
    }

    private func login(in directory: URL, linkDidExpire: @escaping @Sendable () -> Void = {},
                       openURL: @escaping @Sendable (URL) -> Void) async throws -> CodexAccountSnapshot {
        guard Self.logins.acquire() else { throw CodexAccountError.busy }
        defer { Self.logins.release() }
        return try await withSession(home: directory) { session in
            let login = try session.request("account/login/start", ["type": "chatgpt"])
            guard let value = login["authUrl"] as? String, let url = URL(string: value),
                  let loginID = login["loginId"] as? String, !loginID.isEmpty,
                  url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
                  url.port == nil || url.port == 443,
                  let host = url.host?.lowercased(),
                  ["auth.openai.com", "auth0.openai.com", "chatgpt.com", "auth.chatgpt.com"].contains(host) else {
                throw CodexAccountError.unsafeLoginPage
            }
            openURL(url)
            let result = try {
                defer { linkDidExpire() }
                return try session.waitForLogin(id: loginID)
            }()
            guard result else { throw CodexAccountError.loginFailed }
            let snapshot = try Self.snapshot(using: session)
            guard snapshot.signedIn else { throw CodexAccountError.loginFailed }
            return snapshot
        }
    }

    /// The background observer requests identity metadata without a quota fetch.
    func request(method: String, params: [String: Any], home: URL) async throws -> sending [String: Any] {
        guard method == "account/read" else {
            throw CodexAccountError.unsupportedMethod
        }
        let input = try JSONSerialization.data(withJSONObject: params)
        let output = try await withSession(home: home) { session in
            let parameters = try Self.object(input)
            let response = try session.request(method, parameters)
            return try JSONSerialization.data(withJSONObject: response)
        }
        return try Self.object(output)
    }

    private static func object(_ bytes: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
            throw CodexAccountError.invalidReply
        }
        return object
    }

    private static func snapshot(using session: OfficialSession, includeUsage: Bool = true) throws -> CodexAccountSnapshot {
        let identity = try readIdentity(using: session, requireExplicitLogout: !includeUsage)
        return includeUsage ? try details(for: identity, using: session) : identity
    }

    private static func originalIdentity(using session: OfficialSession, requireExplicitLogout: Bool) throws -> CodexAccountSnapshot {
        do {
            return try readIdentity(using: session, requireExplicitLogout: requireExplicitLogout)
        } catch CodexAccountError.signInRequired {
            var expired = CodexAccountSnapshot.signedOut()
            expired.requiresReauthorization = true
            return expired
        }
    }

    private static func readIdentity(using session: OfficialSession, requireExplicitLogout: Bool = false) throws -> CodexAccountSnapshot {
        let observed = Date()
        let response = try session.request("account/read", ["refreshToken": false])
        guard let account = response["account"] as? [String: Any] else {
            guard response["account"] is NSNull, !requireExplicitLogout || response["requiresOpenaiAuth"] as? Bool == true else {
                throw CodexAccountError.invalidReply
            }
            return .signedOut(at: observed)
        }
        guard let kind = account["type"] as? String else { throw CodexAccountError.invalidReply }
        guard kind == "chatgpt" else { throw CodexAccountError.notChatGPT }
        return CodexAccountSnapshot(email: account["email"] as? String, plan: Self.knownPlan(account["planType"]),
                                    primary: nil, secondary: nil, fetchedAt: observed, signedIn: true, ordinaryUsageAllowed: nil,
                                    quotaError: nil, accountID: (response["workspaceRouting"] as? [String: Any])?["chatgptAccountId"] as? String,
                                    userID: response["userId"] as? String)
    }

    private static func details(for identity: CodexAccountSnapshot, using session: OfficialSession) throws -> CodexAccountSnapshot {
        guard identity.signedIn else { return identity }
        let email = identity.email, plan = identity.plan, userID = identity.userID, accountID = identity.accountID
        let observed = identity.fetchedAt
        var snapshot: CodexAccountSnapshot
        do {
            let response = try session.request("account/rateLimits/read", [:])
            let buckets = response["rateLimitsByLimitId"] as? [String: [String: Any]]
            guard let quota = buckets?["codex"] ?? response["rateLimits"] as? [String: Any] else {
                throw CodexAccountError.invalidReply
            }
            let primary = Self.quotaWindow(quota["primary"])
            let secondary = Self.quotaWindow(quota["secondary"])
            let allowed = response["ordinaryUsageAllowed"] as? Bool
            if let accountID, let returnedID = response["accountId"] as? String, returnedID != accountID {
                throw CodexAccountError.invalidReply
            }
            // A usage bucket can have a different plan from the member's subscription.
            snapshot = CodexAccountSnapshot(email: email, plan: plan ?? Self.knownPlan(quota["planType"]), primary: primary, secondary: secondary,
                                        fetchedAt: observed, signedIn: true, ordinaryUsageAllowed: allowed,
                                        quotaError: (primary == nil && secondary == nil && allowed == nil) ? "服务未提供额度窗口。" : nil,
                                        accountID: accountID ?? response["accountId"] as? String, userID: userID)
            snapshot.resetCredits = CodexResetCredits(summary: response["rateLimitResetCredits"])
            let reached = quota["rateLimitReachedType"] as? String
            snapshot.spendRestricted = quota["spendControlReached"] as? Bool == true ||
                (reached != nil && reached != "rate_limit_reached")
        } catch CodexAccountError.interrupted {
            throw CodexAccountError.interrupted
        } catch {
            // account/read identified this person. A rejected quota read only
            // makes the allowance unknown, including for accounts needing reauthorization.
            snapshot = CodexAccountSnapshot(email: email, plan: plan, primary: nil, secondary: nil,
                                        fetchedAt: observed, signedIn: true, ordinaryUsageAllowed: nil,
                                        quotaError: error.localizedDescription, accountID: accountID, userID: userID)
            if case CodexAccountError.signInRequired = error { snapshot.requiresReauthorization = true }
        }
        try session.addPersonalAvatar(to: &snapshot)
        session.addLocalProfileMetadata(to: &snapshot)
        return snapshot
    }

    fileprivate static func knownPlan(_ value: Any?) -> String? {
        guard let plan = value as? String, !plan.isEmpty, plan.lowercased() != "unknown" else { return nil }
        return plan
    }

    private static func quotaWindow(_ value: Any?) -> CodexQuotaWindow? {
        guard let window = value as? [String: Any], let used = window["usedPercent"] as? NSNumber,
              CFGetTypeID(used) != CFBooleanGetTypeID(),
              used.doubleValue.isFinite, used.doubleValue >= 0 else { return nil }
        let remaining = Int(max(0, min(100, 100 - used.doubleValue)).rounded(.down))
        let minutes = window["windowDurationMins"] as? Int
        let reset = (window["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        return CodexQuotaWindow(remainingPercent: remaining, minutes: minutes, resetsAt: reset)
    }

    private func withSession<Value: Sendable>(home: URL, operation: @escaping @Sendable (OfficialSession) throws -> Value) async throws -> Value {
        let binary = try locateExecutable()
        let cancellation = CancellationFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        try cancellation.check()
                        let session = try OfficialSession(executable: binary, home: home, cancellation: cancellation)
                        let result: Value
                        do {
                            defer { session.close() }
                            try session.initialize()
                            result = try operation(session)
                        }
                        try cancellation.check()
                        continuation.resume(returning: result)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: { cancellation.cancel() }
    }

    func locateExecutable() throws -> URL {
        let bundlePaths = ["/Applications/ChatGPT.app", NSHomeDirectory() + "/Applications/ChatGPT.app",
                           "/Applications/Codex.app", NSHomeDirectory() + "/Applications/Codex.app"]
        let relative = ["Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
                        "Contents/Resources/codex-cli/bin/codex", "Contents/Resources/codex"]
        let candidates = executable.map { [$0] } ?? bundlePaths.flatMap { bundle in
            relative.map { URL(fileURLWithPath: bundle).appendingPathComponent($0) }
        }
        guard let result = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) })
        else { throw CodexAccountError.unavailable }
        return result
    }
}

/// Keep cleanup and rollback scoped to the directory this particular authorization created.
fileprivate struct StagedDirectory: Sendable {
    let url: URL
    private let device: dev_t
    private let inode: ino_t

    init(_ url: URL) throws {
        var entry = stat()
        guard lstat(url.path, &entry) == 0, entry.st_uid == getuid(),
              entry.st_mode & S_IFMT == S_IFDIR else { throw CodexAccountError.unsafeDirectory }
        self.url = url
        device = entry.st_dev
        inode = entry.st_ino
    }

    func owns(_ location: URL) -> Bool {
        var entry = stat()
        return lstat(location.path, &entry) == 0 && entry.st_dev == device && entry.st_ino == inode &&
            entry.st_mode & S_IFMT == S_IFDIR && entry.st_uid == getuid()
    }

    func discard() {
        if owns(url) { try? FileManager.default.removeItem(at: url) }
    }
}

/// The official app-server has exited before returning this handle. Only the complete,
/// isolated directory is renamed. Credential files never pass through this application.
final class PendingCodexProfile: Sendable {
    let snapshot: CodexAccountSnapshot
    private let staged: StagedDirectory

    fileprivate init(staged: StagedDirectory, snapshot: CodexAccountSnapshot) {
        self.staged = staged
        self.snapshot = snapshot
    }

    deinit { discard() }

    func discard() { staged.discard() }
    func validate() throws {
        guard staged.owns(staged.url) else { throw CodexAccountError.unsafeDirectory }
    }

    func commit(reserving ids: Set<Int> = []) throws -> Int {
        let directory = staged.url
        try validate()
        let parent = directory.deletingLastPathComponent()
        var id = 1
        while true {
            if !ids.contains(id) {
                let dest = parent.appendingPathComponent(CodexAccounts.folderName(id), isDirectory: true)
                if renamex_np(directory.path, dest.path, UInt32(RENAME_EXCL)) == 0 { return id }
                guard errno == EEXIST || errno == ENOTEMPTY else { throw CodexAccountError.unsafeDirectory }
            }
            id += 1
        }
    }

    func rollBackCommit(_ id: Int) {
        let directory = staged.url
        let published = directory.deletingLastPathComponent().appendingPathComponent(CodexAccounts.folderName(id))
        guard staged.owns(published) else { return }
        // If rollback fails the numbered directory is still discoverable on next launch.
        _ = renamex_np(published.path, directory.path, UInt32(RENAME_EXCL))
    }
}

private final class LoginGate: @unchecked Sendable {
    private let lock = NSLock()
    private var active = false
    func acquire() -> Bool { lock.withLock { if active { return false }; active = true; return true } }
    func release() { lock.withLock { active = false } }
}

private final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    func cancel() { lock.withLock { cancelled = true } }
    func check() throws {
        if lock.withLock({ cancelled }) { throw CodexAccountError.interrupted }
    }
}

/// Read only presentation metadata from the same local profile the app-server identified.
/// Credentials and claims from this reader are never used to authenticate or choose an account.
private struct LocalIdentityFile: Decodable {
    private struct Tokens: Decodable {
        let id_token: String
        let account_id: String?
    }
    private let auth_mode: String?
    private let tokens: Tokens

    static func read(in home: URL) -> Self? {
        let directory = open(home.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { return nil }
        defer { Darwin.close(directory) }
        var folder = stat()
        guard fstat(directory, &folder) == 0, folder.st_uid == getuid(),
              folder.st_mode & 0o022 == 0 else { return nil }
        let descriptor = openat(directory, "auth.json", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var entry = stat()
        let limit = 512 * 1024
        guard fstat(descriptor, &entry) == 0, entry.st_mode & S_IFMT == S_IFREG,
              entry.st_uid == getuid(), entry.st_nlink == 1, entry.st_mode & 0o022 == 0,
              entry.st_size > 0, entry.st_size <= limit,
              let bytes = try? handle.read(upToCount: limit + 1), bytes.count <= limit
        else { return nil }
        return try? JSONDecoder().decode(Self.self, from: bytes)
    }

    func apply(to snapshot: inout CodexAccountSnapshot) {
        guard auth_mode == nil || auth_mode == "chatgpt",
              let workspace = snapshot.accountID, !workspace.isEmpty,
              tokens.account_id == nil || tokens.account_id == workspace else { return }
        let parts = tokens.id_token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty }) else { return }
        var encoded = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        encoded.append(String(repeating: "=", count: (4 - encoded.utf8.count % 4) % 4))
        guard let bytes = Data(base64Encoded: encoded),
              let claims = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any],
              let issuer = claims["iss"] as? String,
              ["https://auth.openai.com", "https://auth.openai.com/", "https://auth0.openai.com",
               "https://auth0.openai.com/"].contains(issuer),
              let auth = claims["https://api.openai.com/auth"] as? [String: Any],
              auth["chatgpt_account_id"] as? String == workspace else { return }
        let profile = claims["https://api.openai.com/profile"] as? [String: Any]
        let user = (auth["chatgpt_user_id"] ?? auth["user_id"]) as? String
        let email = (claims["email"] ?? profile?["email"]) as? String
        guard snapshot.matchesPerson(user: user, email: email) else { return }
        if snapshot.avatarURL == nil, let address = (claims["picture"] ?? profile?["picture"]) as? String,
           let url = URL(string: address), CodexAccountSnapshot.isUsableAvatarURL(url) {
            snapshot.avatarURL = url
            snapshot.avatarVerified = true
        }
        let claimPlan = CodexAccounts.knownPlan(auth["chatgpt_plan_type"])
        if snapshot.plan == nil { snapshot.plan = claimPlan }
        guard snapshot.plan?.lowercased() != "free",
              claimPlan == nil || claimPlan?.lowercased() == snapshot.plan?.lowercased() else { return }
        if let until = Self.claimDate(auth["chatgpt_subscription_active_until"]) {
            snapshot.subscriptionActiveUntil = until
            snapshot.subscriptionCheckedAt = Self.claimDate(auth["chatgpt_subscription_last_checked"])
            // When the service omits last_checked, issuance orders local copies, not billing checks.
            snapshot.subscriptionIssuedAt = Self.claimDate(claims["iat"])
        }
    }

    private static func claimDate(_ value: Any?) -> Date? {
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
           (0...253_402_300_799).contains(number.doubleValue) {
            return Date(timeIntervalSince1970: number.doubleValue)
        }
        guard let text = value as? String else { return nil }
        let format = ISO8601DateFormatter()
        if let date = format.date(from: text) { return date }
        format.formatOptions.insert(.withFractionalSeconds)
        return format.date(from: text)
    }
}

/// One owner runs the stdio protocol on its worker queue; no auth response or stderr is logged.
private final class OfficialSession {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let cancellation: CancellationFlag
    private var inbound = Data()
    private var nextID = 0
    private var loginNotices: [[String: Any]] = []
    private let directory: URL
    private(set) var confirmedHome = false

    init(executable: URL, home: URL, cancellation: CancellationFlag) throws {
        self.cancellation = cancellation
        self.directory = home
        process.executableURL = executable
        process.arguments = ["app-server", "--listen", "stdio://"]
        process.currentDirectoryURL = home
        let allowed = Set(["HOME", "PATH", "LANG", "LC_ALL", "TMPDIR", "USER", "LOGNAME", "SHELL",
                           "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY", "SSL_CERT_FILE", "SSL_CERT_DIR"])
        var environment = ProcessInfo.processInfo.environment.filter { allowed.contains($0.key.uppercased()) }
        environment["CODEX_HOME"] = home.path
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
    }

    func initialize() throws {
        let info = ["name": "gpt20x", "title": "Switchly", "version": "1.0"]
        let response: [String: Any]
        do {
            response = try request("initialize", ["clientInfo": info, "capabilities": ["experimentalApi": true]])
        } catch CodexAccountError.rpc(let code) where code == -32602 || code == -32600 {
            response = try request("initialize", ["clientInfo": info, "capabilities": [:]])
            experimental = false
        }
        if let reported = response["codexHome"] as? String {
            guard URL(fileURLWithPath: reported).resolvingSymlinksInPath().standardizedFileURL.path
                    == directory.resolvingSymlinksInPath().standardizedFileURL.path
            else { throw CodexAccountError.unsafeDirectory }
            confirmedHome = true
        }
        try write(["method": "initialized"])
    }

    private var experimental = true

    func addLocalProfileMetadata(to snapshot: inout CodexAccountSnapshot) {
        guard confirmedHome else { return }
        LocalIdentityFile.read(in: directory)?.apply(to: &snapshot)
    }

    func addPersonalAvatar(to snapshot: inout CodexAccountSnapshot) throws {
        guard experimental, let workspace = snapshot.accountID, !workspace.isEmpty else { return }
        let response: [String: Any]
        do {
            response = try request("accountSession/list", ["refreshWorkspaceMetadata": false], timeout: 3)
        } catch CodexAccountError.interrupted { throw CodexAccountError.interrupted }
        catch { return } // An older backend or missing profile metadata must not affect quota.
        guard let activeID = response["activeSessionId"] as? String, !activeID.isEmpty,
              let sessions = response["sessions"] as? [[String: Any]] else { return }
        let active = sessions.filter { $0["sessionId"] as? String == activeID }
        guard active.count == 1, let entry = active.first, entry["isActive"] as? Bool == true,
              entry["selectedWorkspaceAccountId"] as? String == workspace,
              snapshot.matchesPerson(user: entry["userId"] as? String, email: entry["email"] as? String) else { return }
        // Only the top-level session image describes the person. Nested images belong to workspaces.
        snapshot.avatarVerified = true
        if let value = entry["imageUrl"] as? String, let url = URL(string: value),
           CodexAccountSnapshot.isUsableAvatarURL(url) { snapshot.avatarURL = url }
    }

    func close() {
        try? input.fileHandleForWriting.close()
        try? output.fileHandleForReading.close()
        let until = ProcessInfo.processInfo.systemUptime + 0.4
        while process.isRunning && ProcessInfo.processInfo.systemUptime < until {
            Thread.sleep(forTimeInterval: 0.012)
        }
        if process.isRunning { _ = kill(process.processIdentifier, SIGTERM) }
        let grace = ProcessInfo.processInfo.systemUptime + 0.5
        while process.isRunning && ProcessInfo.processInfo.systemUptime < grace {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
    }

    func request(_ method: String, _ params: [String: Any], timeout: TimeInterval = 25) throws -> [String: Any] {
        do {
            return try sendRequest(method, params, timeout: timeout)
        } catch CodexAccountError.rpc(-32603) where method == "account/read" || method == "account/rateLimits/read" {
            Thread.sleep(forTimeInterval: 0.2)
            return try sendRequest(method, params, timeout: timeout)
        }
    }

    private func sendRequest(_ method: String, _ params: [String: Any], timeout: TimeInterval) throws -> [String: Any] {
        try cancellation.check()
        nextID += 1
        try write(["id": nextID, "method": method, "params": params])
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while true {
            let message = try receive(by: deadline)
            if message["id"] as? Int == nextID, message["method"] == nil {
                if let error = message["error"] as? [String: Any] { throw rpcError(error) }
                guard let response = message["result"] as? [String: Any] else { throw CodexAccountError.invalidReply }
                return response
            }
            try consumeAuxiliary(message)
        }
    }

    func waitForLogin(id: String) throws -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + 300
        while true {
            if let index = loginNotices.firstIndex(where: { $0["loginId"] as? String == id }) {
                return loginNotices.remove(at: index)["success"] as? Bool == true
            }
            try consumeAuxiliary(receive(by: deadline))
        }
    }

    private func consumeAuxiliary(_ message: [String: Any]) throws {
        if message["method"] as? String == "account/login/completed", let params = message["params"] as? [String: Any] {
            guard loginNotices.count < 64 else { throw CodexAccountError.invalidReply }
            loginNotices.append(params)
        } else if let id = message["id"], message["method"] != nil {
            try write(["id": id, "error": ["code": -32601, "message": "Method not supported by Switchly"]])
        }
    }

    private func rpcError(_ payload: [String: Any]) -> CodexAccountError {
        let code = payload["code"] as? Int ?? -1
        let message = (payload["message"] as? String ?? "").lowercased()
        if code == 401 || ["401 unauthorized", "expired token", "refresh token has expired", "login required",
                           "unauthenticated", "token_revoked", "refresh_token_reused", "refresh_token_expired",
                           "invalid_grant"].contains(where: message.contains) {
            return .signInRequired
        }
        if ["network", "failed to send", "error sending request", "timed out"].contains(where: message.contains) {
            return .network
        }
        return .rpc(code)
    }

    private func write(_ message: [String: Any]) throws {
        var bytes = try JSONSerialization.data(withJSONObject: message)
        bytes.append(10)
        do { try input.fileHandleForWriting.write(contentsOf: bytes) }
        catch { throw CodexAccountError.stopped }
    }

    private func receive(by deadline: TimeInterval) throws -> [String: Any] {
        let descriptor = output.fileHandleForReading.fileDescriptor
        while true {
            try cancellation.check()
            if let end = inbound.firstIndex(of: 10) {
                let line = inbound[..<end]
                inbound.removeSubrange(...end)
                guard !line.isEmpty else { continue }
                guard let message = try JSONSerialization.jsonObject(with: line) as? [String: Any]
                else { throw CodexAccountError.invalidReply }
                return message
            }
            guard inbound.count <= 32 * 1024 * 1024 else { throw CodexAccountError.invalidReply }
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw CodexAccountError.timeout }
            var pending = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let result = poll(&pending, 1, 200)
            if result < 0 {
                if errno == EINTR { continue }
                throw CodexAccountError.stopped
            }
            if result == 0 { continue }
            var bytes = [UInt8](repeating: 0, count: 16 * 1024)
            let count = Darwin.read(descriptor, &bytes, bytes.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw CodexAccountError.stopped }
            inbound.append(bytes, count: count)
        }
    }
}

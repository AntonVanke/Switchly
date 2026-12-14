import CryptoKit
import Darwin
import Foundation

enum LocalSwitchError: LocalizedError {
    case unsafeFile, mismatchedLogin, loginChanged, changedFile, failedUndo, recovery(URL)
    var errorDescription: String? {
        switch self {
        case .unsafeFile: return "无法安全访问本机登录文件。请核对文件是否由当前用户拥有且仅本人可读写。"
        case .mismatchedLogin: return "核对到的账号与预期不符，切换已停止。请在 Mac 核对账号和工作区。"
        case .loginChanged: return "切换期间 ChatGPT 登录状态发生变化，请重新选择账号。"
        case .changedFile: return "登录文件在操作期间发生变化。请核对当前登录后重试。"
        case .failedUndo: return "切换期间登录文件被其他程序修改，请核对备份。"
        case .recovery(let url): return "上一次切换的备份仍在 " + url.path + "。请先核对并处理备份后再切换。"
        }
    }
}

/// Access via directory descriptors so file operations cannot follow a replaced path.
/// macOS uses root-owned aliases for /tmp and /var, including its temporaryDirectory.
private final class LoginDirectory: Sendable {
    let url: URL
    let handle: FileHandle
    var fd: Int32 { handle.fileDescriptor }
    private let device: dev_t
    private let inode: ino_t

    init(_ url: URL) throws {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              url.path.hasPrefix("/") else { throw LocalSwitchError.unsafeFile }
        var parts = url.path.split(separator: "/").map(String.init)
        guard !parts.isEmpty, !parts.contains(".."), !parts.contains(".") else { throw LocalSwitchError.unsafeFile }
        if let first = parts.first, ["tmp", "var"].contains(first) { parts.insert("private", at: 0) }
        let options = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW
        var dir = open("/", options)
        guard dir >= 0 else { throw LocalSwitchError.unsafeFile }
        do {
            for part in parts {
                let child = openat(dir, part, options)
                guard child >= 0 else { throw LocalSwitchError.unsafeFile }
                close(dir)
                dir = child
                var s = stat()
                guard fstat(dir, &s) == 0, s.st_uid == getuid() || s.st_uid == 0 else { throw LocalSwitchError.unsafeFile }
            }
            var s = stat()
            guard fstat(dir, &s) == 0, s.st_uid == getuid(), s.st_mode & 0o022 == 0 else { throw LocalSwitchError.unsafeFile }
            self.url = url
            self.device = s.st_dev
            self.inode = s.st_ino
            self.handle = FileHandle(fileDescriptor: dir, closeOnDealloc: true)
        } catch {
            close(dir)
            throw error
        }
    }

    func checkLocation() throws {
        let live = try LoginDirectory(url)
        guard live.device == device, live.inode == inode else { throw LocalSwitchError.changedFile }
    }

    func checkInputs(requireAuth: Bool) throws {
        try checkLocation()
        if try requireAuth || hasAuth() {
            _ = try regular("auth.json")
        }
        var config = stat()
        if fstatat(fd, "config.toml", &config, AT_SYMLINK_NOFOLLOW) == 0 {
            guard config.st_mode & S_IFMT == S_IFREG, config.st_uid == getuid(),
                  config.st_mode & 0o022 == 0 else { throw LocalSwitchError.unsafeFile }
        } else if errno != ENOENT { throw LocalSwitchError.unsafeFile }
    }

    func hasAuth() throws -> Bool {
        var info = stat()
        if fstatat(fd, "auth.json", &info, AT_SYMLINK_NOFOLLOW) == 0 { return true }
        guard errno == ENOENT else { throw LocalSwitchError.unsafeFile }
        return false
    }

    func removeAuth(expected: SHA256.Digest) throws {
        try checkLocation()
        guard try digest("auth.json") == expected else { throw LocalSwitchError.changedFile }
        let temp = ".gpt20x-undo-" + UUID().uuidString
        guard renameatx_np(fd, "auth.json", fd, temp, UInt32(RENAME_EXCL)) == 0 else {
            throw LocalSwitchError.changedFile
        }
        guard (try? digest(temp)) == expected else {
            _ = renameatx_np(fd, temp, fd, "auth.json", UInt32(RENAME_EXCL))
            throw LocalSwitchError.changedFile
        }
        guard unlinkat(fd, temp, 0) == 0 else { throw LocalSwitchError.unsafeFile }
        _ = fsync(fd)
    }

    func regular(_ name: String) throws -> FileHandle {
        let file = openat(fd, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard file >= 0 else { throw LocalSwitchError.unsafeFile }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var s = stat()
        guard fstat(file, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_uid == getuid(),
              s.st_nlink == 1, s.st_mode & 0o077 == 0, s.st_size > 0, s.st_size <= 8 * 1024 * 1024 else {
            throw LocalSwitchError.unsafeFile
        }
        return handle
    }

    func digest(_ name: String) throws -> SHA256.Digest {
        let h = try regular(name)
        var hash = SHA256()
        var length = 0
        while let data = try h.read(upToCount: 32768), !data.isEmpty {
            length += data.count
            guard length <= 8 * 1024 * 1024 else { throw LocalSwitchError.changedFile }
            hash.update(data: data)
        }
        return hash.finalize()
    }

    /// fcopyfile copies opaque bytes. Mode, ACLs, xattrs and flags do not follow the copy.
    @discardableResult
    func copy(_ source: String, into dest: LoginDirectory, as name: String) throws -> SHA256.Digest {
        try checkLocation()
        try dest.checkLocation()
        let original = try regular(source)
        let output = openat(dest.fd, name, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard output >= 0 else { throw LocalSwitchError.unsafeFile }
        defer { close(output) }
        do {
            guard fcopyfile(original.fileDescriptor, output, nil, copyfile_flags_t(COPYFILE_DATA)) == 0,
                  fchmod(output, 0o600) == 0, fsync(output) == 0 else { throw LocalSwitchError.unsafeFile }
            let hash = try dest.digest(name)
            guard try digest(source) == hash else { throw LocalSwitchError.changedFile }
            return hash
        } catch {
            _ = unlinkat(dest.fd, name, 0)
            throw error
        }
    }

    /// Publish only over the expected file. RENAME_SWAP leaves the exact former inode
    /// available for checking and undo, including if it changed after the initial comparison.
    func replaceAuth(expected: SHA256.Digest?, from source: LoginDirectory, name: String,
                     wanted: SHA256.Digest) throws {
        try checkLocation()
        let temp = ".gpt20x-switch-" + UUID().uuidString
        let hash = try source.copy(name, into: self, as: temp)
        var removeTemp = true
        defer { if removeTemp { _ = unlinkat(fd, temp, 0) } }
        guard hash == wanted else { throw LocalSwitchError.changedFile }
        guard let expected else {
            guard renameatx_np(fd, temp, fd, "auth.json", UInt32(RENAME_EXCL)) == 0 else { throw LocalSwitchError.changedFile }
            _ = fsync(fd)
            return
        }
        guard try digest("auth.json") == expected else { throw LocalSwitchError.changedFile }
        let flags = UInt32(RENAME_SWAP)
        guard renameatx_np(fd, temp, fd, "auth.json", flags) == 0 else { throw LocalSwitchError.changedFile }
        do {
            guard try digest(temp) == expected else { throw LocalSwitchError.changedFile }
        } catch {
            // Never discard a concurrent writer's displaced file or undo over a newer edit.
            removeTemp = false
            if (try? digest("auth.json")) == wanted,
               renameatx_np(fd, temp, fd, "auth.json", flags) == 0 {
                removeTemp = true
                throw error
            }
            throw LocalSwitchError.failedUndo
        }
        _ = fsync(fd)
    }
}

private func checkedIdentity(_ live: CodexAccountSnapshot, expected: AccountRecord) throws {
    func clean(_ text: String?) -> String? {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }
    guard live.hasActiveLogin else { throw CodexAccountError.signInRequired }
    guard let account = clean(expected.accountID), clean(live.accountID) == account else {
        throw LocalSwitchError.mismatchedLogin
    }
    if let id = clean(expected.userID) {
        guard clean(live.userID) == id else { throw LocalSwitchError.mismatchedLogin }
    } else {
        guard let email = clean(expected.email)?.lowercased(), email == clean(live.email)?.lowercased() else {
            throw LocalSwitchError.mismatchedLogin
        }
    }
}

private func defaultHome(_ home: URL?) -> URL {
    home ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
}

protocol SwitchAccountStore: Sendable {
    func hasProfile(for slot: Int) -> Bool
    func home(for slot: Int) throws -> URL
    func fileStoreAccount(home: URL, purpose: CodexAccounts.FileRead) async throws -> CodexAccountSnapshot
}

private extension SwitchAccountStore {
    /// Quota requests may refresh rotating tokens. Read only the stable account metadata
    /// while comparing, backing up, or publishing a file.
    func fileIdentity(_ directory: LoginDirectory, purpose: CodexAccounts.FileRead = .identity) async throws -> CodexAccountSnapshot {
        try directory.checkLocation()
        let identity = try await fileStoreAccount(home: directory.url, purpose: purpose)
        try directory.checkLocation()
        return identity
    }
}

extension CodexAccounts: SwitchAccountStore {
    func captureOriginalProfile(home: URL?, expected: CodexAccountSnapshot) async throws -> PendingCodexProfile {
        guard expected.hasActiveLogin else { throw CodexAccountError.signInRequired }
        let original = try LoginDirectory(defaultHome(home))
        try original.checkInputs(requireAuth: true)
        // Check the effective backend even if a stale auth.json exists next to a keyring login.
        let record = AccountRecord(snapshot: expected)
        let live = try await fileIdentity(original)
        try checkedIdentity(live, expected: record)
        return try await stageLocalProfile { directory in
            let stage = try LoginDirectory(directory)
            let hash = try original.copy("auth.json", into: stage, as: "auth.json")
            let captured = try await self.fileIdentity(stage)
            try checkedIdentity(captured, expected: record)
            guard try original.digest("auth.json") == hash else { throw LocalSwitchError.changedFile }
            return expected
        }
    }

    func refreshSavedProfile(_ id: Int, fromOriginal home: URL?, expected: CodexAccountSnapshot) async throws {
        guard hasProfile(for: id), expected.hasActiveLogin else { throw CodexAccountError.signInRequired }
        let original = try LoginDirectory(defaultHome(home))
        let saved = try LoginDirectory(try self.home(for: id))
        try original.checkInputs(requireAuth: true)
        try saved.checkInputs(requireAuth: true)
        let who = AccountRecord(snapshot: expected)
        let before = try saved.digest("auth.json")
        let source = try original.digest("auth.json")
        async let originalIdentity = fileIdentity(original)
        async let savedIdentity = fileIdentity(saved)
        try checkedIdentity(try await originalIdentity, expected: who)
        try checkedIdentity(try await savedIdentity, expected: who)
        // Identity lookups can refresh credentials; retry with a fresh observation if either changed.
        guard try saved.digest("auth.json") == before, try original.digest("auth.json") == source else {
            throw LocalSwitchError.changedFile
        }
        if source != before {
            try saved.replaceAuth(expected: before, from: original, name: "auth.json", wanted: source)
        }
    }
}

@MainActor
final class LocalAccountSwitch {
    private let accounts: any SwitchAccountStore
    private let original: LoginDirectory
    private let targetHome: LoginDirectory
    private let backup: LoginDirectory
    private let previous: CodexAccountSnapshot
    private let target: AccountRecord
    private let before: SHA256.Digest?
    private let after: SHA256.Digest
    private var activated = false
    private var preserveBackup = false

    private init(accounts: any SwitchAccountStore, original: LoginDirectory, targetHome: LoginDirectory,
                 backup: LoginDirectory, previous: CodexAccountSnapshot, target: AccountRecord,
                 before: SHA256.Digest?, after: SHA256.Digest) {
        self.accounts = accounts
        self.original = original
        self.targetHome = targetHome
        self.backup = backup
        self.previous = previous
        self.target = target
        self.before = before
        self.after = after
    }

    static func prepare(accounts: any SwitchAccountStore, originalHome: URL?, targetProfile: Int, target: AccountRecord,
                        expectedOriginal: CodexAccountSnapshot, backupDirectory: URL) async throws -> LocalAccountSwitch {
        guard accounts.hasProfile(for: targetProfile) else { throw CodexAccountError.signInRequired }
        let original = try LoginDirectory(defaultHome(originalHome))
        let profile = try LoginDirectory(try accounts.home(for: targetProfile))
        try original.checkInputs(requireAuth: expectedOriginal.hasActiveLogin)
        guard try profile.hasAuth() else { throw CodexAccountError.signInRequired }
        try profile.checkInputs(requireAuth: true)
        // A signed-out client can leave a file. Preserve its exact bytes for rollback
        // without treating it as an authorized profile.
        let originalDigest = try original.hasAuth() ? original.digest("auth.json") : nil
        let targetDigest = try profile.digest("auth.json")
        async let originalIdentity = accounts.fileIdentity(original, purpose: .switchSource)
        async let targetIdentity = accounts.fileIdentity(profile)
        try verifySource(try await originalIdentity, expected: expectedOriginal)
        try checkedIdentity(try await targetIdentity, expected: target)
        try Task.checkCancellation()
        let base = try LoginDirectory(backupDirectory.deletingLastPathComponent())
        let name = backupDirectory.lastPathComponent
        guard name != ".", name != "..", !name.isEmpty else { throw LocalSwitchError.unsafeFile }
        guard mkdirat(base.fd, name, 0o700) == 0 else {
            if errno == EEXIST { throw LocalSwitchError.recovery(backupDirectory) }
            throw LocalSwitchError.unsafeFile
        }
        let backup = try LoginDirectory(backupDirectory)
        do {
            let old = originalDigest == nil ? nil : try original.copy("auth.json", into: backup, as: "original-auth.json")
            let new = try profile.copy("auth.json", into: backup, as: "target-auth.json")
            guard old == originalDigest, new == targetDigest else { throw LocalSwitchError.changedFile }
            _ = fsync(backup.fd)
            _ = fsync(base.fd)
            try Task.checkCancellation()
            return LocalAccountSwitch(accounts: accounts, original: original, targetHome: profile, backup: backup,
                                      previous: expectedOriginal, target: target, before: old, after: new)
        } catch {
            cleanup(backup)
            throw error
        }
    }

    private static func verifySource(_ snapshot: CodexAccountSnapshot, expected: CodexAccountSnapshot) throws {
        if !snapshot.signedIn {
            guard !expected.hasActiveLogin else { throw LocalSwitchError.loginChanged }
            return
        }
        guard expected.signedIn else { throw LocalSwitchError.loginChanged }
        let previous = AccountRecord(snapshot: expected)
        if expected.requiresReauthorization && expected.accountID == nil {
            // A rejected quota lookup may have omitted the workspace ID.
            guard previous.matches(snapshot) else { throw LocalSwitchError.mismatchedLogin }
            return
        }
        try checkedIdentity(snapshot, expected: previous)
    }

    func activate() async throws {
        try original.checkInputs(requireAuth: before != nil)
        try targetHome.checkInputs(requireAuth: true)
        async let originalIdentity = accounts.fileIdentity(original, purpose: .switchSource)
        async let targetIdentity = accounts.fileIdentity(targetHome)
        try Self.verifySource(try await originalIdentity, expected: previous)
        try checkedIdentity(try await targetIdentity, expected: target)
        try Task.checkCancellation()
        guard try targetHome.digest("auth.json") == after else { throw LocalSwitchError.changedFile }
        do {
            try original.replaceAuth(expected: before, from: backup, name: "target-auth.json", wanted: after)
            activated = true
        } catch LocalSwitchError.failedUndo {
            preserveBackup = true
            throw LocalSwitchError.recovery(backup.url)
        }
    }

    @discardableResult
    func verify(includeUsage: Bool = true) async throws -> CodexAccountSnapshot {
        try original.checkInputs(requireAuth: true)
        let snapshot = try await accounts.fileStoreAccount(home: original.url, purpose: includeUsage ? .verifyLogin : .identity)
        try original.checkLocation()
        try checkedIdentity(snapshot, expected: target)
        return snapshot
    }

    func rollback() async throws {
        guard !preserveBackup else { throw LocalSwitchError.recovery(backup.url) }
        guard activated else { return }
        preserveBackup = true
        if let before {
            try original.replaceAuth(expected: after, from: backup, name: "original-auth.json", wanted: before)
        } else {
            try original.removeAuth(expected: after)
        }
        try Self.verifySource(try await accounts.fileIdentity(original, purpose: .switchSource), expected: previous)
        guard try original.hasAuth() == (before != nil) else { throw LocalSwitchError.changedFile }
        activated = false
        preserveBackup = false
    }

    func finish() { if !preserveBackup { Self.cleanup(backup) } }

    private static func cleanup(_ directory: LoginDirectory) {
        guard (try? directory.checkLocation()) != nil else { return }
        for name in ["original-auth.json", "target-auth.json"] { _ = unlinkat(directory.fd, name, 0) }
        _ = rmdir(directory.url.path)
    }
}

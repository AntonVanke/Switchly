import AppKit
import Darwin
import Security

/// prepare() only stages the login. The default login can be changed by activate()
/// and rollback() only while the desktop process is absent.
@MainActor
struct DesktopActivationTransaction {
    enum Verification { case beforeLaunch, afterLaunch }
    let activate: () async throws -> Void
    let verify: (Verification) async throws -> Void
    let rollback: () async throws -> Void
    let finish: () async -> Void

    init(activate: @escaping @MainActor () async throws -> Void,
         verify: @escaping @MainActor (Verification) async throws -> Void,
         rollback: @escaping @MainActor () async throws -> Void,
         finish: @escaping @MainActor () async -> Void = {}) {
        self.activate = activate
        self.verify = verify
        self.rollback = rollback
        self.finish = finish
    }
}

struct DesktopSwitchResult {
    let wasRunning: Bool
    let bundle: URL
    let process: DesktopProcess
}

struct DesktopProcess: Equatable {
    let pid: pid_t
    let launched: Date

    static func current(pid: pid_t) throws -> Self? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let count = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        if count == 0, errno == ESRCH { return nil }
        guard count == size else { throw DesktopSwitchError.processChanged }
        guard info.pbi_status != SZOMB else { return nil }
        let started = TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000
        return Self(pid: pid, launched: Date(timeIntervalSince1970: started))
    }

    func hasExecutable(at expected: URL) -> Bool {
        var bytes = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = bytes.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
        guard length > 0 else { return false }
        let path = String(decoding: bytes.prefix(Int(length)).prefix(while: { $0 != 0 }), as: UTF8.self)
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL ==
            expected.resolvingSymlinksInPath().standardizedFileURL
    }

    @MainActor
    func waitForExit(timeout: Duration = .seconds(90), revealAfter: Duration = .seconds(3),
                     reveal: () -> Void) async throws {
        let start = ContinuousClock.now
        var revealed = false
        while try Self.current(pid: pid) == self {
            let elapsed = start.duration(to: .now)
            guard elapsed < timeout else { throw DesktopSwitchError.quitTimeout }
            if !revealed, elapsed >= revealAfter {
                revealed = true
                reveal()
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}

@MainActor
protocol DesktopSwitchLifecycle {
    func application() throws -> URL
    func running(at bundle: URL) throws -> DesktopProcess?
    func quit(_ process: DesktopProcess, at bundle: URL) async throws
    func launch(at bundle: URL) async throws -> DesktopProcess
}

enum DesktopSwitchError: LocalizedError {
    case busy, missing, invalidApplication, conflictingInstance, customProfile, declined, quitTimeout
    case launchFailure, processChanged, taskChanged, unknownActivity, recovery(String)

    var errorDescription: String? {
        switch self {
        case .busy: return "另一次切换正在进行。"
        case .missing: return "找不到包含 Codex 的 ChatGPT 桌面客户端。"
        case .invalidApplication: return "无法验证 ChatGPT 应用的 OpenAI 签名。"
        case .conflictingInstance: return "检测到多个 ChatGPT 实例或另一份客户端，请先关闭额外实例。"
        case .customProfile: return "当前客户端使用独立配置，或无法确认它使用默认本地配置。"
        case .declined: return "ChatGPT 未接受正常退出请求。"
        case .quitTimeout: return "ChatGPT 仍在运行。请在 ChatGPT 中按 ⌘Q 退出后重试。"
        case .launchFailure: return "ChatGPT 未能正常启动。"
        case .taskChanged: return "原任务或前台会话已变更，已取消等待。"
        case .unknownActivity: return "无法确认当前任务是否已结束。"
        case .processChanged: return "ChatGPT 进程在切换期间发生变化，操作已停止。"
        case .recovery(let detail): return detail
        }
    }
}

@MainActor
final class DesktopAccountSwitch {
    private let lifecycle: any DesktopSwitchLifecycle
    private var busy = false

    init(lifecycle: any DesktopSwitchLifecycle = MacDesktopSwitchLifecycle()) {
        self.lifecycle = lifecycle
    }

    func desktopState() throws -> (URL, DesktopProcess?) {
        let bundle = try lifecycle.application()
        return (bundle, try lifecycle.running(at: bundle))
    }

    func isRunning(_ process: DesktopProcess, at bundle: URL) throws -> Bool {
        try lifecycle.running(at: bundle) == process
    }

    func perform(onProgress: (String) -> Void = { _ in },
                 beforeQuit: (DesktopProcess?) async throws -> Void = { _ in },
                 prepare: () async throws -> DesktopActivationTransaction) async throws -> DesktopSwitchResult {
        guard !busy else { throw DesktopSwitchError.busy }
        busy = true
        defer { busy = false }
        try Task.checkCancellation()
        let bundle = try lifecycle.application()
        let original = try lifecycle.running(at: bundle)
        onProgress("正在准备切换…")
        let transaction = try await prepare()
        var quitRequested = false
        var activationAttempted = false
        var opened: DesktopProcess?
        do {
            try Task.checkCancellation()
            guard try lifecycle.running(at: bundle) == original else { throw DesktopSwitchError.processChanged }
            try await beforeQuit(original)
            try Task.checkCancellation()
            guard try lifecycle.running(at: bundle) == original else { throw DesktopSwitchError.processChanged }
            if let original {
                // Once a normal quit has been requested, allow its result to settle even if
                // the caller cancels. Recovery will reopen the original app when appropriate.
                quitRequested = true
                onProgress("正在等待 ChatGPT 退出…")
                try await Task { @MainActor in try await lifecycle.quit(original, at: bundle) }.value
            }
            try requireClosed(bundle)
            try Task.checkCancellation()
            activationAttempted = true
            onProgress("正在切换本机登录…")
            try await transaction.activate()
            try requireClosed(bundle)
            try await transaction.verify(.beforeLaunch)
            try Task.checkCancellation()
            try requireClosed(bundle)
            onProgress("正在重新打开 ChatGPT…")
            let process = try await Task { @MainActor in try await lifecycle.launch(at: bundle) }.value
            opened = process
            guard try lifecycle.running(at: bundle) == process else { throw DesktopSwitchError.processChanged }
            onProgress("正在核对重开后的登录…")
            try await transaction.verify(.afterLaunch)
            try Task.checkCancellation()
            guard try lifecycle.running(at: bundle) == process else { throw DesktopSwitchError.processChanged }
            await transaction.finish()
            return DesktopSwitchResult(wasRunning: original != nil, bundle: bundle, process: process)
        } catch {
            let cause = error
            onProgress("正在检查切换恢复状态…")
            try await Task { @MainActor in
                try await recover(transaction, bundle: bundle, reopenOriginal: quitRequested, opened: opened,
                                  activationAttempted: activationAttempted, cause: cause)
            }.value
            throw cause
        }
    }

    private func requireClosed(_ bundle: URL) throws {
        guard try lifecycle.running(at: bundle) == nil else { throw DesktopSwitchError.processChanged }
    }

    private func recover(_ transaction: DesktopActivationTransaction, bundle: URL, reopenOriginal: Bool,
                         opened: DesktopProcess?, activationAttempted: Bool, cause: Error) async throws {
        if activationAttempted {
            do {
                if let live = try lifecycle.running(at: bundle) {
                    // Only stop the instance we know we launched. A coincidentally opened
                    // or replaced process may have a task of its own or be writing credentials.
                    guard live == opened else { throw DesktopSwitchError.processChanged }
                    try await lifecycle.quit(live, at: bundle)
                }
                try requireClosed(bundle)
                try await transaction.rollback()
            } catch {
                throw DesktopSwitchError.recovery("切换失败。恢复副本已保留。"
                    + "原始错误：" + cause.localizedDescription + " 恢复未完成：" + error.localizedDescription)
            }
        }
        await transaction.finish()
        if reopenOriginal, try lifecycle.running(at: bundle) == nil {
            do { _ = try await lifecycle.launch(at: bundle) }
            catch {
                throw DesktopSwitchError.recovery("已保留原登录。ChatGPT 未能重新打开，请手动打开。"
                    + cause.localizedDescription)
            }
        }
    }
}

@MainActor
struct MacDesktopSwitchLifecycle: DesktopSwitchLifecycle {
    private static let identifier = "com.openai.codex"

    private func validate(_ bundleURL: URL) throws {
        guard let bundle = Bundle(url: bundleURL),
              bundle.bundleIdentifier == Self.identifier,
              FileManager.default.isExecutableFile(atPath: bundleURL
                .appendingPathComponent("Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex").path)
                || FileManager.default.isExecutableFile(atPath: bundleURL
                    .appendingPathComponent("Contents/Resources/codex-cli/bin/codex").path)
                || FileManager.default.isExecutableFile(atPath: bundleURL
                    .appendingPathComponent("Contents/Resources/codex").path)
        else { throw DesktopSwitchError.invalidApplication }
        let requirement = "anchor apple generic and identifier \"com.openai.codex\" and certificate leaf[subject.OU] = \"2DC432GLL2\""
        var code: SecStaticCode?
        var predicate: SecRequirement?
        guard SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &predicate) == errSecSuccess, let predicate,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: UInt32(kSecCSDoNotValidateResources)), predicate) == errSecSuccess
        else { throw DesktopSwitchError.invalidApplication }
    }

    private func instances() throws -> [(app: NSRunningApplication, process: DesktopProcess)] {
        try NSRunningApplication.runningApplications(withBundleIdentifier: Self.identifier).compactMap { app in
            guard let process = try registeredProcess(app) else { return nil }
            return (app, process)
        }
    }

    private func registeredProcess(_ app: NSRunningApplication) throws -> DesktopProcess? {
        let pid = app.processIdentifier
        guard let process = try DesktopProcess.current(pid: pid) else { return nil }
        guard app.bundleIdentifier == Self.identifier, let bundle = app.bundleURL,
              let executable = Bundle(url: bundle)?.executableURL,
              process.hasExecutable(at: executable) else {
            if try DesktopProcess.current(pid: pid) == nil { return nil }
            throw DesktopSwitchError.processChanged
        }
        guard try DesktopProcess.current(pid: pid) == process else { throw DesktopSwitchError.processChanged }
        return process
    }

    func application() throws -> URL {
        let active = try instances()
        guard active.count <= 1 else { throw DesktopSwitchError.conflictingInstance }
        let candidates = [active.first?.app.bundleURL,
                          URL(fileURLWithPath: "/Applications/ChatGPT.app", isDirectory: true),
                          FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/ChatGPT.app"),
                          NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.identifier)]
        guard let url = candidates.compactMap({ $0 }).first(where: { FileManager.default.fileExists(atPath: $0.path) })
        else { throw DesktopSwitchError.missing }
        let bundle = url.resolvingSymlinksInPath().standardizedFileURL
        try validate(bundle)
        return bundle
    }

    func running(at bundle: URL) throws -> DesktopProcess? {
        let active = try instances()
        guard active.count <= 1 else { throw DesktopSwitchError.conflictingInstance }
        guard let (app, process) = active.first else { return nil }
        guard app.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path == bundle.path
        else { throw DesktopSwitchError.conflictingInstance }
        do { try Self.checkDefaultProfile(pid: process.pid) }
        catch {
            if try DesktopProcess.current(pid: process.pid) == nil { return nil }
            throw error
        }
        return process
    }

    func quit(_ process: DesktopProcess, at bundle: URL) async throws {
        guard try running(at: bundle) == process,
              let app = NSRunningApplication(processIdentifier: process.pid),
              app.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path == bundle.path,
              try registeredProcess(app) == process else { throw DesktopSwitchError.processChanged }
        if !app.terminate(), try DesktopProcess.current(pid: process.pid) == process { throw DesktopSwitchError.declined }
        try await process.waitForExit {
            guard !app.isActive, NSRunningApplication.current.isActive else { return }
            NSApp.yieldActivation(to: app)
            app.activate(from: .current, options: [.activateAllWindows])
        }
        guard try running(at: bundle) == nil else { throw DesktopSwitchError.processChanged }
    }

    func launch(at bundle: URL) async throws -> DesktopProcess {
        try validate(bundle)
        guard try running(at: bundle) == nil else { throw DesktopSwitchError.processChanged }
        let options = NSWorkspace.OpenConfiguration()
        options.activates = true
        options.createsNewApplicationInstance = false
        options.promptsUserIfNeeded = false
        let app = try await NSWorkspace.shared.openApplication(at: bundle, configuration: options)
        let deadline = ContinuousClock.now + .seconds(20)
        while !app.isFinishedLaunching && !app.isTerminated {
            guard ContinuousClock.now < deadline else { throw DesktopSwitchError.launchFailure }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard !app.isTerminated, app.isFinishedLaunching else { throw DesktopSwitchError.launchFailure }
        guard let process = try DesktopProcess.current(pid: app.processIdentifier) else { throw DesktopSwitchError.launchFailure }
        guard try running(at: bundle) == process else { throw DesktopSwitchError.processChanged }
        return process
    }

    // Read only process launch metadata. Decode only the two environment values that
    // determine the Codex home and desktop profile; never log any argv or environment.
    private static func checkDefaultProfile(pid: pid_t) throws {
        var query: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&query, u_int(query.count), nil, &size, nil, 0) == 0,
              size >= MemoryLayout<Int32>.size, size < 8 * 1024 * 1024 else { throw DesktopSwitchError.customProfile }
        var bytes = [UInt8](repeating: 0, count: size)
        let status = bytes.withUnsafeMutableBytes { buffer in
            sysctl(&query, u_int(query.count), buffer.baseAddress, &size, nil, 0)
        }
        guard status == 0, size >= MemoryLayout<Int32>.size else { throw DesktopSwitchError.customProfile }
        let count = bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard count > 0 && count < 65536 else { throw DesktopSwitchError.customProfile }
        let end = min(size, bytes.count)
        var i = MemoryLayout<Int32>.size
        func field() -> ArraySlice<UInt8> {
            let start = i
            while i < end && bytes[i] != 0 { i += 1 }
            let result = bytes[start..<i]
            if i < end { i += 1 }
            return result
        }
        _ = field() // executable path precedes argv[0]
        while i < end && bytes[i] == 0 { i += 1 }
        for _ in 0..<count {
            guard i < end else { throw DesktopSwitchError.customProfile }
            let argument = field()
            if argument.elementsEqual("--user-data-dir".utf8) || argument.starts(with: "--user-data-dir=".utf8) {
                throw DesktopSwitchError.customProfile
            }
        }
        let expectedHome = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
            .resolvingSymlinksInPath().standardizedFileURL.path
        while i < end {
            let variable = field()
            if variable.isEmpty { break }
            if variable.starts(with: "CODEX_ELECTRON_USER_DATA_PATH=".utf8),
               variable.count > "CODEX_ELECTRON_USER_DATA_PATH=".utf8.count { throw DesktopSwitchError.customProfile }
            let key = "CODEX_HOME=".utf8
            if variable.starts(with: key) {
                let value = String(decoding: variable.dropFirst(key.count), as: UTF8.self)
                guard !value.isEmpty, value.hasPrefix("/"),
                      URL(fileURLWithPath: value).resolvingSymlinksInPath().standardizedFileURL.path == expectedHome
                else { throw DesktopSwitchError.customProfile }
            }
        }
    }
}

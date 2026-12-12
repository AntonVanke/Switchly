import Foundation

private struct Failure: LocalizedError {
    let message: String
    init(_ message: String = "injected failure") { self.message = message }
    var errorDescription: String? { message }
}

@MainActor
private final class MockDesktop: DesktopSwitchLifecycle {
    let bundle = URL(fileURLWithPath: "/fixture/ChatGPT.app")
    var process: DesktopProcess?
    var nextPID: pid_t = 101
    var failDiscovery = false
    var rejectQuit = false
    var failLaunch = false
    var lateLaunch = false
    var events: [String] = []
    var onQuit: (() -> Void)?
    var onLaunch: (() -> Void)?

    init(running: Bool = true) {
        if running { process = DesktopProcess(pid: 100, launched: Date(timeIntervalSince1970: 1)) }
    }
    func application() throws -> URL {
        if failDiscovery { throw DesktopSwitchError.conflictingInstance }
        return bundle
    }
    func running(at bundle: URL) throws -> DesktopProcess? { process }
    func quit(_ target: DesktopProcess, at bundle: URL) async throws {
        guard target == process else { throw Failure("Attempt to close an unrelated process") }
        events.append("quit:\(target.pid)")
        if rejectQuit { throw DesktopSwitchError.quitTimeout }
        process = nil
        onQuit?()
    }
    func launch(at bundle: URL) async throws -> DesktopProcess {
        guard process == nil else { throw Failure("Attempt to open a second process") }
        events.append("launch")
        let pid = nextPID
        nextPID += 1
        let token = DesktopProcess(pid: pid, launched: Date(timeIntervalSince1970: Double(pid)))
        if failLaunch {
            failLaunch = false
            if lateLaunch { process = token }
            throw DesktopSwitchError.launchFailure
        }
        process = token
        onLaunch?()
        return token
    }
}

@MainActor
private final class Scenario {
    let desktop: MockDesktop
    let controller: DesktopAccountSwitch
    var active = "first"
    var failActivation = false
    var failVerify = 0
    var failRollback = false
    var verifies = 0
    var onPrepare: (() -> Void)?
    var onVerify: (() -> Void)?
    var onActivate: (() -> Void)?

    init(running: Bool = true) {
        self.desktop = MockDesktop(running: running)
        self.controller = DesktopAccountSwitch(lifecycle: desktop)
    }

    func run() async throws -> DesktopSwitchResult {
        try await controller.perform {
            self.desktop.events.append("prepare")
            self.onPrepare?()
            return DesktopActivationTransaction(activate: {
                guard self.desktop.process == nil else { throw Failure("Credential change with a running app") }
                self.desktop.events.append("activate")
                self.active = "second"
                self.onActivate?()
                if self.failActivation { throw Failure("Activation failed") }
            }, verify: { phase in
                guard phase == (self.desktop.process == nil ? .beforeLaunch : .afterLaunch) else {
                    throw Failure("The verification phase must match the application's lifecycle")
                }
                self.verifies += 1
                self.desktop.events.append("verify:\(self.verifies)")
                self.onVerify?()
                if self.failVerify == self.verifies { throw Failure("Verification failed") }
                guard self.active == "second" else { throw Failure("Incorrect account") }
            }, rollback: {
                guard self.desktop.process == nil else { throw Failure("Rollback with a running app") }
                self.desktop.events.append("rollback")
                if self.failRollback { throw Failure("Rollback failed") }
                self.active = "first"
            }, finish: {
                self.desktop.events.append("finish")
            })
        }
    }
}

@main
enum DesktopSwitchChecks {
    static func check(_ value: @autoclosure () -> Bool, _ message: String) throws {
        if !value() { throw Failure(message) }
    }

    @MainActor
    private static func fails(_ body: () async throws -> DesktopSwitchResult) async throws -> Error {
        do { _ = try await body() }
        catch { return error }
        throw Failure("Expected failure")
    }

    @MainActor
    private static func checkExitWait() async throws {
        let input = Pipe()
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/cat")
        child.standardInput = input
        child.standardOutput = FileHandle.nullDevice
        try child.run()
        defer {
            try? input.fileHandleForWriting.close()
            child.waitUntilExit()
        }
        guard let process = try DesktopProcess.current(pid: child.processIdentifier) else { throw Failure("Missing test process") }
        try check(process.hasExecutable(at: URL(fileURLWithPath: "/bin/cat")) &&
                  !process.hasExecutable(at: URL(fileURLWithPath: "/bin/sleep")),
                  "Match the live executable before sending quit to a registered PID")
        let otherLaunch = DesktopProcess(pid: process.pid, launched: process.launched.addingTimeInterval(-1))
        try await otherLaunch.waitForExit(timeout: .zero) { }
        do {
            try await process.waitForExit(timeout: .milliseconds(30)) { }
            throw Failure("A live process cannot count as exited")
        } catch DesktopSwitchError.quitTimeout {}
        var prompts = 0
        try await process.waitForExit(timeout: .seconds(5), revealAfter: .milliseconds(50)) {
            prompts += 1
            try? input.fileHandleForWriting.close()
        }
        let afterExit = try DesktopProcess.current(pid: process.pid)
        try check(prompts == 1 && afterExit != process, "Observe a delayed normal exit with the original PID and birth time")
        try await process.waitForExit(timeout: .zero) { prompts += 1 }
        try check(prompts == 1, "A process that already exited should not prompt again")
    }

    @MainActor
    static func main() async throws {
        try await checkExitWait()
        let success = Scenario()
        let result = try await success.run()
        try check(result.wasRunning && success.active == "second", "Switch and reopen")
        try check(success.desktop.events == ["prepare", "quit:100", "activate", "verify:1", "launch", "verify:2", "finish"],
                  "Ordered closed/open verifications")

        let closed = Scenario(running: false)
        let closedResult = try await closed.run()
        try check(!closedResult.wasRunning && closed.active == "second", "Launch when originally closed")
        try check(closed.desktop.events.first == "prepare" && !closed.desktop.events.contains("quit:100"), "No invented original")

        let multiple = Scenario()
        multiple.desktop.failDiscovery = true
        _ = try await fails { try await multiple.run() }
        try check(multiple.desktop.events.isEmpty, "Ambiguous installation should not stage credentials")

        let refusal = Scenario()
        refusal.desktop.rejectQuit = true
        _ = try await fails { try await refusal.run() }
        try check(refusal.desktop.events == ["prepare", "quit:100", "finish"] && refusal.active == "first",
                  "Waiting for manual quit confirmation never writes credentials")

        let changed = Scenario()
        changed.onPrepare = { changed.desktop.process = nil }
        _ = try await fails { try await changed.run() }
        try check(changed.desktop.events == ["prepare", "finish"], "Respect independent closure during preparation")

        let failure = Scenario()
        failure.failActivation = true
        _ = try await fails { try await failure.run() }
        try check(failure.active == "first" && failure.desktop.process != nil, "Partial activation must roll back")
        try check(failure.desktop.events.suffix(3) == ["rollback", "finish", "launch"], "Restore login before relaunch")

        let verification = Scenario()
        verification.failVerify = 1
        _ = try await fails { try await verification.run() }
        try check(verification.verifies == 1 && verification.active == "first", "Failed closed verification")

        let post = Scenario()
        post.failVerify = 2
        _ = try await fails { try await post.run() }
        try check(post.active == "first" && post.desktop.process?.pid == 102, "Restore original after post-launch verification")
        try check(post.desktop.events.suffix(4) == ["quit:101", "rollback", "finish", "launch"], "Quiesce new process before recovery")

        let launch = Scenario()
        launch.desktop.failLaunch = true
        _ = try await fails { try await launch.run() }
        try check(launch.active == "first" && launch.desktop.process != nil, "Recoverable launch failure")

        let late = Scenario()
        late.desktop.failLaunch = true
        late.desktop.lateLaunch = true
        let err = try await fails { try await late.run() }
        try check(late.active == "second" && !late.desktop.events.contains("finish") && !late.desktop.events.contains("rollback"),
                  "A launch error with an unattributed live process must keep recovery data")
        try check(err.localizedDescription.contains("恢复副本"), "Surface incomplete recovery")

        let failedRecovery = Scenario()
        failedRecovery.failActivation = true
        failedRecovery.failRollback = true
        _ = try await fails { try await failedRecovery.run() }
        try check(!failedRecovery.desktop.events.contains("finish") && failedRecovery.desktop.process == nil,
                  "Uncertain login must not restart; retain backup")

        let cancelled = Scenario()
        var task: Task<DesktopSwitchResult, Error>?
        cancelled.onActivate = { task?.cancel() }
        task = Task { try await cancelled.run() }
        let cancelledResult = await task!.result
        if case .success = cancelledResult { throw Failure("Cancelled switch reported success") }
        try check(cancelled.active == "first" && cancelled.desktop.process != nil, "Recovery must outlive cancelled parent task")

        if CommandLine.arguments.contains("--inspect-running-readonly") {
            let lifecycle = MacDesktopSwitchLifecycle()
            let bundle = try lifecycle.application()
            let running = try lifecycle.running(at: bundle)
            print("Read-only preflight passed. Official signed app running:", running != nil)
        }
        print("Desktop switch checks passed: normal quit, process identity, two-stage verification, recovery and cancellation.")
    }
}

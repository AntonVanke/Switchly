import AppKit
import Darwin
import Foundation
import Security

let fm = FileManager.default
let target = URL(fileURLWithPath: "/Applications/Switchly.app", isDirectory: true)
let legacy = URL(fileURLWithPath: "/Applications/GPT20X.app", isDirectory: true)
let identifier = "local.gpt20x.switcher"

enum InstallError: Error {
    case invalidBundle, watcherUnavailable
}

func run(_ url: URL, _ args: [String], watcher: Bool = false) throws {
    let process = Process()
    process.executableURL = url
    process.arguments = args
    if watcher {
        let ready = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = ready
        process.standardError = FileHandle.nullDevice
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        try process.run()
        guard try ready.fileHandleForReading.read(upToCount: 1) == Data([1]) else {
            throw InstallError.watcherUnavailable
        }
        return
    }
    try process.run()
    process.waitUntilExit()
    if process.terminationStatus != 0 {
        throw NSError(domain: url.lastPathComponent, code: Int(process.terminationStatus))
    }
}

func validateRelease(_ staged: URL, replacing current: URL, expectedVersion: String) throws {
    let executable = staged.appendingPathComponent("Contents/MacOS/Switchly")
    guard let bundle = Bundle(url: staged), bundle.bundleIdentifier == identifier,
          bundle.executableURL?.path == executable.path,
          executable.resolvingSymlinksInPath().path == executable.path,
          fm.isExecutableFile(atPath: executable.path),
          bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == expectedVersion,
          let installed = Bundle(url: current),
          let version = installed.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
          UpdateVersion.isNewer(expectedVersion, than: version) else { throw InstallError.invalidBundle }

    var oldCode: SecStaticCode?
    var info: CFDictionary?
    let signing = SecCSFlags(rawValue: UInt32(kSecCSSigningInformation))
    guard SecStaticCodeCreateWithPath(current as CFURL, [], &oldCode) == errSecSuccess, let oldCode,
          SecCodeCopySigningInformation(oldCode, signing, &info) == errSecSuccess,
          let values = info as? [String: Any],
          values[kSecCodeInfoIdentifier as String] as? String == identifier else { throw InstallError.invalidBundle }
    var rule = "identifier \"\(identifier)\""
    if let team = values[kSecCodeInfoTeamIdentifier as String] as? String {
        rule += " and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
    }
    var code: SecStaticCode?
    var requirement: SecRequirement?
    let flags = SecCSFlags(rawValue: UInt32(kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate))
    if values[kSecCodeInfoTeamIdentifier as String] == nil,
       let certs = values[kSecCodeInfoCertificates as String] as? [SecCertificate], !certs.isEmpty {
        guard SecCodeCopyDesignatedRequirement(oldCode, [], &requirement) == errSecSuccess else { throw InstallError.invalidBundle }
    } else {
        guard SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess else { throw InstallError.invalidBundle }
    }
    guard SecStaticCodeCreateWithPath(staged as CFURL, [], &code) == errSecSuccess, let code, let requirement,
          SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else { throw InstallError.invalidBundle }
}

func installedCopy(_ url: URL) -> Bool {
    url.path.hasPrefix(target.path + "/") || url.path.hasPrefix(legacy.path + "/") ||
        url.path.hasPrefix("/Applications/.gpt20x-update.")
}

func inode(_ url: URL) -> UInt64? {
    (try? fm.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber)?.uint64Value
}

func processStart(_ pid: pid_t) -> String? {
    guard pid > 0 else { return nil }
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_status != SZOMB else { return nil }
    return "\(info.pbi_start_tvsec).\(info.pbi_start_tvusec)"
}

func windowOpen() -> Bool {
    NSWorkspace.shared.runningApplications.contains(where: {
        guard let url = $0.executableURL, url.lastPathComponent == "AccountBrowser" else { return false }
        return installedCopy(url)
    })
}

func authorizationOpen(since launchDate: Date) -> Bool {
    let support = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/GPT20X")
    if fm.fileExists(atPath: support.appendingPathComponent("SwitchRecovery").path) { return true }
    let profiles = (try? fm.contentsOfDirectory(at: support.appendingPathComponent("Profiles"),
                                                includingPropertiesForKeys: [.creationDateKey])) ?? []
    return profiles.contains { profile in
        guard profile.lastPathComponent.hasPrefix(".oauth-") else { return false }
        let created = try? profile.resourceValues(forKeys: [.creationDateKey]).creationDate
        return created.map { $0 >= launchDate } ?? true
    }
}

// Serialize publishers and watchers on the same Applications directory, including during launch or rollback.
func withInstallLock<T>(in directory: URL, _ body: () throws -> T) throws -> T {
    let fd = Darwin.open(directory.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY)
    guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    defer { close(fd) }
    while flock(fd, LOCK_EX) != 0 {
        if errno != EINTR { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }
    return try body()
}

struct PendingUpdate {
    let stage: URL
    let target: URL
    let legacy: URL
    let oldTarget: UInt64?
    let oldLegacy: UInt64?
    var directory: URL { target.deletingLastPathComponent() }
    var staged: URL { stage.appendingPathComponent(target.lastPathComponent) }
    private var marker: URL { directory.appendingPathComponent(".switchly-pending-update") }

    func publish() throws {
        try Data(stage.lastPathComponent.utf8).write(to: marker, options: .atomic)
    }

    func isLatest() -> Bool {
        (try? Data(contentsOf: marker)) == Data(stage.lastPathComponent.utf8)
    }

    // Called with the installation lock. Only the watcher that owns the marker may consume it.
    func finishIfReady(_ ready: () -> Bool, launch: (URL) throws -> Void) throws -> Bool {
        guard isLatest() else { return true }
        guard inode(target) == oldTarget, inode(legacy) == oldLegacy else {
            try fm.removeItem(at: marker)
            return true
        }
        guard ready() else { return false }
        defer { try? fm.removeItem(at: marker) }

        let replacing = oldTarget != nil
        guard renamex_np(staged.path, target.path, UInt32(replacing ? RENAME_SWAP : RENAME_EXCL)) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        let backup = stage.appendingPathComponent("previous-name.app")
        var movedLegacy = false
        do {
            if oldLegacy != nil, Bundle(url: legacy)?.bundleIdentifier == identifier {
                try fm.moveItem(at: legacy, to: backup)
                movedLegacy = true
            }
            try launch(target)
        } catch {
            let result = replacing
                ? renamex_np(staged.path, target.path, UInt32(RENAME_SWAP))
                : renamex_np(target.path, staged.path, UInt32(RENAME_EXCL))
            guard result == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            if movedLegacy { try fm.moveItem(at: backup, to: legacy) }
            throw error
        }
        return true
    }

    func cleanStage(afterSuccess: Bool) {
        // If rollback was interrupted, the old installation can still be inside the staging directory.
        if !afterSuccess {
            if let oldTarget, inode(staged) == oldTarget { return }
            if let oldLegacy, inode(stage.appendingPathComponent("previous-name.app")) == oldLegacy { return }
        }
        try? fm.removeItem(at: stage)
    }
}

func installedApp() -> NSRunningApplication? {
    NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first {
        !$0.isTerminated && $0.executableURL.map(installedCopy) == true
    }
}

func activate(_ update: PendingUpdate, oldPID: pid_t, start: String, waitForExit: Bool) throws {
    var observedPID = oldPID
    var observedStart = start
    var askedToQuit = false
    var idle = 0
    var success = false
    defer { update.cleanStage(afterSuccess: success) }
    while true {
        let done = try withInstallLock(in: update.directory) {
            try update.finishIfReady({
                if waitForExit {
                    return processStart(oldPID) != start && installedApp() == nil && !windowOpen()
                }
                if let old = installedApp(), let boot = processStart(old.processIdentifier) {
                    if old.processIdentifier != observedPID || boot != observedStart {
                        observedPID = old.processIdentifier
                        observedStart = boot
                        askedToQuit = false
                        idle = 0
                    }
                    if windowOpen() || authorizationOpen(since: old.launchDate ?? .distantPast) { idle = 0 }
                    else { idle += 1 }
                    if idle >= 3, !askedToQuit { askedToQuit = true; _ = old.terminate() }
                    return false
                }
                return processStart(observedPID) != observedStart && !windowOpen()
            }, launch: { try run(URL(fileURLWithPath: "/usr/bin/open"), [$0.path]) })
        }
        if done { success = true; return }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 1))
    }
}

func install(_ source: URL, expectedVersion: String? = nil) throws {
    let directory = target.deletingLastPathComponent()
    try withInstallLock(in: directory) {
        let current = fm.fileExists(atPath: target.path) ? target : legacy
        guard Bundle(url: source)?.bundleIdentifier == identifier,
              Bundle(url: current)?.bundleIdentifier == identifier else {
            throw InstallError.invalidBundle
        }
        let stage = directory.appendingPathComponent(".gpt20x-update." + UUID().uuidString)
        let update = PendingUpdate(stage: stage, target: target, legacy: legacy,
                                   oldTarget: inode(target), oldLegacy: inode(legacy))
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var handedOff = false
        defer { if !handedOff { update.cleanStage(afterSuccess: false) } }
        try run(URL(fileURLWithPath: "/usr/bin/ditto"), [source.path, update.staged.path])
        if let expectedVersion {
            try validateRelease(update.staged, replacing: current, expectedVersion: expectedVersion)
        } else {
            try run(URL(fileURLWithPath: "/usr/bin/codesign"), ["--verify", "--deep", "--strict", update.staged.path])
        }
        let old = installedApp()
        if expectedVersion == nil && old == nil && !windowOpen() {
            try update.publish()
            _ = try update.finishIfReady({ installedApp() == nil && !windowOpen() }, launch: {
                try run(URL(fileURLWithPath: "/usr/bin/open"), [$0.path])
            })
            if !update.isLatest() {
                update.cleanStage(afterSuccess: true)
                handedOff = true
                print("已更新 " + target.path)
                return
            }
        }
        let watcher = stage.appendingPathComponent("finish")
        try fm.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[0]), to: watcher)
        let pid = expectedVersion == nil ? (old ?? installedApp())?.processIdentifier ?? 0 : getppid()
        let activation = expectedVersion == nil ? "--activate" : "--after-quit"
        let args = [activation, stage.path, update.oldTarget.map(String.init) ?? "-",
                    update.oldLegacy.map(String.init) ?? "-", String(pid), processStart(pid) ?? ""]
        try run(watcher, args, watcher: true)
        try update.publish()
        handedOff = true
        print("新版已准备，Switchly 退出后将自动更新。")
    }
}

#if INSTALL_UPDATE_CHECKS
try runInstallUpdateChecks()
#else
func main(_ args: [String]) throws {
    if args.count == 4, args[1] == "--update" {
        try install(URL(fileURLWithPath: args[2]), expectedVersion: args[3])
        return
    }
    if args.count == 2 {
        try install(URL(fileURLWithPath: args[1]))
        return
    }
    guard args.count == 7, ["--activate", "--after-quit"].contains(args[1]), let pid = pid_t(args[5]) else { exit(2) }
    let stage = URL(fileURLWithPath: args[2]).standardizedFileURL
    let prefix = ".gpt20x-update."
    guard stage.deletingLastPathComponent().path == target.deletingLastPathComponent().standardizedFileURL.path,
          stage.lastPathComponent.hasPrefix(prefix),
          UUID(uuidString: String(stage.lastPathComponent.dropFirst(prefix.count))) != nil,
          stage.resolvingSymlinksInPath().path == stage.path,
          URL(fileURLWithPath: args[0]).standardizedFileURL.path == stage.appendingPathComponent("finish").path
    else { exit(2) }
    // The publisher still holds the install lock until this process acknowledges the handoff.
    try FileHandle.standardOutput.write(contentsOf: Data([1]))
    // Foundation's Process requires a live stdout descriptor when it launches /usr/bin/open.
    _ = dup2(STDERR_FILENO, STDOUT_FILENO)
    try activate(PendingUpdate(stage: stage, target: target, legacy: legacy,
                               oldTarget: UInt64(args[3]), oldLegacy: UInt64(args[4])),
                 oldPID: pid, start: args[6], waitForExit: args[1] == "--after-quit")
}

do {
    try main(CommandLine.arguments)
} catch InstallError.invalidBundle {
    fputs("应用标识、版本或签名不匹配。\n", stderr)
    exit(4)
} catch {
    let failure = error as NSError
    fputs(failure.localizedDescription + "\n", stderr)
    if (failure.domain == NSCocoaErrorDomain && failure.code == NSFileWriteNoPermissionError)
        || (failure.domain == NSPOSIXErrorDomain && [EACCES, EPERM, EROFS].contains(Int32(failure.code))) {
        exit(3)
    }
    exit(1)
}
#endif

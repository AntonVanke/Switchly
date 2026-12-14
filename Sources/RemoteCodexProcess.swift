import AppKit
import Darwin

// Match an existing app-server descendant of the selected desktop, including the
// desktop helper parent used by ChatGPT. Never open an app or attach to its pipes.
struct DesktopOwner: Equatable {
    let desktop: pid_t
    let server: pid_t
    let started: UInt64

    private static func children(_ pid: pid_t) -> [pid_t] {
        var list = [pid_t](repeating: 0, count: 256)
        let count = list.withUnsafeMutableBytes { proc_listchildpids(pid, $0.baseAddress, Int32($0.count)) }
        return Array(list.prefix(max(0, Int(count))))
    }

    private static func serverProcess(_ pid: pid_t, root: String) -> Bool {
        var path = [UInt8](repeating: 0, count: 4096)
        let size = path.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
        guard size > 0 else { return false }
        let executable = String(decoding: path.prefix(Int(size)), as: UTF8.self)
        guard executable.hasPrefix(root + "/Contents/Resources/"), executable.hasSuffix("/codex") else { return false }
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var count = 0
        guard sysctl(&mib, 3, nil, &count, nil, 0) == 0, count > 4, count <= 2 << 20 else { return false }
        var bytes = [UInt8](repeating: 0, count: count)
        guard sysctl(&mib, 3, &bytes, &count, nil, 0) == 0 else { return false }
        let argc = bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard argc > 1, let end = bytes[4...].firstIndex(of: 0) else { return false }
        let args = bytes[end...].drop(while: { $0 == 0 }).prefix(count - end).split(separator: 0, omittingEmptySubsequences: false)
            .prefix(Int(argc))
        return args.contains { $0.elementsEqual("app-server".utf8) } && !args.contains { $0.elementsEqual("proxy".utf8) }
    }

    @MainActor static func current() -> DesktopOwner? {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex")
        guard apps.count == 1, let app = apps.first, let root = app.bundleURL?.path, !app.isTerminated else { return nil }
        let direct = children(app.processIdentifier)
        let servers = (direct + direct.flatMap(children)).filter { serverProcess($0, root: root) }
        guard servers.count == 1, let pid = servers.first else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_uid == getuid(), info.pbi_status != SZOMB else { return nil }
        return DesktopOwner(desktop: app.processIdentifier, server: pid,
                            started: info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec)
    }

    @MainActor func application() throws -> NSRunningApplication {
        guard self == Self.current(), let running = NSRunningApplication(processIdentifier: desktop),
              running.bundleIdentifier == "com.openai.codex" else { throw RemoteCodexError.disconnected }
        return running
    }
}

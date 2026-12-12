import Darwin
import Foundation

@MainActor
protocol AccountWebBrowsing {
    func open(profile: UUID, url: URL, title: String,
              onAvatar: @escaping @MainActor (String, URL) -> Void) throws
    func discard(profile: UUID)
    func discard(profile: UUID, completion: @escaping @MainActor (Bool) -> Void)
    func close(profile: UUID)
}

extension AccountWebBrowsing {
    func close(profile: UUID) {}
    func discard(profile: UUID, completion: @escaping @MainActor (Bool) -> Void) {
        discard(profile: profile)
        completion(true)
    }
}

@MainActor
final class AccountWebBrowser: AccountWebBrowsing {
    private final class Window {
        let process: Process
        let input: FileHandle
        var onAvatar: (@MainActor (String, URL) -> Void)?

        init(process: Process, input: FileHandle, onAvatar: @escaping @MainActor (String, URL) -> Void) {
            self.process = process
            self.input = input
            self.onAvatar = onAvatar
        }
    }

    private struct OpenPage: Encodable { let url: URL; let title: String }
    private struct Avatar: Decodable { let email: String; let avatar: URL }
    private enum BrowserError: LocalizedError {
        case unavailable, closed, removing
        var errorDescription: String? {
            switch self {
            case .unavailable: "内置浏览器启动失败。"
            case .closed: "内置浏览器窗口已关闭。"
            case .removing: "正在清理浏览器资料。"
            }
        }
    }

    private let executable: URL
    private var windows = [UUID: [Window]]()
    private var removing = Set<UUID>()
    private var completions: [UUID: [@MainActor (Bool) -> Void]] = [:]

    init(executable: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Switchly.app/Contents/MacOS/AccountBrowser")) {
        self.executable = executable
    }

    func open(profile: UUID, url: URL, title: String,
              onAvatar: @escaping @MainActor (String, URL) -> Void) throws {
        guard !removing.contains(profile) else { throw BrowserError.removing }
        var message = try JSONEncoder().encode(OpenPage(url: url, title: title))
        message.append(10)
        if let window = windows[profile]?.last {
            if window.process.isRunning, (try? window.input.write(contentsOf: message)) != nil {
                window.onAvatar = onAvatar
                return
            }
            window.onAvatar = nil
            try? window.input.close()
        }

        let process = Process()
        let input = Pipe(), output = Pipe()
        let writer = input.fileHandleForWriting, reader = output.fileHandleForReading
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw BrowserError.unavailable }
        process.executableURL = executable
        process.arguments = [profile.uuidString]
        process.standardInput = input.fileHandleForReading
        process.standardOutput = output.fileHandleForWriting
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw BrowserError.unavailable }
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
        windows[profile, default: []].append(Window(process: process, input: writer, onAvatar: onAvatar))

        DispatchQueue.global(qos: .utility).async { [weak self] in
            var line = Data()
            var bytes = [UInt8](repeating: 0, count: 4096)
            let limit = 8192
            while true {
                let count = Darwin.read(reader.fileDescriptor, &bytes, bytes.count)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { break }
                for byte in bytes.prefix(count) {
                    if byte == 10 {
                        if line.count <= limit, let reply = try? JSONDecoder().decode(Avatar.self, from: line),
                           Self.accepts(reply) {
                            DispatchQueue.main.async { [weak self] in
                                self?.receive(reply, profile: profile, process: process)
                            }
                        }
                        line.removeAll(keepingCapacity: true)
                    } else if line.count <= limit { line.append(byte) }
                }
            }
            try? reader.close()
            process.waitUntilExit()
            DispatchQueue.main.async { [weak self] in
                self?.finished(profile: profile, process: process)
            }
        }
        do { try writer.write(contentsOf: message) }
        catch { try? writer.close(); throw BrowserError.closed }
    }

    private nonisolated static func accepts(_ reply: Avatar) -> Bool {
        let email = reply.email
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { !$0.isEmpty } && email.utf8.count <= 320 &&
            !email.unicodeScalars.contains { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) } &&
            CodexAccountSnapshot.isUsableAvatarURL(reply.avatar)
    }

    private func receive(_ reply: Avatar, profile: UUID, process: Process) {
        guard !removing.contains(profile), let window = windows[profile]?.last, window.process === process else { return }
        window.onAvatar?(reply.email, reply.avatar)
    }

    private func finished(profile: UUID, process: Process) {
        guard let index = windows[profile]?.firstIndex(where: { $0.process === process }) else { return }
        let window = windows[profile]!.remove(at: index)
        try? window.input.close()
        if windows[profile]?.isEmpty == true {
            windows.removeValue(forKey: profile)
            if removing.contains(profile) { removeData(profile) }
        }
    }

    func discard(profile: UUID) {
        guard removing.insert(profile).inserted else { return }
        if let sessions = windows[profile] {
            for window in sessions { try? window.input.close() }
        } else {
            removeData(profile)
        }
    }

    func discard(profile: UUID, completion: @escaping @MainActor (Bool) -> Void) {
        completions[profile, default: []].append(completion)
        discard(profile: profile)
    }

    func close(profile: UUID) {
        for window in windows[profile] ?? [] {
            window.onAvatar = nil
            try? window.input.close()
        }
    }


    private func removeData(_ profile: UUID) {
        let cleanup = Process()
        cleanup.executableURL = executable
        cleanup.arguments = [profile.uuidString, "--remove-profile"]
        cleanup.standardInput = FileHandle.nullDevice
        cleanup.standardOutput = FileHandle.nullDevice
        cleanup.standardError = FileHandle.nullDevice
        cleanup.terminationHandler = { [weak self] process in
            let success = process.terminationStatus == 0
            Task { @MainActor in self?.didRemove(profile, success: success) }
        }
        do { try cleanup.run() } catch { didRemove(profile, success: false) }
    }

    private func didRemove(_ profile: UUID, success: Bool) {
        removing.remove(profile)
        let callbacks = completions.removeValue(forKey: profile) ?? []
        for callback in callbacks { callback(success) }
    }
}

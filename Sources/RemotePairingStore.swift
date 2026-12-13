import CryptoKit
import Darwin
import Foundation

// The device catalog is display-only. A pairing becomes usable only after its file is authenticated.
struct RemotePairingStore {
    var read: (String) throws -> RemotePairing?
    var save: (String, RemotePairing) throws -> Void
    var erase: (String) -> Bool

    static func local(in root: URL = URL.applicationSupportDirectory.appendingPathComponent("Switchly")) -> Self {
        let disk = PairingFiles(root: root)
        return Self(read: disk.load, save: disk.save, erase: disk.erase)
    }
}

private struct PairingFiles {
    let root: URL
    private let folder = "Pairings"
    private let keyFile = "local.key"
    private let flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
    private var unavailable: RemoteFailure { .message("无法访问本机配对目录") }
    private var writeError: RemoteFailure { .message("未能保存配对，请检查本机存储后重试") }

    private func directory(create: Bool) throws -> Int32? {
        if create && mkdir(root.path, 0o700) != 0 && errno != EEXIST { throw unavailable }
        let parent = open(root.path, flags | O_DIRECTORY)
        if parent < 0, !create, errno == ENOENT { return nil }
        guard parent >= 0 else { throw unavailable }
        defer { close(parent) }
        var info = stat()
        guard fstat(parent, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o022 == 0 else { throw unavailable }
        if create && mkdirat(parent, folder, 0o700) != 0 && errno != EEXIST { throw unavailable }
        let dir = openat(parent, folder, flags | O_DIRECTORY)
        if dir < 0, !create, errno == ENOENT { return nil }
        guard dir >= 0 else { throw unavailable }
        guard fstat(dir, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
            close(dir)
            throw unavailable
        }
        if create {
            var target = root.appendingPathComponent(folder, isDirectory: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? target.setResourceValues(values)
        }
        return dir
    }

    private func read(_ name: String, in dir: Int32) throws -> Data? {
        let fd = openat(dir, name, flags)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw unavailable }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0, info.st_nlink == 1,
              (1...4096).contains(info.st_size),
              let bytes = try file.read(upToCount: 4097), bytes.count == info.st_size else { throw unavailable }
        return bytes
    }

    // Install complete files under fresh IDs. Never replace another device or a racing key writer.
    private func create(_ name: String, data: Data, in dir: Int32) throws {
        let temp = ".new-" + UUID().uuidString
        let fd = openat(dir, temp, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw writeError }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close(); unlinkat(dir, temp, 0) }
        try file.write(contentsOf: data)
        guard fchmod(fd, 0o600) == 0, fsync(fd) == 0,
              renameatx_np(dir, temp, dir, name, UInt32(RENAME_EXCL)) == 0 else { throw writeError }
    }

    private func key(in dir: Int32, createIfMissing: Bool) throws -> SymmetricKey {
        if let raw = try read(keyFile, in: dir) {
            guard raw.count == 32 else { throw unavailable }
            return SymmetricKey(data: raw)
        }
        guard createIfMissing else { throw unavailable }
        let raw = RemoteWire.generate()
        try create(keyFile, data: raw, in: dir)
        return SymmetricKey(data: raw)
    }

    private func fileName(_ id: String) throws -> String {
        guard UUID(uuidString: id)?.uuidString == id else { throw RemoteFailure.invalid }
        return id + ".sealed"
    }

    private func context(_ id: String) -> Data { Data(("switchly.mobile.v2/" + id).utf8) }

    func load(_ id: String) throws -> RemotePairing? {
        guard id != "paired-device" else { return nil }
        let name = try fileName(id)
        guard let dir = try directory(create: false) else { return nil }
        defer { close(dir) }
        guard let bytes = try read(name, in: dir) else { return nil }
        let data = try AES.GCM.open(AES.GCM.SealedBox(combined: bytes), using: key(in: dir, createIfMissing: false),
                                    authenticating: context(id))
        let value = try JSONDecoder().decode(RemotePairing.self, from: data)
        guard value.key.count == 32, try RemotePairing.address(value.host, token: value.token) == value.host else {
            throw RemoteFailure.invalid
        }
        return value
    }

    func save(_ id: String, _ device: RemotePairing) throws {
        let name = try fileName(id)
        guard let dir = try directory(create: true) else { throw unavailable }
        defer { close(dir) }
        let sealed = try AES.GCM.seal(JSONEncoder().encode(device), using: key(in: dir, createIfMissing: true),
                                      authenticating: context(id))
        guard let bytes = sealed.combined, bytes.count <= 4096 else { throw writeError }
        try create(name, data: bytes, in: dir)
    }

    func erase(_ id: String) -> Bool {
        if id == "paired-device" { return true }
        do {
            let name = try fileName(id)
            guard let dir = try directory(create: false) else { return true }
            defer { close(dir) }
            return unlinkat(dir, name, 0) == 0 || errno == ENOENT
        } catch { return false }
    }
}

import CoreGraphics
import Foundation
import SQLite3

// Configuration parsing only. No editor, event generation or delivery.
@main
struct RemoteShortcutChecks {
    static func main() throws {
        let physical = realpath(FileManager.default.temporaryDirectory.path, nil)!
        defer { free(physical) }
        let home = URL(fileURLWithPath:String(cString: physical)).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: home) }
        let config = home.appendingPathComponent("config.toml")
        func expect(_ flags: CGEventFlags, _ text: String = "一行", line: Int = #line) throws {
            do {
                let actual = try DesktopShortcut.primary(home: home, text: text)
                precondition(actual == flags, "Unexpected modifiers at line \(line)")
            } catch {
                preconditionFailure("Unexpected settings rejection at line \(line): \(error)")
            }
        }
        func reject() throws {
            do {
                _ = try DesktopShortcut.primary(home: home, text: "")
                preconditionFailure("Unverified keyboard mapping")
            } catch RemoteCodexError.detail {}
        }
        try reject()
        var db: OpaquePointer?
        precondition(sqlite3_open(home.appendingPathComponent(DesktopIndex.settings).path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        func sql(_ query: String) {
            precondition(sqlite3_exec(db, query, nil, nil, nil) == SQLITE_OK)
        }
        sql("CREATE TABLE settings(scope,key,value)")
        try expect([])
        try expect([], "两\n行")
        let alternate = try DesktopShortcut.alternate(home: home)
        precondition(alternate == .maskCommand)
        sql("INSERT INTO settings VALUES ('global','composerEnterBehavior','\"cmdAlways\"')")
        try expect(.maskCommand)
        try expect(.maskCommand, "")
        try expect(.maskCommand, "两\n行")
        let modifiedAlternate = try DesktopShortcut.alternate(home: home)
        precondition(modifiedAlternate == [.maskCommand,.maskShift])
        sql("UPDATE settings SET key='composer-enter-behavior',value='\"cmdIfMultiline\"'")
        try expect([])
        try expect([], "")
        try expect(.maskCommand, "一\n\n二")
        try expect(.maskCommand, "a\r\nb")
        sql("INSERT INTO settings VALUES ('renderer','electron-initial-composer-enter-behavior','\"enter\"')")
        try reject()
        sql("DELETE FROM settings WHERE scope='global'")
        try expect([])
        try "composer_enter_behavior = 'cmdAlways'".write(to: config, atomically: true, encoding: .utf8)
        try reject()
        sql("DELETE FROM settings")
        try expect(.maskCommand)
        try """
        # composer.submit = "example"
        desktop.composerEnterBehavior = "cmdIfMultiline" # saved setting
        """.write(to: config, atomically: true, encoding: .utf8)
        try expect([])
        try expect(.maskCommand, "1\n2")
        for invalid in ["composerEnterBehavior = 'other'", "composer_enter_behavior = ", "composer.submit = 'custom'",
                        "keys = { 'composer.queue' = 'custom' }", "composer . steer = 'custom'"] {
            try invalid.write(to: config, atomically: true, encoding: .utf8)
            try reject()
        }
        try FileManager.default.removeItem(at: config)
        sql("INSERT INTO settings VALUES ('global','composer.submit','\"enter\"')")
        try reject()
        sql("UPDATE settings SET key='composerEnterBehavior', value='\"unknown\"'")
        try reject()
        sql("UPDATE settings SET value='invalid JSON'")
        try reject()
        print("Desktop shortcut configuration checks passed")
    }
}

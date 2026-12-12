import Foundation

enum DesktopResumeControlChecks {
    static func run() {
        let window = CGRect(x: -1250, y: 45, width: 1080, height: 760)
        let button = CGRect(x: -405, y: 745, width: 28, height: 28)
        let classes = ["size-token-button-composer", "rounded-full", "bg-composer-primary"]
        func matches(_ name: String, _ frame: CGRect, _ styles: [String]) -> Bool {
            DesktopResumeControl.isResume(label: name, classes: styles, button: frame, window: window)
        }
        for name in ["继续", "繼續", "Resume"] { precondition(matches(name, button, classes)) }
        for name in ["发送", "引导", "停止", "继续任务", "继续至", "Send", "Continue", "Resume goal", ""] {
            precondition(!matches(name, button, classes))
        }
        precondition(!matches("继续", button, ["rounded-full"]))
        precondition(!matches("继续", button.offsetBy(dx: 0, dy: -420), classes))
        precondition(!matches("继续", button.offsetBy(dx: 0, dy: 120), classes))
        precondition(!matches("继续", CGRect(x: -405, y: 745, width: 125, height: 28), classes))

        let target = UUID().uuidString.lowercased()
        func route(_ url: String) -> Bool {
            DesktopResumeControl.matchesRoute(URL(string: url), threadID: target)
        }
        precondition(route("app://desktop/index.html"))
        precondition(route("app://desktop/local/\(target)?hostId=local"))
        precondition(route("app://desktop/index.html#/threads/\(target)"))
        precondition(route("codex://threads/\(target)"))
        precondition(!route("codex://threads/\(UUID())"))
        precondition(!route("app://desktop/local/\(UUID())"))
        precondition(!route("app://desktop/index.html#/local/\(UUID())?hostId=local"))
    }
}

import AppKit
import Carbon

// The test is both the sender and the URL handler. No installed URL handler
// participates, even if the user has an active desktop conversation.
@main @MainActor
final class RemoteThreadURLChecks: NSObject {
    private var urls = [String]()

    @objc func receive(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        if let url = event.paramDescriptor(forKeyword:AEKeyword(keyDirectObject))?.stringValue { urls.append(url) }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let receiver = RemoteThreadURLChecks()
        NSAppleEventManager.shared().setEventHandler(receiver,andSelector:#selector(receive(_:reply:)),
            forEventClass:AEEventClass(kInternetEventClass),andEventID:AEEventID(kAEGetURL))
        Task { @MainActor in
            let id = UUID().uuidString.lowercased()
            let other = NSRunningApplication.current
            let invalid = try! await DesktopQuestionControl.requestThreadURL(other,thread:id + "?prompt=bad") {}
            precondition(!invalid)
            do {
                _ = try await DesktopQuestionControl.requestThreadURL(other,thread:id) { throw CancellationError() }
                preconditionFailure("stale operation")
            } catch { precondition(error is CancellationError) }
            let requested = try! await DesktopQuestionControl.requestThreadURL(other,thread:id) {}
            precondition(requested)
            for _ in 0..<50 where receiver.urls.isEmpty { try? await Task.sleep(for:.milliseconds(40)) }
            precondition(receiver.urls == ["codex://threads/" + id])
            print("Existing process received one thread URL, no invalid or stale navigation")
            exit(0)
        }
        app.run()
    }
}

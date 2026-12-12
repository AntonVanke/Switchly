import AppKit
import WebKit

@MainActor
enum WebOTPAutofillChecks {
    private typealias Fixture = WebOTPFieldChecks

    private final class Selection {
        var current: WebOTPAutofill.Source?
        var requests: [WorkspaceAuthenticatorRequest] = []
    }

    private static func wait(_ message: String, until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !predicate() {
            guard ContinuousClock.now < deadline else { throw Fixture.Failure(description: message) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    static func run() async throws {
        let session = BrowserSession(profile: UUID(), embedded: true) { _ in }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let page = BrowserPage(session: session, configuration: config)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 480),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = page.content
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.orderOut(nil); withExtendedLifetime(session) {} }
        let a = WebOTPAutofill.Source(page: page, profile: session.profile, account: 41, email: Fixture.email,
                                      flow: nil, displayName: "账号 41")
        let b = WebOTPAutofill.Source(page: page, profile: UUID(), account: 42, email: "b@example.invalid", flow: UUID())
        let selection = Selection()
        selection.current = a
        let fill = WebOTPAutofill(source: { selection.current }, read: { selection.requests.append($0) })
        defer { fill.stop() }

        func toolbarButton() -> NSButton? {
            page.navigationControls.arrangedSubviews.compactMap { $0 as? NSButton }.first { $0.target === fill }
        }
        func click(for account: Int) async throws -> (NSButton, WorkspaceAuthenticatorRequest) {
            try await wait("Fill button unavailable for synthetic account") {
                toolbarButton()?.isEnabled == true && toolbarButton()?.title == "填入验证码"
            }
            let before = selection.requests.count
            let button = toolbarButton()!
            button.performClick(nil)
            try await wait("Click did not request the selected account's code") { selection.requests.count == before + 1 }
            let request = selection.requests[before]
            try Fixture.require(request.account == account && request.action == .read, "Read targeted the wrong account")
            return (button, request)
        }
        func reply(_ request: WorkspaceAuthenticatorRequest, _ code: String, validFor seconds: TimeInterval = 20) {
            fill.receive(.init(id: request.id, account: request.account, isBound: true, code: code,
                               expiresAt: .now.addingTimeInterval(seconds)))
        }

        try await Fixture.load(Fixture.form(Fixture.input), in: page.web)
        fill.refresh()
        try await wait("Fill button was not offered") { toolbarButton()?.isEnabled == true }
        try Fixture.require(selection.requests.isEmpty, "Page detection alone requested a code")
        try Fixture.require(toolbarButton()?.toolTip?.contains(Fixture.email) == false, "Masked title exposed the account address")

        let (firstButton, conflict) = try await click(for: a.account)
        fill.receive(.init(id: UUID(), account: a.account, isBound: true, code: "333333", expiresAt: .now.addingTimeInterval(20)))
        fill.receive(.init(id: conflict.id, account: b.account, isBound: true, code: "444444", expiresAt: .now.addingTimeInterval(20)))
        try await Fixture.expectValues([""], in: page.web, inputCount: 0)
        reply(conflict, "000111", validFor: 0.3)
        try await wait("Near-expiry code was not refreshed") { selection.requests.count == 2 }
        try await Fixture.expectValues([""], in: page.web, inputCount: 0)
        try Fixture.require(selection.requests[1].id != conflict.id && selection.requests[1].account == a.account,
                            "The retry reused the previous read or changed accounts")
        reply(selection.requests[1], Fixture.code)
        try await wait("Toolbar did not report a completed fill") { firstButton.title == "已填入" }
        try await Fixture.expectValues([Fixture.code], in: page.web, inputCount: 1)

        try await Fixture.load(Fixture.form(Fixture.input), in: page.web)
        let (_, oldAccount) = try await click(for: a.account)
        selection.current = b
        fill.refresh()
        reply(oldAccount, "001122")
        try await Fixture.load(Fixture.form(Fixture.input, user: b.email), in: page.web)
        let (_, oldPage) = try await click(for: b.account)
        reply(oldAccount, "001122")
        try await Fixture.expectValues([""], in: page.web, inputCount: 0)
        let revision = page.navigationRevision
        try await Fixture.load(Fixture.form(Fixture.input, user: b.email), in: page.web)
        try Fixture.require(page.navigationRevision > revision, "BrowserPage did not observe the replacement document")
        let (_, newPage) = try await click(for: b.account)
        reply(oldPage, "002233")
        try await Fixture.expectValues([""], in: page.web, inputCount: 0)
        reply(newPage, "112200")
        try await wait("New document did not complete its own request") { toolbarButton()?.title == "已填入" }
        try await Fixture.expectValues(["112200"], in: page.web, inputCount: 1)
        try Fixture.require(selection.requests.count == 5, "Unexpected extra read requests")
    }
}

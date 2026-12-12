import AppKit
import WebKit

@main
@MainActor
enum WebOTPFieldChecks {
    static let email = "tester@example.invalid"
    static let challenge = URL(string: "https://auth.openai.com/mfa-challenge/totp")!
    static let security = URL(string: "https://chatgpt.com/#settings/Security")!
    static let code = "012345"
    static let input = #"<label>Verification code <input type="text" name="code" inputmode="numeric" autocomplete="one-time-code" maxlength="6"></label>"#

    struct Failure: Error, CustomStringConvertible { let description: String }

    static func require(_ ok: Bool, _ message: String) throws {
        if !ok { throw Failure(description: message) }
    }

    static func form(_ fields: String, heading: String = "Check your authenticator app", user: String = email) -> String {
        """
        <form><h1>\(heading)</h1><p>\(user)</p>\(fields)<button type="submit">Continue</button></form>
        """
    }

    static func segments(_ count: Int) -> String {
        (1...count).map { digit in """
            <input aria-label="Digit \(digit) of \(count)" name="code-\(digit)"
                   inputmode="numeric" maxlength="1" type="text" \(digit == 1 ? "autocomplete='one-time-code'" : "")>
            """ }.joined()
    }

    static func load(_ body: String, in web: WKWebView, at url: URL = challenge) async throws {
        let documentID = UUID().uuidString
        let html = """
        <!doctype html><html><head>
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; form-action 'none';">
        <style>input{height:36px}input[maxlength="1"]{width:30px}button{padding:8px}</style></head>
        <body id="\(documentID)"><main>\(body)</main>
        <script>
        window.events = { inputs: 0, submits: 0, enter: 0, clicks: 0 };
        document.addEventListener('input', e => { if (e.target.matches('input')) events.inputs++ });
        document.addEventListener('submit', e => { e.preventDefault(); events.submits++ });
        HTMLFormElement.prototype.submit = function() { events.submits++ };
        document.addEventListener('keydown', e => { if (e.key === 'Enter') events.enter++ });
        document.addEventListener('click', e => { if (e.target.matches('button')) events.clicks++ });
        </script></body></html>
        """
        web.loadHTMLString(html, baseURL: url)
        let deadline = ContinuousClock.now + .seconds(8)
        while ContinuousClock.now < deadline {
            if !web.isLoading, web.url == url,
               (try? await web.evaluateJavaScript("document.body?.id")) as? String == documentID { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure(description: "The offline WebKit fixture did not load")
    }

    static func expectValues(_ expected: [String], in web: WKWebView, inputCount: Int) async throws {
        let result = try await web.evaluateJavaScript("""
            ({values: Array.from(document.querySelectorAll('input'), n => n.value), ...window.events})
            """) as? [String: Any]
        try require(result?["values"] as? [String] == expected, "Unexpected values in the fixture fields")
        try require(result?["inputs"] as? Int == inputCount, "Expected one bubbling input event per changed field")
        try require(["submits", "enter", "clicks"].allSatisfy { result?[$0] as? Int == 0 },
                    "The fill operation pressed a key, clicked a button or submitted the form")
    }

    static func target(in web: WKWebView, _ scenario: String) async throws -> WebOTPField.Target {
        guard let result = await WebOTPField.detect(in: web, email: email) else {
            throw Failure(description: "Missing authenticator target: " + scenario)
        }
        return result
    }

    static func check() async throws {
        _ = NSApplication.shared
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 700, height: 560), configuration: config)
        let window = NSWindow(contentRect: web.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = web
        defer { window.orderOut(nil) }

        try require(WebOTPField.allows(challenge) && WebOTPField.allows(security), "Trusted MFA routes")
        for path in ["http://auth.openai.com/mfa-challenge", "https://auth.openai.com.example.org/mfa-challenge",
                     "https://auth.openai.com/profile", "https://auth.openai.com/mfa-challenge-unrelated",
                     "https://chatgpt.com/c/123", "https://chatgpt.com/?next=settings/security"] {
            try require(!WebOTPField.allows(URL(string: path)), "Untrusted route: " + path)
        }

        try await load(form(input), in: web)
        let single = try await target(in: web, "single field")
        for invalid in ["12345", "1234567", "12X456"] {
            try require(!(await WebOTPField.fill(invalid, into: single, in: web, email: email)), "Malformed code accepted")
        }
        try await expectValues([""], in: web, inputCount: 0)
        let fresh = try await target(in: web, "single field after invalid attempts")
        try require(await WebOTPField.fill(code, into: fresh, in: web, email: email), "Single-field fill failed")
        try await expectValues([code], in: web, inputCount: 1)

        try await load(form(input), in: web)
        let wrongAccount = try await target(in: web, "before switching selected account")
        try require(!(await WebOTPField.fill(code, into: wrongAccount, in: web, email: "other@example.invalid")),
                    "A target from another selected account was accepted")
        try await expectValues([""], in: web, inputCount: 0)

        for sample in ["012345", "01234567"] {
            try await load(form(segments(sample.count)), in: web)
            let field = try await target(in: web, "segmented field")
            try require(await WebOTPField.fill(sample, into: field, in: web, email: email), "Segmented fill failed")
            try await expectValues(sample.map { String($0) }, in: web, inputCount: sample.count)
        }

        try await load(form(input, user: "te•••r@example.invalid"), in: web)
        let masked = try await target(in: web, "matching masked address")
        try require(await WebOTPField.fill(code, into: masked, in: web, email: email), "Matching masked account rejected")
        try await expectValues([code], in: web, inputCount: 1)

        let dialog = "<section role='dialog' aria-label='Security'><h2>Set up authenticator app</h2>" + form(input) + "</section>"
        try await load("<section aria-label='Chat'><input id='chat'></section>" + dialog, in: web, at: security)
        let settings = try await target(in: web, "security settings dialog")
        try require(await WebOTPField.fill(code, into: settings, in: web, email: email), "Settings fill failed")
        try await expectValues(["", code], in: web, inputCount: 1)

        let rejects: [(String, String, URL)] = [
            ("other form destination", form(input).replacingOccurrences(of: "<form>", with: "<form action='https://other.invalid/otp'>"), challenge),
            ("masked prefix mismatch", form(input, user: "zz***r@example.invalid"), challenge),
            ("masked suffix mismatch", form(input, user: "te…z@example.invalid"), challenge),
            ("masked domain mismatch", form(input, user: "te•••r@other.invalid"), challenge),
            ("hidden input", form("<div hidden>" + input + "</div>"), challenge),
            ("transparent input", form("<div style='opacity:0'>" + input + "</div>"), challenge),
            ("ordinary login", form(input, heading: "Sign in to your account"), URL(string: "https://auth.openai.com/login")!),
            ("ambiguous forms", form(input) + form(input), challenge),
            ("email verification", form(input, heading: "Check your email for a verification code"), challenge),
            ("SMS verification", form(input, heading: "Enter the SMS code sent to your phone"), challenge),
            ("different account", form(input, user: "different@example.invalid"), challenge),
            ("chat styled like MFA", form(input), URL(string: "https://chatgpt.com/c/123")!),
            ("chat behind settings", form(input), security),
            ("third-party website", form(input), URL(string: "https://example.invalid/mfa-challenge")!)
        ]
        for (label, body, url) in rejects {
            try await load(body, in: web, at: url)
            try require(await WebOTPField.detect(in: web, email: email) == nil, "Accepted " + label)
        }

        try await load(form(input), in: web)
        let replaced = try await target(in: web, "before replacing input")
        _ = try await web.evaluateJavaScript("const f = document.querySelector('input'); f.replaceWith(f.cloneNode(true));")
        try require(!(await WebOTPField.fill(code, into: replaced, in: web, email: email)), "Stale field accepted")
        try await expectValues([""], in: web, inputCount: 0)

        let priorForm = try await target(in: web, "before replacing form")
        _ = try await web.evaluateJavaScript("""
            const oldForm = document.querySelector('form');
            const replacementForm = oldForm.cloneNode(false);
            replacementForm.append(...oldForm.childNodes);
            oldForm.replaceWith(replacementForm);
            """)
        try require(!(await WebOTPField.fill(code, into: priorForm, in: web, email: email)), "Stale form accepted")
        try await expectValues([""], in: web, inputCount: 0)

        let priorDocument = try await target(in: web, "before replacing document")
        try await load(form(input), in: web)
        try require(!(await WebOTPField.fill(code, into: priorDocument, in: web, email: email)), "Stale document accepted")
        try await expectValues([""], in: web, inputCount: 0)
    }

    static func main() async {
        do {
            try await check()
            try await WebOTPAutofillChecks.run()
            try await WebLoginAuditChecks.run()
            try await WebSessionNavigationChecks.run()
            print("Offline WebKit OTP checks passed: verified form and account, single and segmented inputs, stale targets, input events and zero form submissions.")
        } catch {
            FileHandle.standardError.write(Data("WebOTPFieldChecks: \(error)\n".utf8))
            exit(1)
        }
    }
}

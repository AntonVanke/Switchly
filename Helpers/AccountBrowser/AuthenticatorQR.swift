import AppKit
import Vision
import WebKit

struct AccountQRCode {
    let input: String
    let issuer: String

    enum Failure: LocalizedError {
        case wrongPage, noCode, wrongType, wrongAccount, wrongIssuer, tooLarge

        var errorDescription: String? {
            switch self {
            case .wrongPage: "请在此账号的 ChatGPT 安全设置页选取二维码。"
            case .noCode: "请点二维码中心，或框选一个完整的二维码。"
            case .wrongType: "请选择验证器设置页的动态验证码二维码。"
            case .wrongAccount: "二维码中的邮箱与当前账号不符。请核对账号或使用设置密钥。"
            case .wrongIssuer: "无法确认二维码来自 OpenAI。请使用设置密钥。"
            case .tooLarge: "请只框选二维码。"
            }
        }
    }

    static func allows(_ page: URL?) -> Bool {
        guard let page, let u = URLComponents(url: page, resolvingAgainstBaseURL: false),
              u.scheme?.lowercased() == "https", u.host?.lowercased() == "chatgpt.com",
              u.user == nil, u.password == nil, u.port == nil || u.port == 443 else { return false }
        let path = u.percentEncodedPath.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let fragment = (u.percentEncodedFragment ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let segments = path.split(separator: "/")
        let inChat = segments.count == 2 && segments[0] == "c" && UUID(uuidString: String(segments[1])) != nil
        let route = path.isEmpty || inChat ? fragment : path
        return route == "settings/security" || route.hasPrefix("settings/security/") && !route.contains("..") && !route.contains("%")
    }

    init(payload: String, email: String) throws {
        guard payload.utf8.count <= 1024, let url = URLComponents(string: payload),
              url.scheme?.lowercased() == "otpauth", url.host?.lowercased() == "totp",
              url.user == nil, url.password == nil, url.port == nil, url.fragment == nil,
              url.path.hasPrefix("/"), !url.path.dropFirst().contains("/") else { throw Failure.wrongType }
        let items = url.queryItems ?? []
        let secrets = items.filter { $0.name.lowercased() == "secret" }
        guard secrets.count == 1, let secret = secrets[0].value, !secret.isEmpty,
              !items.contains(where: { $0.name.lowercased() == "counter" }) else { throw Failure.wrongType }
        let label = url.path.dropFirst().split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let address = label.last?.trimmingCharacters(in: .whitespacesAndNewlines)
        let selectedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard selectedEmail.contains("@"), address?.caseInsensitiveCompare(selectedEmail) == .orderedSame
        else { throw Failure.wrongAccount }
        let params = items.filter { $0.name.lowercased() == "issuer" }
        guard params.count <= 1, !params.contains(where: { $0.value?.isEmpty != false }) else { throw Failure.wrongIssuer }
        let names = [label.count == 2 ? String(label[0]) : nil, params.first?.value].compactMap { $0 }
        guard !names.isEmpty, names.allSatisfy({ ["openai", "chatgpt"].contains($0.lowercased()) }) else { throw Failure.wrongIssuer }
        self.input = payload
        self.issuer = names.last?.lowercased() == "chatgpt" ? "ChatGPT" : "OpenAI"
    }

    static func recognize(_ image: CGImage, at point: CGPoint?, email: String) throws -> Self {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        let scanner = VNImageRequestHandler(cgImage: image)
        try scanner.perform([request])
        // Some macOS 14 virtual displays return no detections with newer Vision revisions.
        // Keep every ambiguous result a rejection, even if a second scanner might see less.
        if request.results?.isEmpty == true, let compatible = VNDetectBarcodesRequest.supportedRevisions.first,
           request.revision != compatible {
            request.revision = compatible
            request.symbologies = [.qr]
            try scanner.perform([request])
        }
        guard let codes = request.results, codes.count == 1, let code = codes.first,
              point.map(code.boundingBox.contains) ?? true, let payload = code.payloadStringValue else { throw Failure.noCode }
        return try Self(payload: payload, email: email)
    }

    private static let securityElements = #"""
        const conversation = 'article,[data-message-id],[data-message-author-role],[data-testid^="conversation-turn"]';
        const dialogs = 'dialog[open],[role="dialog"],[aria-modal="true"]';
        const panels = '[role="tabpanel"][id$="-content-Security" i],[role="tabpanel"][aria-labelledby$="-trigger-Security" i]';
        const visible = el => el && el.getClientRects().length && getComputedStyle(el).visibility === 'visible';
        const inSettings = [...document.querySelectorAll(panels)].filter(el => visible(el) && !el.closest(conversation));
        const namesSetup = heading => visible(heading) &&
            /^(?:(?:(?:set up|enable|add)(?: an?| your)? )?authenticator app|scan (?:the )?qr code|(?:设置|添加|启用|绑定)?(?:身份)?验证器(?:应用)?|扫描二维码)$/i.test(heading.textContent.trim());
        const setupDialog = dialog => {
            const title = document.getElementById(dialog.getAttribute('aria-labelledby') || '') || dialog.querySelector('h1,h2,[role="heading"]');
            return title && dialog.contains(title) && namesSetup(title);
        };
        const normalized = r => [r.left / innerWidth, r.top / innerHeight, r.width / innerWidth, r.height / innerHeight];
        """#

    // Return only geometry from the isolated web-content world. Images are decoded by Vision.
    @MainActor private static func geometry(in web: WKWebView, size: CGSize, script: String,
                                            arguments: [String: Any] = [:]) async throws -> CGRect? {
        guard size.width > 0, size.height > 0 else { return nil }
        let result = try await web.callAsyncJavaScript(securityElements + "\n" + script, arguments: arguments, in: nil, contentWorld: .defaultClient)
        guard let data = result as? [Double], data.count == 4, data.allSatisfy(\.isFinite) else { return nil }
        return CGRect(x: data[0] * size.width, y: data[1] * size.height,
                      width: data[2] * size.width, height: data[3] * size.height).intersection(CGRect(origin: .zero, size: size))
    }

    @MainActor static func settingsSurface(in web: WKWebView, at point: CGPoint, size: CGSize) async throws -> CGRect {
        guard size.width > 0, size.height > 0 else { throw Failure.wrongPage }
        let body = #"""
        const top = document.elementFromPoint(x * innerWidth, y * innerHeight);
        if (!top || top.closest(conversation + ',iframe')) return null;
        const dialog = top.closest(dialogs);
        for (const panel of inSettings) {
            const host = panel.closest(dialogs);
            if (panel.contains(top) || (dialog && (dialog === host || host?.contains(dialog)))) {
                return normalized((dialog || panel).getBoundingClientRect());
            }
            if (host && dialog && setupDialog(dialog)) return normalized(dialog.getBoundingClientRect());
        }
        return null;
        """#
        let args = ["x": point.x / size.width, "y": point.y / size.height]
        guard let result = try await geometry(in: web, size: size, script: body, arguments: args) else { throw Failure.wrongPage }
        return result
    }

    @MainActor static func singleSetupGraphic(in web: WKWebView, size: CGSize) async throws -> CGRect? {
        let body = #"""
        if (!inSettings.length) return null;
        const graphics = 'img,svg,canvas,[role="img"]';
        const scopes = new Set();
        for (const dialog of document.querySelectorAll(dialogs)) {
            if (visible(dialog) && !dialog.closest(conversation) && setupDialog(dialog)) scopes.add(dialog);
        }
        for (const panel of inSettings) {
            for (const heading of panel.querySelectorAll('h1,h2,h3,legend,[role="heading"]')) {
                if (!namesSetup(heading) || heading.closest(conversation)) continue;
                let scope = heading.parentElement;
                while (scope && panel.contains(scope) && !scope.querySelector(graphics)) scope = scope.parentElement;
                if (scope && panel.contains(scope)) scopes.add(scope);
            }
        }
        const candidates = new Set();
        for (const scope of scopes) {
            const containing = scope.getBoundingClientRect();
            for (const el of scope.querySelectorAll(graphics)) {
                if (!visible(el) || el.closest(conversation) || el.parentElement?.closest(graphics)) continue;
                const r = el.getBoundingClientRect();
                if (r.width < 64 || r.width > 430 || r.height < 64 || r.height > 430 ||
                    r.width / r.height < 0.8 || r.width / r.height > 1.25 ||
                    r.left < 0 || r.top < 0 || r.right > innerWidth || r.bottom > innerHeight ||
                    r.left < containing.left || r.top < containing.top || r.right > containing.right || r.bottom > containing.bottom ||
                    r.width * r.height > 0.6 * innerWidth * innerHeight) continue;
                const exposed = [[.5,.5],[.08,.08],[.92,.08],[.08,.92],[.92,.92]].every(([x,y]) =>
                    el.contains(document.elementFromPoint(r.left + x*r.width, r.top + y*r.height)));
                if (exposed) candidates.add(el);
            }
        }
        return candidates.size === 1 ? normalized([...candidates][0].getBoundingClientRect()) : null;
        """#
        return try await geometry(in: web, size: size, script: body)
    }
}

@MainActor
final class AuthenticatorQRPicker: NSView {
    private weak var web: WKWebView?
    private let email: String
    private let source: URL
    private let stillCurrent: () -> Bool
    private var finish: ((Result<AccountQRCode, AccountQRCode.Failure>?) -> Void)?
    private var reading: Task<Void, Never>?
    private var navigation: [NSKeyValueObservation] = []
    private let tip = NSTextField(labelWithString: "正在识别二维码…")
    private var anchor: CGPoint?
    private var end: CGPoint?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init?(web: WKWebView, email: String, stillCurrent: @escaping () -> Bool,
          finish: @escaping (Result<AccountQRCode, AccountQRCode.Failure>?) -> Void) {
        guard let source = web.url, AccountQRCode.allows(source), !web.isLoading,
              let parent = web.superview, let window = web.window else { return nil }
        self.web = web
        self.source = source
        self.email = email
        self.stillCurrent = stillCurrent
        self.finish = finish
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(self, positioned: .above, relativeTo: web)
        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: web.topAnchor), bottomAnchor.constraint(equalTo: web.bottomAnchor),
            leadingAnchor.constraint(equalTo: web.leadingAnchor), trailingAnchor.constraint(equalTo: web.trailingAnchor)
        ])
        let bar = NSVisualEffectView()
        bar.material = .popover
        bar.blendingMode = .withinWindow
        bar.wantsLayer = true
        bar.layer?.cornerRadius = 9
        let done = NSButton(title: "取消", target: self, action: #selector(cancel))
        let row = NSStackView(views: [tip, done])
        row.spacing = 10
        row.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 8)
        bar.addSubview(row)
        row.translatesAutoresizingMaskIntoConstraints = false
        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: bar.leadingAnchor), row.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            row.topAnchor.constraint(equalTo: bar.topAnchor), row.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            bar.centerXAnchor.constraint(equalTo: centerXAnchor), bar.topAnchor.constraint(equalTo: topAnchor, constant: 8)
        ])
        window.makeFirstResponder(self)
        navigation = [
            web.observe(\.url, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.cancel() }
            },
            web.observe(\.isLoading, options: [.new]) { [weak self] _, change in
                if change.newValue == true { Task { @MainActor in self?.cancel() } }
            }
        ]
    }

    required init?(coder: NSCoder) { nil }

    func scanSetupOnce() {
        guard let web, reading == nil, isCurrent(web) else { cancel(); return }
        superview?.layoutSubtreeIfNeeded()
        reading = Task { [weak self] in
            guard let self else { return }
            do {
                let size = bounds.size
                if let graphic = try await AccountQRCode.singleSetupGraphic(in: web, size: size) {
                    guard !Task.isCancelled, isCurrent(web), size == bounds.size else { cancel(); return }
                    let image = try await snapshot(in: web, rect: graphic)
                    guard !Task.isCancelled, isCurrent(web), size == bounds.size else { cancel(); return }
                    let after = try await AccountQRCode.singleSetupGraphic(in: web, size: size)
                    guard !Task.isCancelled, isCurrent(web), size == bounds.size else { cancel(); return }
                    if graphic == after {
                        let code = try AccountQRCode.recognize(image, at: nil, email: email)
                        complete(.success(code))
                        return
                    }
                }
            } catch let error as AccountQRCode.Failure where error != .noCode {
                complete(.failure(error))
                return
            } catch { }
            guard !Task.isCancelled, isCurrent(web) else { cancel(); return }
            reading = nil
            tip.stringValue = "点二维码中心，或拖动框选整个二维码"
        }
    }

    private func snapshot(in web: WKWebView, rect: CGRect) async throws -> CGImage {
        let config = WKSnapshotConfiguration()
        config.rect = convert(rect, to: web)
        config.afterScreenUpdates = true
        let shot = try await web.takeSnapshot(configuration: config)
        guard let image = shot.cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw AccountQRCode.Failure.noCode }
        return image
    }

    @objc func cancel() { complete(nil) }

    private func complete(_ result: Result<AccountQRCode, AccountQRCode.Failure>?) {
        guard let handler = finish else { return }
        finish = nil
        navigation.removeAll()
        reading?.cancel()
        reading = nil
        if window?.firstResponder === self { window?.makeFirstResponder(web) }
        removeFromSuperview()
        handler(result)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { cancel() } else { super.keyDown(with: event) }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .crosshair)
    }

    private var selection: CGRect? {
        guard let anchor, let end else { return nil }
        return CGRect(x: min(anchor.x, end.x), y: min(anchor.y, end.y),
                      width: abs(anchor.x - end.x), height: abs(anchor.y - end.y))
    }

    override func mouseDown(with event: NSEvent) {
        guard reading == nil else { return }
        anchor = convert(event.locationInWindow, from: nil)
        end = anchor
    }

    override func mouseDragged(with event: NSEvent) {
        end = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let rect = selection else { return }
        NSColor.controlAccentColor.setStroke()
        let outline = NSBezierPath(rect: rect)
        outline.lineWidth = 2
        outline.stroke()
    }

    override func mouseUp(with event: NSEvent) {
        guard let web, let anchor, reading == nil else { return }
        end = convert(event.locationInWindow, from: nil)
        guard let selection else { return }
        let click = max(selection.width, selection.height) < 5
        let area = click ? CGRect(x: anchor.x - 160, y: anchor.y - 160, width: 320, height: 320) : selection
        let crop = area.intersection(bounds)
        guard crop.width >= 32, crop.height >= 32, crop.width <= 500, crop.height <= 500,
              crop.width * crop.height < bounds.width * bounds.height * 0.72 else {
            complete(.failure(.tooLarge))
            return
        }
        guard isCurrent(web) else { complete(.failure(.wrongPage)); return }
        reading = Task { [weak self] in
            guard let self else { return }
            do {
                let size = bounds.size
                let selectedPoint = click ? anchor : CGPoint(x: crop.midX, y: crop.midY)
                let surface = try await AccountQRCode.settingsSurface(in: web, at: selectedPoint, size: size)
                guard !Task.isCancelled, isCurrent(web), bounds.size == size else { complete(nil); return }
                let scanRect = crop.intersection(surface)
                guard scanRect.width >= 32, scanRect.height >= 32, click || surface.contains(crop) else { throw AccountQRCode.Failure.noCode }
                let spot = click ? CGPoint(x: (anchor.x - scanRect.minX) / scanRect.width,
                                           y: 1 - (anchor.y - scanRect.minY) / scanRect.height) : nil
                let image = try await snapshot(in: web, rect: scanRect)
                guard !Task.isCancelled, isCurrent(web) else { complete(nil); return }
                let after = try await AccountQRCode.settingsSurface(in: web, at: selectedPoint, size: size)
                guard !Task.isCancelled, isCurrent(web), bounds.size == size, after == surface else { complete(nil); return }
                let result = try AccountQRCode.recognize(image, at: spot, email: email)
                complete(.success(result))
            } catch {
                complete(.failure(error as? AccountQRCode.Failure ?? .noCode))
            }
        }
    }

    private func isCurrent(_ web: WKWebView) -> Bool {
        web.url == source && !web.isLoading && AccountQRCode.allows(web.url) && web.window === window && stillCurrent()
    }
}

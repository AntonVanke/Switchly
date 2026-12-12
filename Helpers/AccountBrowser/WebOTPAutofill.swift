import AppKit
import WebKit

@MainActor
final class WebOTPAutofill: NSObject {
    struct Source: Equatable {
        let page: BrowserPage
        let profile: UUID
        let account: Int
        let email: String
        let flow: UUID?
        var displayName: String? = nil
    }

    private struct Context: Equatable {
        let source: Source
        let url: URL
        let revision: UInt

        @MainActor init?(_ source: Source?) {
            guard let source, let url = source.page.web.url,
                  WebOTPField.allows(url), !source.page.web.isLoading else { return nil }
            self.source = source
            self.url = url
            revision = source.page.navigationRevision
        }
    }

    private let source: () -> Source?
    private let read: (WorkspaceAuthenticatorRequest) -> Void
    private let button = NSButton(title: "填入验证码", target: nil, action: nil)
    private var observed: BrowserPage?
    private var observations: [NSKeyValueObservation] = []
    private var context: Context?
    private var timer: Timer?
    private var scan: Task<Void, Never>?
    private var attempt: Task<Void, Never>?
    private var target: WebOTPField.Target?
    private var pending: (id: UUID, account: Int, reply: CheckedContinuation<WorkspaceAuthenticatorResult?, Never>)?
    private var timeout: Task<Void, Never>?

    init(source: @escaping () -> Source?, read: @escaping (WorkspaceAuthenticatorRequest) -> Void) {
        self.source = source
        self.read = read
        super.init()
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.target = self
        button.action = #selector(pressed)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    func stop() {
        observations.removeAll()
        observed = nil
        clearContext()
    }

    private func clearContext() {
        context = nil
        target = nil
        timer?.invalidate()
        timer = nil
        scan?.cancel()
        scan = nil
        attempt?.cancel()
        attempt = nil
        finishRead(nil)
        button.removeFromSuperview()
    }

    @objc func refresh() {
        let selected = source()
        if observed !== selected?.page {
            stop()
            observed = selected?.page
            if let web = observed?.web {
                observations = [
                    web.observe(\.url, options: [.new]) { [weak self] _, _ in
                        Task { @MainActor in self?.refresh() }
                    },
                    web.observe(\.isLoading, options: [.new]) { [weak self] _, _ in
                        Task { @MainActor in self?.refresh() }
                    }
                ]
            }
        }
        let next = Context(selected)
        if context != next {
            clearContext()
            context = next
        }
        guard let context else { return }
        if timer == nil {
            let poll = Timer(timeInterval: 1, target: self, selector: #selector(pollPage(_:)), userInfo: nil, repeats: true)
            poll.tolerance = 0.2
            RunLoop.main.add(poll, forMode: .common)
            timer = poll
        }
        guard attempt == nil, scan == nil else { return }
        scan = Task {
            let matched = await WebOTPField.detect(in: context.source.page.web, email: context.source.email)
            guard !Task.isCancelled else { return }
            scan = nil
            guard Context(source()) == context else { refresh(); return }
            target = matched
            guard matched != nil else { button.removeFromSuperview(); return }
            button.title = "填入验证码"
            button.toolTip = context.source.displayName.map { "填入 " + $0 + " 的验证码" } ?? "填入当前账号的验证码"
            button.setAccessibilityLabel(button.toolTip)
            button.isEnabled = true
            let controls = context.source.page.navigationControls
            if button.superview !== controls { controls.addArrangedSubview(button) }
        }
    }

    @objc private func pollPage(_ timer: Timer) { refresh() }

    @objc private func pressed() {
        guard attempt == nil, let context, Context(source()) == context, let target else { refresh(); return }
        scan?.cancel()
        scan = nil
        button.isEnabled = false
        button.title = "正在填入…"
        attempt = Task {
            let message = await fill(context, target: target)
            guard !Task.isCancelled, Context(source()) == context else { refresh(); return }
            button.title = message
            button.setAccessibilityLabel(message)
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            attempt = nil
            refresh()
        }
    }

    private func fill(_ context: Context, target: WebOTPField.Target) async -> String {
        let page = context.source.page, email = context.source.email
        for attempt in 0...1 {
            guard !Task.isCancelled, Context(source()) == context,
                  await WebOTPField.detect(in: page.web, email: email) == target,
                  !Task.isCancelled, Context(source()) == context else { return "输入框已变化" }
            guard let reply = await readOnce(account: context.source.account),
                  !Task.isCancelled, Context(source()) == context else { return "请重试" }
            if reply.isBound == false { return "请先绑定验证码" }
            guard reply.error == nil, reply.isBound == true, let expiry = reply.expiresAt,
                  let code = reply.code else { return "未能读取验证码" }
            let remaining = expiry.timeIntervalSinceNow
            if remaining <= 2 {
                guard attempt == 0 else { return "验证码已过期" }
                do { try await Task.sleep(for: .seconds(max(0, remaining) + 0.1)) } catch { return "" }
                continue
            }
            return await WebOTPField.fill(code, into: target, in: page.web, email: email) ? "已填入" : "输入框已变化"
        }
        return "请重试"
    }

    private func readOnce(account: Int) async -> WorkspaceAuthenticatorResult? {
        await withCheckedContinuation { reply in
            let id = UUID()
            pending = (id, account, reply)
            timeout = Task {
                do { try await Task.sleep(for: .seconds(20)) } catch { return }
                if pending?.id == id { finishRead(nil) }
            }
            read(.init(id: id, account: account, action: .read))
        }
    }

    func receive(_ result: WorkspaceAuthenticatorResult) {
        guard let pending, pending.id == result.id, pending.account == result.account else { return }
        finishRead(result)
    }

    private func finishRead(_ result: WorkspaceAuthenticatorResult?) {
        timeout?.cancel()
        timeout = nil
        let reply = pending?.reply
        pending = nil
        reply?.resume(returning: result)
    }
}

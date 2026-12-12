import AppKit
import SwiftUI

@MainActor
final class AuthenticatorClipboard {
    private let pasteboard: NSPasteboard
    private var copiedChange: Int?
    private var expiry: Task<Void, Never>?

    init(pasteboard: NSPasteboard = .general) { self.pasteboard = pasteboard }

    func copy(_ code: String, until expiresAt: Date) -> Bool {
        guard expiresAt > .now else { return false }
        let item = NSPasteboardItem()
        guard item.setString(code, forType: .string),
              item.setData(Data(), forType: .init("org.nspasteboard.TransientType")),
              item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType")) else { return false }
        clear()
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        guard pasteboard.writeObjects([item]) else { return false }
        copiedChange = pasteboard.changeCount
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, expiresAt.timeIntervalSinceNow))) } catch { return }
            self?.clear()
        }
        return true
    }

    func clear() {
        expiry?.cancel()
        expiry = nil
        if let copiedChange, pasteboard.changeCount == copiedChange { pasteboard.clearContents() }
        copiedChange = nil
    }
}

@MainActor
final class AuthenticatorSheetModel: ObservableObject {
    let account: WorkspaceAccountItem
    let title: String
    private let clipboard: AuthenticatorClipboard
    private let send: (WorkspaceAuthenticatorRequest) -> Void
    private var pending: UUID?
    private var active = true
    @Published private(set) var isBound: Bool?
    @Published private(set) var busy = false
    @Published private(set) var code: String?
    @Published private(set) var expiresAt: Date?
    @Published private(set) var error: String?
    @Published private(set) var copied = false
    @Published private(set) var pickedCode: AccountQRCode?
    private(set) var scanNotice: String?
    private let scanStillCurrent: () -> Bool

    init(account: WorkspaceAccountItem, title: String, clipboard: AuthenticatorClipboard,
         pickedCode: AccountQRCode? = nil, scanNotice: String? = nil, scanStillCurrent: @escaping () -> Bool = { false },
         send: @escaping (WorkspaceAuthenticatorRequest) -> Void) {
        self.account = account
        self.title = title
        self.clipboard = clipboard
        self.pickedCode = pickedCode
        self.scanNotice = scanNotice
        self.scanStillCurrent = scanStillCurrent
        self.send = send
    }

    func matches(_ entry: WorkspaceAccountItem) -> Bool {
        entry.id == account.id && entry.profile == account.profile && entry.email == account.email
    }

    func request(_ action: AuthenticatorAction, input: String? = nil) {
        guard active, pending == nil else { return }
        if action == .bind, (input?.utf8.count ?? 0) > 1024 {
            error = "设置密钥或链接过长。"
            return
        }
        let id = UUID()
        pending = id
        busy = true
        error = nil
        copied = false
        code = nil
        expiresAt = nil
        send(WorkspaceAuthenticatorRequest(id: id, account: account.id, action: action, input: input))
    }

    func receive(_ result: WorkspaceAuthenticatorResult) {
        guard active, result.id == pending, result.account == account.id else { return }
        pending = nil
        busy = false
        if let state = result.isBound { isBound = state }
        if result.isBound == true { pickedCode = nil; scanNotice = nil }
        error = result.error
        if result.error == nil, result.isBound == true {
            code = result.code
            expiresAt = result.expiresAt
        }
    }

    func refresh(at now: Date) {
        if let expiresAt, now >= expiresAt { request(.read) }
    }

    func copy() {
        guard let code, let expiresAt, expiresAt > .now else { refresh(at: .now); return }
        copied = clipboard.copy(code, until: expiresAt)
        if !copied { error = "未能复制验证码。" }
    }

    func confirmPickedCode() {
        guard isBound == false, !busy, let selected = pickedCode else { return }
        pickedCode = nil
        scanNotice = nil
        guard scanStillCurrent() else { error = AccountQRCode.Failure.wrongPage.localizedDescription; return }
        request(.bind, input: selected.input)
    }

    func dismiss() {
        active = false
        pending = nil
        code = nil
        expiresAt = nil
        copied = false
        error = nil
        pickedCode = nil
        scanNotice = nil
    }
}

private typealias SheetState<Value> = SwiftUI.State<Value>

struct AuthenticatorSheet: View {
    @ObservedObject var model: AuthenticatorSheetModel
    var returnToLoginAfterCopy: Bool
    var pickQRCode: (() -> Void)? = nil
    var close: () -> Void
    @SheetState private var input = ""
    @SheetState private var confirmingRemoval = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("账号验证码").font(.headline)
                    Text(model.title).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            }
            if model.busy {
                ProgressView().controlSize(.small)
            } else if model.isBound == false {
                if let selected = model.pickedCode {
                    Label("\(selected.issuer) 验证器二维码", systemImage: "qrcode")
                } else {
                    SecureField("设置密钥或 otpauth 链接", text: $input)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { bind() }
                    if let pickQRCode {
                        Button("选取网页二维码…", action: pickQRCode)
                    }
                }
            } else if let code = model.code, let end = model.expiresAt {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let remaining = max(0, Int(ceil(end.timeIntervalSince(context.date))))
                    HStack(alignment: .firstTextBaseline) {
                        Text(remaining > 0 ? code : "—")
                            .font(.system(size: 36, weight: .medium, design: .monospaced))
                            .privacySensitive()
                        Spacer()
                        Text("\(remaining) 秒").foregroundStyle(.secondary).monospacedDigit()
                    }
                    .onChange(of: remaining, initial: true) { _, value in
                        if value == 0 { model.refresh(at: .now) }
                    }
                }
            }
            if let error = model.error ?? model.scanNotice { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                if model.isBound == true {
                    Button("解除绑定…", role: .destructive) { confirmingRemoval = true }.disabled(model.busy)
                }
                Spacer()
                Button("关闭", action: close).keyboardShortcut(.cancelAction)
                if model.isBound == false, model.pickedCode != nil {
                    Button("绑定到此账号", action: model.confirmPickedCode)
                        .buttonStyle(.borderedProminent)
                } else if model.isBound == false {
                    Button("绑定", action: bind).disabled(input.isEmpty || model.busy)
                } else if model.code != nil {
                    Button(model.copied ? "已复制" : "复制验证码", action: model.copy)
                        .keyboardShortcut(.defaultAction)
                } else if model.error != nil {
                    Button("重试") { model.request(.read) }
                }
            }
        }
        .padding(20)
        .frame(width: 380)
        .alert("解除此账号在 Switchly 中的验证器绑定？", isPresented: $confirmingRemoval) {
            Button("解除绑定", role: .destructive) { model.request(.remove) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("ChatGPT 仍会要求验证。请确认你已保留其他验证方式。")
        }
        .onDisappear { input = "" }
        .task(id: model.copied) {
            guard model.copied, returnToLoginAfterCopy else { return }
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            close()
        }
    }

    private func bind() {
        guard !input.isEmpty, !model.busy else { return }
        model.request(.bind, input: input)
        input = ""
    }
}

import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class WorkspaceVerifierModel: ObservableObject {
    @Published private(set) var expanded: AuthenticatorSheetModel?

    func toggle(_ account: WorkspaceAccountItem, title: String, clipboard: AuthenticatorClipboard,
                send: @escaping (WorkspaceAuthenticatorRequest) -> Void) {
        let wasExpanded = expanded?.matches(account) == true
        collapse()
        guard !wasExpanded else { return }
        let model = AuthenticatorSheetModel(account: account, title: title, clipboard: clipboard, send: send)
        expanded = model
        model.request(.read)
    }

    func collapse() {
        guard let model = expanded else { return }
        model.dismiss()
        expanded = nil
    }

    @Published var prompt: VerificationBackupAction?
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    @Published private(set) var error: String?
    private var destination: URL?
    private var encrypted: Data?
    private var pending: UUID?

    func chooseFile(for action: VerificationBackupAction, in window: NSWindow) {
        guard pending == nil, window.attachedSheet == nil else { return }
        collapse()
        let picker: NSSavePanel
        switch action {
        case .backup:
            picker = NSSavePanel()
            picker.nameFieldStringValue = "Switchly-2FA.switchly2fa"
            picker.title = "备份验证码"
            picker.canCreateDirectories = true
        case .restore:
            let open = NSOpenPanel()
            open.canChooseDirectories = false
            open.allowsMultipleSelection = false
            open.title = "导入验证码备份"
            picker = open
        }
        if let type = UTType(filenameExtension: "switchly2fa") { picker.allowedContentTypes = [type] }
        message = nil
        error = nil
        picker.beginSheetModal(for: window) { [weak self] answer in
            guard let self, answer == .OK, let url = picker.url else { return }
            do {
                if action == .restore {
                    encrypted = try Self.readBackup(at: url)
                } else {
                    destination = url
                }
                prompt = action
            } catch { self.error = error.localizedDescription }
        }
    }

    private static func readBackup(at url: URL) throws -> Data {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize,
              (1...WorkspaceBackupRequest.maximumFileBytes).contains(size) else { throw CocoaError(.fileReadCorruptFile) }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: size + 1), data.count == size else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }

    func start(_ password: String) {
        guard let action = prompt, pending == nil else { return }
        let id = UUID()
        pending = id
        busy = true
        error = nil
        let request = WorkspaceBackupRequest(id: id, action: action, password: password, file: encrypted)
        if action == .backup, let parent = NSRunningApplication(processIdentifier: getppid()),
           parent.bundleIdentifier == "local.gpt20x.switcher" {
            NSApp.yieldActivation(to: parent)
        }
        BrowserSession.write(WorkspaceReply(kind: "verificationBackup", backup: request))
    }

    func receive(_ result: WorkspaceBackupResult) {
        guard result.id == pending else { return }
        pending = nil
        busy = false
        if let failure = result.error { error = failure; return }
        do {
            if prompt == .backup {
                guard let url = destination, let data = result.file, !data.isEmpty else { throw CocoaError(.fileWriteUnknown) }
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                try data.write(to: url, options: .atomic)
            }
            message = result.message
            cancel()
        } catch { self.error = error.localizedDescription }
    }

    func cancel() {
        guard pending == nil else { return }
        prompt = nil
        encrypted = nil
        destination = nil
        error = nil
    }
}

struct WorkspaceVerifierPage: View {
    @ObservedObject var settings: WorkspaceSettingsModel
    @ObservedObject var backup: WorkspaceVerifierModel
    let chooseFile: (VerificationBackupAction) -> Void
    let selectAccount: (WorkspaceAccountItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack { heading; Spacer(); backupButtons }
                VStack(alignment: .leading, spacing: 8) { heading; backupButtons }
            }
            .padding(.horizontal, 22).padding(.top, 20).padding(.bottom, 10)
            if let status = backup.message ?? (backup.prompt == nil ? backup.error : nil) {
                Text(status).font(.callout).foregroundStyle(.secondary).padding(.horizontal, 22)
            }
            if settings.accounts.isEmpty {
                ContentUnavailableView("暂无验证码", systemImage: "key", description: Text("添加账号以绑定验证器，或导入已有备份。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Form {
                    Section {
                        ForEach(settings.accounts) { account in
                            VStack(alignment: .leading, spacing: 8) {
                                let expanded = backup.expanded?.matches(account) == true
                                Button {
                                    selectAccount(account)
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "person.crop.circle").foregroundStyle(.secondary)
                                        Text(settings.displayName(for: account)).lineLimit(1)
                                        if account.current { CurrentAccountBadge() }
                                        Spacer(minLength: 4)
                                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                            .font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                                    }.contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityHint(expanded ? "收起验证码" : "展开验证码")
                                if expanded, let model = backup.expanded {
                                    InlineVerifier(model: model)
                                        .id(ObjectIdentifier(model))
                                }
                            }
                        }
                    }
                }.formStyle(.grouped).scrollContentBackground(.hidden)
            }
        }
        .frame(maxWidth: 740).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityIdentifier("switchly.workspace.verifier")
        .sheet(item: $backup.prompt, onDismiss: { backup.cancel() }) { action in
            VerificationBackupPassword(backup: backup, action: action)
        }
    }

    private var heading: some View { Text("2FA 验证码").font(.title2.weight(.semibold)) }
    private var backupButtons: some View {
        HStack {
            Button("导入备份…") { chooseFile(.restore) }
            Button("备份…") { chooseFile(.backup) }.disabled(settings.accounts.isEmpty)
        }.disabled(backup.busy)
    }
}

private typealias VerifierState<Value> = SwiftUI.State<Value>

private struct InlineVerifier: View {
    @ObservedObject var model: AuthenticatorSheetModel
    @VerifierState private var input = ""
    @VerifierState private var confirmingRemoval = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.busy {
                ProgressView().controlSize(.small)
            } else if model.isBound == false {
                SecureField("设置密钥或 otpauth 链接", text: $input)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { bind() }
                Button("绑定验证码", action: bind).disabled(input.isEmpty)
            } else if let code = model.code, let end = model.expiresAt {
                TimelineView(.periodic(from: .now, by: 1)) { tick in
                    let seconds = max(0, Int(ceil(end.timeIntervalSince(tick.date))))
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(seconds > 0 ? code : "—")
                            .font(.system(size: 27, weight: .semibold, design: .monospaced))
                            .lineLimit(1).minimumScaleFactor(0.7).privacySensitive()
                        Text("\(seconds) 秒").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .onChange(of: seconds, initial: true) { _, value in
                        if value == 0 { model.refresh(at: .now) }
                    }
                }
                HStack(spacing: 12) {
                    Button(model.copied ? "已复制" : "复制验证码", action: model.copy)
                    Button("解除绑定…", role: .destructive) { confirmingRemoval = true }
                }
            }
            if let error = model.error {
                Text(error).font(.callout).foregroundStyle(.red)
                if model.isBound != false { Button("重试") { model.request(.read) } }
            }
        }
        .padding(.vertical, 4)
        .alert("解除此账号在 Switchly 中的验证器绑定？", isPresented: $confirmingRemoval) {
            Button("解除绑定", role: .destructive) { model.request(.remove) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("ChatGPT 仍会要求验证。请确认你已保留其他验证方式。")
        }
        .onDisappear { input = "" }
    }

    private func bind() {
        guard !input.isEmpty, !model.busy else { return }
        model.request(.bind, input: input)
        input = ""
    }
}

private struct VerificationBackupPassword: View {
    @ObservedObject var backup: WorkspaceVerifierModel
    let action: VerificationBackupAction
    @VerifierState private var password = ""
    @VerifierState private var confirmation = ""
    @FocusState private var focus: Bool

    private var valid: Bool {
        !password.isEmpty && password.utf8.count <= 512 &&
            (action == .restore || (password.trimmingCharacters(in: .whitespacesAndNewlines).count >= 12 && password == confirmation))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(action == .backup ? "加密备份验证码" : "导入验证码备份").font(.headline)
            if action == .backup { Text("用此密码恢复所有已绑定的验证器。").font(.callout).foregroundStyle(.secondary) }
            SecureField(action == .backup ? "备份密码（至少 12 个字符）" : "备份密码", text: $password)
                .focused($focus)
            if action == .backup { SecureField("再次输入密码", text: $confirmation) }
            if let error = backup.error { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                if backup.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消", action: backup.cancel).keyboardShortcut(.cancelAction)
                Button(action == .backup ? "备份" : "导入") {
                    backup.start(password)
                    password = ""
                    confirmation = ""
                }.keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }
        .textFieldStyle(.roundedBorder).disabled(backup.busy)
        .padding(20).frame(width: 370).interactiveDismissDisabled(backup.busy)
        .onAppear { focus = true }
    }
}

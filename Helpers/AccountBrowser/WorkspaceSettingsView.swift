import AppKit
import SwiftUI

@MainActor
final class WorkspaceSettingsModel: ObservableObject {
    enum Pane: String { case display, accounts, remote, updates }
    @Published var remote = RemoteSettingsState()
    @Published var loginItem: LoginItemState?
    var setLoginItem: (Bool) -> Void = { _ in }
    var showLoginItems: () -> Void = {}
    var pair: (String, String, String?) -> Void = { _, _, _ in }
    var pairWatch: (String, String, String) -> Void = { _, _, _ in }
    var approveWatch: (String) -> Void = { _ in }
    var revealRelayFile: () -> Void = {}
    var revoke: (String?) -> Void = { _ in }
    var rename: (String, String) -> Void = { _, _ in }
    var setDesktopTasks: (Bool) -> Void = { _ in }
    var setDesktopAnswers: (Bool) -> Void = { _ in }

    @Published var pane: Pane = .display
    @Published var preferences = WorkspaceSettingsPreferences()
    @Published var accounts = [WorkspaceAccountItem]()
    @Published var busy = false
    @Published var update = UpdateState()
    @Published var removalNotice: String?
    let audit = WebLoginAudit()
    var change: (WorkspaceSettingChange) -> Void = { _ in }
    var checkForUpdates: () -> Void = {}
    var installUpdate: () -> Void = {}
    var showAccessibility: () -> Void = {}
    var remove: (Int) -> Void = { _ in }
    var showAuthenticator: (WorkspaceAccountItem) -> Void = { _ in }
    var openWebAccount: (WorkspaceAccountItem, Bool) -> Void = { _, _ in }

    func binding<Value>(_ key: KeyPath<WorkspaceSettingsPreferences, Value>,
                        change makeChange: @escaping (Value) -> WorkspaceSettingChange) -> Binding<Value> {
        Binding(get: { self.preferences[keyPath: key] }, set: { self.set(makeChange($0)) })
    }

    func set(_ edit: WorkspaceSettingChange) {
        var updated = preferences
        guard updated.apply(edit) else { return }
        preferences = updated
        change(edit)
    }

    func displayName(for account: WorkspaceAccountItem) -> String {
        preferences.hideAccountAddresses ? "账号 " + String(format: "%02d", account.id) : account.title
    }
}

private typealias SettingsState<Value> = SwiftUI.State<Value>

struct WorkspaceSettingsView: View {
    @ObservedObject var model: WorkspaceSettingsModel
    @SettingsState private var removal: WorkspaceAccountItem?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("设置").font(.title2.weight(.semibold))
                Spacer()
                Picker("设置分类", selection: $model.pane) {
                    Text("显示").tag(WorkspaceSettingsModel.Pane.display)
                    Text("账号").tag(WorkspaceSettingsModel.Pane.accounts)
                    Text("手机控制").tag(WorkspaceSettingsModel.Pane.remote)
                    Text("更新").tag(WorkspaceSettingsModel.Pane.updates)
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
                .accessibilityLabel("设置分类")
            }
            .padding(.horizontal, 22).padding(.top, 20)
            Form {
                switch model.pane {
                case .display: displaySections
                case .accounts: accountSection
                case .remote: RemoteSettingsView(model: model)
                case .updates: updateSection
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
        .frame(maxWidth: 740)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityIdentifier("gpt20x.workspace.settings")
        .alert("从 Switchly 移除账号？", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), presenting: removal) { account in
            Button("移除", role: .destructive) {
                guard canRemove(account) else { return }
                model.remove(account.id)
            }.disabled(!canRemove(account))
            Button("取消", role: .cancel) {}
        } message: { account in
            Text("将清除 \(model.displayName(for: account)) 在 Switchly 中的授权、网页数据、用量缓存及验证器密钥。请先备份验证器密钥。不会注销 ChatGPT 账号或关闭双重验证。")
        }
    }

    @ViewBuilder private var updateSection: some View {
        let update = model.update
        Section {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 48, height: 48).accessibilityHidden(true)
                if update.installing {
                    UpdateProgressView(update: update)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Switchly \(update.currentVersion)").font(.headline)
                        if let version = update.availableVersion {
                            Text("新版本 \(version)").foregroundStyle(.secondary)
                        }
                        if let message = update.message {
                            Text(message).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if update.checking {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("检查更新", action: model.checkForUpdates)
                        if update.availableVersion != nil {
                            Button("更新并重启", action: model.installUpdate)
                                .buttonStyle(.borderedProminent)
                                .disabled(model.busy)
                        }
                    }
                }
            }
            .padding(.vertical, 4)
            Toggle("自动检查更新", isOn: model.binding(\.automaticallyCheckUpdates, change: WorkspaceSettingChange.automaticallyCheckUpdates))
            if let date = update.lastChecked {
                LabeledContent("上次检查", value: date.formatted(date: .abbreviated, time: .shortened))
            }
        }
    }

    @ViewBuilder private var displaySections: some View {
        if let loginItem = model.loginItem {
            Section {
                Toggle("登录时自动启动 Switchly", isOn: Binding(
                    get: { model.loginItem?.status == .enabled }, set: { model.setLoginItem($0) }
                ))
                .disabled(loginItem.status == .unavailable)
                if let message = loginItem.message {
                    HStack {
                        Text(message).foregroundStyle(.secondary)
                        Spacer()
                        if loginItem.status == .requiresApproval {
                            Button("取消登记") { model.setLoginItem(false) }
                        }
                        Button("打开登录项", action: model.showLoginItems)
                    }
                }
            }
        }
        Section {
            Picker("菜单栏显示", selection: model.binding(\.statusBarContent, change: WorkspaceSettingChange.statusBarContent)) {
                ForEach(StatusBarContent.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .help("账号内容显示头像和剩余额度。当前状态优先显示待处理事项和进行中的任务。")
            Picker("额度周期", selection: model.binding(\.quotaPeriod, change: WorkspaceSettingChange.quotaPeriod)) {
                ForEach(QuotaPeriod.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            Toggle("显示下次重置时间", isOn: model.binding(\.showResetTime, change: WorkspaceSettingChange.showResetTime))
            Toggle("显示到期日期", isOn: model.binding(\.showExpiryDate, change: WorkspaceSettingChange.showExpiryDate))
        }
        Section {
            Toggle("当前登录置顶", isOn: model.binding(\.currentAccountFirst, change: WorkspaceSettingChange.currentAccountFirst))
            Toggle("显示账号头像", isOn: model.binding(\.showAccountAvatars, change: WorkspaceSettingChange.showAccountAvatars))
            Toggle("显示会员档位", isOn: model.binding(\.showAccountPlan, change: WorkspaceSettingChange.showAccountPlan))
            Toggle("隐藏头像和邮箱", isOn: model.binding(\.hideAccountAddresses, change: WorkspaceSettingChange.hideAccountAddresses))
        }
    }

    private func canRemove(_ account: WorkspaceAccountItem) -> Bool {
        !model.busy && model.accounts.contains {
            $0.id == account.id && $0.profile == account.profile && $0.email == account.email
        }
    }

    @ViewBuilder private var accountSection: some View {
        Section {
            Toggle("任务因额度用尽中断时，自动切换账号并打开原会话",
                   isOn: model.binding(\.switchOnQuotaStop, change: WorkspaceSettingChange.switchOnQuotaStop))
                .help("自动切换会重开 ChatGPT，未发送的文字和附件可能丢失。")
            Toggle("切换后继续正在执行的本地对话",
                   isOn: model.binding(\.resumeAfterSwitch, change: WorkspaceSettingChange.resumeAfterSwitch))
                .help("使用辅助功能逐个点按 ChatGPT 的「继续」，最后回到原会话。")
                .disabled(model.busy)
            Button("辅助功能设置…", action: model.showAccessibility)
                .help("用于继续 ChatGPT 任务和从手机回答桌面提问。")
        }
        if model.accounts.isEmpty {
            ContentUnavailableView("暂无账号", systemImage: "person.2")
        } else {
            WebLoginCheckSection(model: model, audit: model.audit)
            Section("账号（\(model.accounts.count)）") {
                ForEach(model.accounts) { account in accountRow(account) }
            }
        }
        if let notice = model.removalNotice {
            Text(notice).foregroundStyle(.secondary)
        }
    }

    private func accountRow(_ account: WorkspaceAccountItem) -> some View {
        let name = model.displayName(for: account)
        let number = "账号 " + String(format: "%02d", account.id)
        let detail = [model.preferences.hideAccountAddresses ? nil : number, account.planLabel].compactMap { $0 }.joined(separator: " · ")
        return HStack(spacing: 10) {
            avatar(account)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 6) {
                    if account.authorizationExpired == true {
                        Label("授权失效", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.bold()).foregroundStyle(.red).fixedSize()
                    }
                    if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
            }
            if account.current { CurrentAccountBadge() }
            Spacer()
            Button("验证码…") { model.showAuthenticator(account) }
                .accessibilityLabel(name + " 的验证码")
            Button("移除…", role: .destructive) { removal = account }
                .accessibilityLabel("移除 " + name).disabled(model.busy)
        }
        .padding(.vertical, 3)
    }

    private func avatar(_ account: WorkspaceAccountItem) -> some View {
        Group {
            if !model.preferences.hideAccountAddresses,
               let image = account.photo.flatMap(NSImage.init(data:)) ?? account.badge?.image() {
                Image(nsImage: image).resizable().scaledToFill().clipShape(Circle())
            } else {
                Image(systemName: "person.crop.circle.fill")
                    .resizable().scaledToFit().foregroundStyle(.secondary)
            }
        }
        .frame(width: 28, height: 28).accessibilityHidden(true)
    }
}

private struct WebLoginCheckSection: View {
    @ObservedObject var model: WorkspaceSettingsModel
    @ObservedObject var audit: WebLoginAudit
    @SettingsState private var showUnconfirmed = false

    var body: some View {
        Section("网页登录") {
            HStack {
                if audit.running {
                    ProgressView().controlSize(.small)
                    Text("正在核对 \(audit.completed) / \(audit.total)").monospacedDigit()
                } else if audit.hasRun {
                    let count = model.accounts.filter { audit.results[$0.id] == .online }.count
                    Text("已确认登录 \(count) / \(model.accounts.count)").monospacedDigit()
                }
                Spacer()
                Button("核对全部网页登录") { audit.start(model.accounts) }
                    .disabled(audit.running || model.busy)
            }
            ForEach(model.accounts.filter { audit.results[$0.id] == .needsLogin }) { entry in
                HStack {
                    Text(model.displayName(for: entry)).lineLimit(1)
                    Spacer()
                    Button("重新登录") { model.openWebAccount(entry, true) }
                        .accessibilityLabel("重新登录 " + model.displayName(for: entry))
                        .disabled(model.busy)
                }
            }
            let unsettled = model.accounts.filter {
                audit.results[$0.id] == .mismatch || audit.results[$0.id] == .unconfirmed
            }
            if !unsettled.isEmpty {
                DisclosureGroup("待确认（\(unsettled.count)）", isExpanded: $showUnconfirmed) {
                    ForEach(unsettled) { entry in
                        HStack {
                            Text(model.displayName(for: entry)).lineLimit(1)
                            if audit.results[entry.id] == .mismatch {
                                Text("账号不符").foregroundStyle(.secondary)
                                Spacer()
                                Button("查看网页版") { model.openWebAccount(entry, false) }
                            } else {
                                if let reason = audit.reasons[entry.id] {
                                    Text(reason).font(.callout).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("重试") { audit.retry(entry) }
                            }
                        }.disabled(audit.running || model.busy)
                    }
                }
            }
        }
    }
}

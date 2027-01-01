import AppKit
import CoreImage
import SwiftUI
import UniformTypeIdentifiers

private typealias MobileState<Value> = SwiftUI.State<Value>

struct RemoteSettingsView: View {
    @ObservedObject var model: WorkspaceSettingsModel
    @MobileState private var host = ""
    @MobileState private var imported: RelayConfiguration?
    @MobileState private var showWatch = false
    @MobileState private var watchCode = ""
    @MobileState private var copied = false
    @MobileState private var issue = ""
    @MobileState private var editingRelay = false
    @FocusState private var editingAddress: Bool

    private func changeHost(_ value: String) {
        if host != value { imported = nil }
        host = value
        issue = ""
        editingRelay = true
    }

    private func pair(replacing id: String? = nil, watch: Bool = false) {
        do {
            let remote = model.remote
            let address = remote.relayLocked ? remote.host : host
            let config = try RelayConfiguration(host: address,
                token: !remote.relayLocked && imported?.host == address ? imported?.token ?? "" : "")
            issue = ""
            editingRelay = false
            if watch {
                model.pairWatch(config.host, config.token, watchCode)
                watchCode = ""
                showWatch = false
            } else { model.pair(config.host, config.token, id) }
            imported = nil
        } catch {
            issue = error.localizedDescription
            editingAddress = true
        }
    }

    private func chooseRelay() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.json]
        picker.message = "选择受信任的中继配置文件 relay.json"
        picker.prompt = "导入"
        picker.begin { result in
            guard result == .OK, let url = picker.url else { return }
            do {
                let config = try RelayConfiguration.read(url)
                host = config.host
                imported = config
                issue = ""
                editingRelay = true
            } catch {
                issue = error.localizedDescription
            }
        }
    }

    var body: some View {
        let remote = model.remote
        Section {
            HStack {
                Label("手机与手表", systemImage: "applewatch.radiowaves.left.and.right")
                Spacer()
                if remote.connectingRelay && remote.watchCheck == nil {
                    ProgressView().controlSize(.small)
                }
                if !remote.status.isEmpty && issue.isEmpty && (!editingRelay || remote.pairing) {
                    Text(remote.status)
                        .foregroundStyle(remote.pairing ? Color.secondary : Color.orange)
                        .multilineTextAlignment(.trailing)
                } else if remote.paired {
                    Text("\(remote.devices.filter(\.online).count) 台在线").foregroundStyle(.secondary)
                }
            }
            .onAppear { if !editingRelay { host = remote.host.isEmpty ? RelayConfiguration.defaultHost : remote.host } }
            .onChange(of: remote.host) { _, value in
                if !editingRelay || remote.relayLocked { host = value; imported = nil }
            }
            if remote.relayLocked || remote.pairing {
                LabeledContent("中继服务器", value: remote.host).textSelection(.enabled)
            } else {
                TextField("中继服务器", text: Binding(get: { host }, set: changeHost),
                          prompt: Text(RelayConfiguration.defaultHost))
                    .disableAutocorrection(true).focused($editingAddress)
                    .onSubmit { pair() }
            }
            if let check = remote.watchCheck {
                VStack(spacing: 10) {
                    Text("核对手表上的 6 位数字")
                    Text(check).font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                    HStack {
                        Button("不一致，取消") { model.revoke(nil) }
                        Button("数字一致，配对") { model.approveWatch(check) }.buttonStyle(.borderedProminent)
                    }
                }.frame(maxWidth: .infinity)
            } else if remote.connectingRelay {
                Button("取消") { model.revoke(nil) }
            } else if !remote.pairing {
                HStack {
                    Button(remote.paired ? "添加设备" : "生成配对码") { pair() }
                        .buttonStyle(.borderedProminent)
                    Button("配对手表") {
                        withAnimation(.spring(duration: 0.35, bounce: 0.24)) { showWatch.toggle() }
                        watchCode = ""
                    }
                    if !remote.relayLocked {
                        if host != RelayConfiguration.defaultHost {
                            Button("使用默认地址") { changeHost(RelayConfiguration.defaultHost) }
                        }
                        Button("导入中继配置…", action: chooseRelay)
                    }
                    if remote.hasRelayFile {
                        Button("显示配置文件") {
                            issue = ""
                            editingRelay = false
                            model.revealRelayFile()
                        }
                    }
                }
                if showWatch {
                    HStack {
                        TextField("手表显示的 8 位配对码", text: $watchCode)
                            .textFieldStyle(.roundedBorder)
                            .monospacedDigit()
                            .onChange(of: watchCode) { _, next in
                                watchCode = String(next.filter { $0.isASCII && $0.isNumber }.prefix(8))
                            }
                            .onSubmit { if watchCode.count == 8 { pair(watch: true) } }
                        Button("连接手表") { pair(watch: true) }.disabled(watchCode.count != 8)
                    }
                    Text("在手表打开 Switchly，选择配对。请使用相同的中继地址。")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if !issue.isEmpty || (!remote.relayLocked && !showWatch) {
                    HStack {
                        if issue.isEmpty {
                            Text("生成配对码后，用手机扫码连接。")
                        } else {
                            Label(issue, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                        }
                        Spacer()
                        Link("配置说明", destination: URL(string: "https://github.com/AntonVanke/Switchly/blob/main/Remote/README.md")!)
                    }.font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        if let link = remote.pairingURL {
            Section {
                VStack(spacing: 10) {
                    if let image = Self.code(link) {
                        Image(nsImage: image).interpolation(.none).resizable()
                            .frame(width: 194, height: 194).padding(11)
                            .background(.white, in: RoundedRectangle(cornerRadius: 12))
                            .accessibilityLabel("手机配对二维码")
                    }
                    if let id = remote.pairingDevice, let device = remote.devices.first(where: { $0.id == id }) {
                        Text("重新配对「\(device.name)」").font(.headline)
                        Text("在新版 App 的「设置 → 重新配对」扫码，保留手机草稿和缓存。5 分钟内有效。")
                            .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    } else {
                        Text("每台设备单独扫码，5 分钟内有效").foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("取消") { model.revoke(nil) }
                        Button(copied ? "已复制" : "复制配对链接") {
                            let board = NSPasteboard.general
                            board.clearContents()
                            copied = board.setString(link, forType: .string)
                            let count = board.changeCount
                            Task { @MainActor in
                                try? await Task.sleep(for: .seconds(2))
                                copied = false
                                try? await Task.sleep(for: .seconds(58))
                                if board.changeCount == count { board.clearContents() }
                            }
                        }
                    }
                }.frame(maxWidth: .infinity)
            }
        }
        if remote.paired {
            Section("设备（\(remote.devices.count)）") {
                ForEach(remote.devices) { device in
                    RemoteDeviceRow(model: model, device: device) { pair(replacing: device.id) }
                }
            }
        } else {
            Section {
                Text("手机和手表可分别连接 Mac。仅使用你信任的中继服务器。")
                    .foregroundStyle(.secondary)
            }
        }
        Section {
            if remote.devices.contains(where: { $0.isWatch == true }) {
                Text("以下权限也适用于已配对的手表。").font(.callout).foregroundStyle(.secondary)
            }
            Toggle("允许手机操作桌面对话",
                   isOn: Binding(get: { model.remote.desktopTasksEnabled }, set: { model.setDesktopTasks($0) }))
            Toggle("允许手机操作桌面提问卡片",
                   isOn: Binding(get: { model.remote.desktopAnswersEnabled }, set: { model.setDesktopAnswers($0) }))
            if remote.desktopAnswersEnabled || remote.desktopTasksEnabled {
                let allowed = remote.accessibilityTrusted == true
                HStack {
                    Label(allowed ? "辅助功能已生效" : "当前版本未获得辅助功能权限",
                          systemImage: allowed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(allowed ? Color.green : Color.orange)
                    Spacer()
                    if !allowed { Button("辅助功能设置…", action: model.showAccessibility) }
                }
                Text(allowed ? "发送、跟随和引导会使用已打开的 ChatGPT 输入框，并将窗口带到前台。回答提问需显示第一题。"
                             : "若开关已开启，请在辅助功能列表移除旧的 Switchly，重新添加「应用程序」中的 Switchly 并开启。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private static func code(_ link: String) -> NSImage? {
        guard let qr = CIFilter(name: "CIQRCodeGenerator", parameters: [
            "inputMessage": Data(link.utf8), "inputCorrectionLevel": "M"
        ])?.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(qr, from: qr.extent) else { return nil }
        return NSImage(cgImage: cg, size: qr.extent.size)
    }
}

private struct RemoteDeviceRow: View {
    let model: WorkspaceSettingsModel
    let device: RemoteDeviceState
    let relink: () -> Void
    @MobileState private var confirming = false
    @MobileState private var editing = false
    @MobileState private var name = ""

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(device.online ? Color.green : .secondary.opacity(0.5)).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    if device.isWatch == true { Image(systemName: "applewatch").accessibilityLabel("手表") }
                    Text(device.name).lineLimit(1)
                }
                HStack {
                    Text(device.online ? "在线" : device.status)
                    if !device.online, let seen = device.lastSeen {
                        Text("上次在线 \(seen.formatted(date: .abbreviated, time: .shortened))")
                    }
                }.font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if device.isWatch != true && device.needsPairing == true && !model.remote.pairing {
                Button("重新配对", action: relink).buttonStyle(.borderedProminent)
            }
            Menu {
                if device.isWatch != true && !device.online && device.needsPairing != true && !model.remote.pairing {
                    Button("重新配对…", action: relink)
                }
                Button("重命名…") { name = device.name; editing = true }
                Button("移除设备…", role: .destructive) { confirming = true }
            } label: {
                Image(systemName: "ellipsis.circle").accessibilityLabel("管理设备")
            }.menuStyle(.borderlessButton).fixedSize()
        }
        .alert("重命名设备", isPresented: $editing) {
            TextField("设备名称", text: $name)
            Button("取消", role: .cancel) {}
            Button("保存") { model.rename(device.id, name) }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog("移除「\(device.name)」？", isPresented: $confirming, titleVisibility: .visible) {
            Button("移除设备", role: .destructive) { model.revoke(device.id) }
        }
    }
}

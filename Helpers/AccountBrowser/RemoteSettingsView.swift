import AppKit
import CoreImage
import SwiftUI

private typealias MobileState<Value> = SwiftUI.State<Value>

struct RemoteSettingsView: View {
    @ObservedObject var model: WorkspaceSettingsModel
    @MobileState private var host = ""
    @MobileState private var token = ""
    @MobileState private var copied = false

    private func pair(replacing id: String? = nil) {
        model.pair(model.remote.paired && !model.remote.host.isEmpty ? model.remote.host : host, token, id)
        token = ""
    }

    var body: some View {
        let remote = model.remote
        Section {
            HStack {
                Label("手机控制", systemImage: "iphone")
                Spacer()
                if !remote.status.isEmpty {
                    Text(remote.status).foregroundStyle(.secondary)
                } else if remote.paired {
                    Text("\(remote.devices.filter(\.online).count) 台在线").foregroundStyle(.secondary)
                }
            }
            .onAppear { if host.isEmpty { host = model.remote.host } }
            .onChange(of: remote.host) { _, value in if host.isEmpty { host = value } }
            if remote.paired && !remote.host.isEmpty || remote.pairingURL != nil {
                LabeledContent("中继服务器", value: remote.host)
            } else {
                TextField("中继服务器", text: $host, prompt: Text("switchly.example.com"))
                    .disableAutocorrection(true)
            }
            if remote.pairingURL == nil && remote.devices.allSatisfy({ $0.needsPairing == true }) {
                SecureField("中继访问令牌", text: $token, prompt: Text("选填"))
            }
            if remote.pairingURL == nil {
                Button(remote.paired ? "添加设备" : "生成配对码") {
                    pair()
                }.disabled(host.isEmpty).buttonStyle(.borderedProminent)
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
                Text("配对后，手机可查看本机 Codex 对话、提交任务、回应审批和切换账号。仅使用你信任的中继服务器。")
                    .foregroundStyle(.secondary)
            }
        }
        Section {
            Toggle("允许手机引导、停止和继续桌面任务",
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
                Text(allowed ? "引导、停止和继续桌面任务需在 Mac 打开原对话，回答提问需前台显示第一题。"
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
                Text(device.name).lineLimit(1)
                HStack {
                    Text(device.online ? "在线" : device.status)
                    if !device.online, let seen = device.lastSeen {
                        Text("上次在线 \(seen.formatted(date: .abbreviated, time: .shortened))")
                    }
                }.font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if device.needsPairing == true && model.remote.pairingURL == nil {
                Button("重新配对", action: relink).buttonStyle(.borderedProminent)
            }
            Menu {
                if !device.online && device.needsPairing != true && model.remote.pairingURL == nil {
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

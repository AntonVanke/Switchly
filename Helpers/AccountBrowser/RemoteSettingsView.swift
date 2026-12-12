import AppKit
import CoreImage
import SwiftUI

private typealias MobileState<Value> = SwiftUI.State<Value>

struct RemoteSettingsView: View {
    @ObservedObject var model: WorkspaceSettingsModel
    @MobileState private var host = ""
    @MobileState private var token = ""
    @MobileState private var copied = false
    @MobileState private var confirm = false

    var body: some View {
        let remote = model.remote
        Section {
            HStack {
                Label("手机控制", systemImage: "iphone")
                Spacer()
                Text(remote.status).foregroundStyle(.secondary)
            }
            .onAppear { if host.isEmpty { host = model.remote.host } }
            .onChange(of: remote.host) { _, value in if host.isEmpty { host = value } }
            if remote.paired || remote.pairingURL != nil {
                LabeledContent("中继服务器", value: remote.host)
            } else {
                TextField("中继服务器", text: $host, prompt: Text("switchly.example.com"))
                    .disableAutocorrection(true)
                SecureField("中继访问令牌", text: $token, prompt: Text("选填"))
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
                    Text("用手机扫码配对，5 分钟内有效。").foregroundStyle(.secondary)
                    HStack {
                        Button("取消配对", action: model.revoke)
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
        } else if remote.paired {
            Section {
                Button("解除手机配对", role: .destructive) { confirm = true }
                    .confirmationDialog("解除手机配对？", isPresented: $confirm) {
                        Button("解除配对", role: .destructive) { model.revoke() }
                    }
            }
        } else {
            Section {
                Text("配对后，手机可查看本机 Codex 对话、提交任务、回应审批和切换账号。仅使用你信任的中继服务器。")
                    .foregroundStyle(.secondary)
                Button("生成配对码") {
                    model.pair(host, token)
                    token = ""
                }.disabled(host.isEmpty).buttonStyle(.borderedProminent)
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

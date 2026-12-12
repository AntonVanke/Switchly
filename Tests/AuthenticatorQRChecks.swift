import AppKit
import CoreImage
import WebKit

@main
struct AuthenticatorQRChecks {
    static let email = "demo@example.invalid"
    static let fixture = "otpauth://totp/OpenAI:demo%40example.invalid?issuer=OpenAI&secret=JBSWY3DPEHPK3PXP"

    static func image(_ text: String) -> CGImage {
        let generator = CIFilter(name: "CIQRCodeGenerator")!
        generator.setValue(Data(text.utf8), forKey: "inputMessage")
        generator.setValue("M", forKey: "inputCorrectionLevel")
        let qr = generator.outputImage!.transformed(by: .init(scaleX: 5, y: 5))
        return CIContext(options: [.useSoftwareRenderer: true]).createCGImage(qr, from: qr.extent)!
    }

    static func canvas(_ inputs: [String]) -> CGImage {
        let width = inputs.count * 320
        let ctx = CGContext(data: nil, width: width, height: 320, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: 320))
        ctx.interpolationQuality = .none
        for (index, input) in inputs.enumerated() {
            let qr = image(input)
            ctx.draw(qr, in: CGRect(x: 32 + index * 320, y: 32, width: 256, height: 256))
        }
        return ctx.makeImage()!
    }

    static func rejects(_ work: () throws -> AccountQRCode) {
        do { _ = try work(); fatalError("Unexpectedly accepted test input") } catch {}
    }

    @MainActor
    static func main() async throws {
        for path in ["https://chatgpt.com/#settings/Security", "https://chatgpt.com/settings/security",
                     "https://chatgpt.com/c/00000000-0000-0000-0000-000000000007#settings/Security",
                     "https://chatgpt.com/#settings/Security/MFA"] {
            precondition(AccountQRCode.allows(URL(string: path)))
        }
        for path in ["https://chatgpt.com/c/123#settings/Security", "https://chatgpt.com/#settings/General",
                     "https://auth.openai.com/mfa-challenge", "http://chatgpt.com/#settings/security",
                     "https://someone@chatgpt.com/#settings/security", "https://chatgpt.com:444/#settings/security",
                     "https://chatgpt.com.example.org/#settings/security", "https://chatgpt.com/?p=settings/security"] {
            precondition(!AccountQRCode.allows(URL(string: path)))
        }
        let selected = try AccountQRCode.recognize(canvas([fixture]), at: .init(x: 0.5, y: 0.5), email: email)
        precondition(selected.issuer == "OpenAI" && selected.input == fixture)
        rejects { try AccountQRCode.recognize(canvas([fixture]), at: .zero, email: email) }
        rejects { try AccountQRCode.recognize(canvas([fixture, fixture.replacingOccurrences(of: "demo%", with: "another%")]), at: nil, email: email) }
        for candidate in [fixture.replacingOccurrences(of: "OpenAI", with: "Other"),
                          fixture.replacingOccurrences(of: "demo%", with: "wrong%"),
                          fixture.replacingOccurrences(of: "totp", with: "hotp"),
                          fixture.replacingOccurrences(of: "issuer=OpenAI", with: "issuer=Other"),
                          fixture + "&issuer=OpenAI", fixture + "&secret=SECOND",
                          "otpauth://totp/demo%40example.invalid?secret=TEST", "https://example.invalid/setup"] {
            rejects { try AccountQRCode(payload: candidate, email: email) }
        }

        // WebKit's crop uses view coordinates. Only the selected quadrant contains this synthetic QR.
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 720, height: 420), configuration: config)
        let bitmap = NSBitmapImageRep(cgImage: canvas([fixture]))
        let png = bitmap.representation(using: .png, properties: [:])!.base64EncodedString()
        let html = """
        <body style="margin:0"><article style="position:absolute;inset:0">Conversation</article>
        <section role="dialog" style="position:absolute;top:10px;left:360px;width:300px;height:400px;background:white">
        <div id="test-content-Security" role="tabpanel" style="width:100%;height:100%"><img style="position:absolute;top:10px;left:20px;width:260px;height:260px"
        src="data:image/png;base64,\(png)"></div></section></body>
        """
        web.loadHTMLString(html, baseURL: nil)
        let deadline = ContinuousClock.now + .seconds(10)
        while web.isLoading && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        let top = NSView(frame: web.frame)
        top.addSubview(web)
        let overlay = FlippedView(frame: web.frame)
        top.addSubview(overlay)
        let size = web.frame.size
        let unnamed = try await AccountQRCode.singleSetupGraphic(in: web, size: size)
        precondition(unnamed == nil)
        _ = try await web.evaluateJavaScript("""
            const panel = document.querySelector('[role=tabpanel]');
            const heading = document.createElement('h2');
            heading.textContent = 'Set up authenticator app';
            heading.style = 'position:absolute;bottom:0';
            panel.append(heading);
            """)
        let inlineGraphic = try await AccountQRCode.singleSetupGraphic(in: web, size: size)
        precondition(inlineGraphic == CGRect(x: 380, y: 20, width: 260, height: 260))
        _ = try await web.evaluateJavaScript("""
            const second = panel.querySelector('img').cloneNode();
            second.style = 'position:absolute;top:290px;left:5px;width:70px;height:70px';
            panel.append(second);
            """)
        let ambiguous = try await AccountQRCode.singleSetupGraphic(in: web, size: size)
        precondition(ambiguous == nil)
        _ = try await web.evaluateJavaScript("""
            second.remove();
            const setup = document.createElement('div');
            setup.setAttribute('role','dialog');
            setup.style='position:absolute;top:10px;left:360px;width:300px;height:400px;background:white';
            document.body.append(setup);
            setup.append(heading, panel.querySelector('img'));
            """)
        let modalGraphic = try await AccountQRCode.singleSetupGraphic(in: web, size: size)
        precondition(modalGraphic == inlineGraphic)
        let surface = try await AccountQRCode.settingsSurface(in: web, at: CGPoint(x: 480, y: 80), size: web.frame.size)
        precondition(surface.contains(CGRect(x: 380, y: 20, width: 260, height: 260)))
        do {
            _ = try await AccountQRCode.settingsSurface(in: web, at: CGPoint(x: 30, y: 80), size: web.frame.size)
            fatalError("Accepted the conversation outside of the selected settings surface")
        } catch AccountQRCode.Failure.wrongPage {}
        let crop = WKSnapshotConfiguration()
        crop.rect = overlay.convert(modalGraphic!, to: web)
        let shot = try await web.takeSnapshot(configuration: crop)
        let right = try AccountQRCode.recognize(shot.cgImage(forProposedRect: nil, context: nil, hints: nil)!,
                                                at: .init(x: 0.5, y: 0.5), email: email)
        precondition(right.input == fixture)
        crop.rect = overlay.convert(CGRect(x: 30, y: 20, width: 260, height: 260), to: web)
        let blank = try await web.takeSnapshot(configuration: crop)
        rejects { try AccountQRCode.recognize(blank.cgImage(forProposedRect: nil, context: nil, hints: nil)!, at: nil, email: email) }
        print("Authenticator QR checks passed: one-click inline and dialog enrollment, ambiguous and unnamed surfaces, issuer and account, WebKit crop and manual selection.")
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

import AppKit
import CryptoKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AccountAvatars {
    static let shared = AccountAvatars()

    let appIcon: NSImage
    private let session: URLSession
    private let directory: URL
    private let cache = NSCache<NSURL, NSImage>()
    private let failures = NSCache<NSURL, NSDate>()
    private var loads: [URL: Task<NSImage?, Never>] = [:]

    init(directory: URL = URL.cachesDirectory.appending(path: "GPT20X/Avatars", directoryHint: .isDirectory)) {
        self.directory = directory
        let workspace = NSWorkspace.shared
        let candidates = [
            URL(fileURLWithPath: "/Applications/ChatGPT.app"),
            workspace.urlForApplication(withBundleIdentifier: "com.openai.chat"),
            workspace.urlForApplication(withBundleIdentifier: "com.openai.codex")
        ].compactMap { $0 }
        let installed = candidates.first { url in
            guard let bundle = Bundle(url: url),
                  ["com.openai.chat", "com.openai.codex"].contains(bundle.bundleIdentifier) else { return false }
            return bundle.bundleIdentifier == "com.openai.chat" || url.lastPathComponent == "ChatGPT.app" ||
                bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String == "ChatGPT"
        }
        appIcon = installed.map { workspace.icon(forFile: $0.path) } ??
            NSImage(systemSymbolName: "person.crop.circle", accessibilityDescription: "账号") ??
            NSImage(size: NSSize(width: 18, height: 18))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 10
        configuration.httpMaximumConnectionsPerHost = 2
        session = URLSession(configuration: configuration, delegate: AvatarNetworkPolicy(), delegateQueue: nil)
        cache.countLimit = 80
        failures.countLimit = 80
    }

    private func file(for url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        return directory.appendingPathComponent(digest.map { String(format: "%02x", $0) }.joined() + ".png")
    }

    func cachedImage(for url: URL?) -> NSImage? {
        guard let url, Self.accepts(url) else { return nil }
        if let existing = cache.object(forKey: url as NSURL) { return existing }
        return NSImage(contentsOf: file(for: url))
    }

    func removeCachedImage(for url: URL) {
        loads[url]?.cancel()
        cache.removeObject(forKey: url as NSURL)
        failures.removeObject(forKey: url as NSURL)
        try? FileManager.default.removeItem(at: file(for: url))
    }

    func image(for url: URL?) async -> NSImage? {
        guard let url, Self.accepts(url) else { return nil }
        if let existing = cache.object(forKey: url as NSURL) { return existing }
        let file = file(for: url)
        let fallback = NSImage(contentsOf: file)
        let stamp = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if let fallback, let stamp, stamp.timeIntervalSinceNow > -86400 {
            cache.setObject(fallback, forKey: url as NSURL)
            return fallback
        }
        if let expiry = failures.object(forKey: url as NSURL), expiry.timeIntervalSinceNow > 0 { return fallback }
        if let load = loads[url] { return await load.value }
        let load = Task { () -> NSImage? in
            guard let thumbnail = await Self.thumbnail(from: url, session: session) else {
                failures.setObject(Date().addingTimeInterval(300) as NSDate, forKey: url as NSURL)
                return fallback
            }
            guard !Task.isCancelled else { return nil }
            store(thumbnail, at: file)
            return NSImage(cgImage: thumbnail, size: NSSize(width: thumbnail.width, height: thumbnail.height))
        }
        loads[url] = load
        let result = await load.value
        loads[url] = nil
        if load.isCancelled { return nil }
        if let result, result !== fallback { cache.setObject(result, forKey: url as NSURL) }
        return result
    }

    private func store(_ image: CGImage, at file: URL) {
        let fm = FileManager.default
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try data.write(to: file, options: .atomic)
            let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
            if files.count > 80 {
                let byDate = files.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
                for (old, _) in byDate.sorted(by: { $0.1 > $1.1 }).dropFirst(80) { try? fm.removeItem(at: old) }
            }
        } catch { return }
    }
    // Even an official account record can contain an image supplied by an identity provider.
    // Only fetch from public avatar CDNs. Unknown hosts fall back to the local application icon.
    nonisolated static func accepts(_ url: URL) -> Bool {
        CodexAccountSnapshot.isUsableAvatarURL(url)
    }

    nonisolated private static func thumbnail(from url: URL, session: URLSession) async -> CGImage? {
        do {
            var request = URLRequest(url: url)
            request.httpShouldHandleCookies = false
            request.setValue("image/png,image/jpeg,image/webp,image/gif,image/heic", forHTTPHeaderField: "Accept")
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            let limit = 512 * 1024
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let final = http.url, accepts(final), http.expectedContentLength <= limit,
                  ["image/png", "image/jpeg", "image/webp", "image/gif", "image/heic"].contains(http.mimeType) else { return nil }
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { return nil }
                data.append(byte)
            }
            guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let type = CGImageSourceGetType(source) as String?,
                  [UTType.png, .jpeg, .webP, .gif, .heic].contains(where: { $0.identifier == type }),
                  let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
                  let width = info[kCGImagePropertyPixelWidth as String] as? Int,
                  let height = info[kCGImagePropertyPixelHeight as String] as? Int,
                  (1...4096).contains(width), (1...4096).contains(height) else { return nil }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                             kCGImageSourceCreateThumbnailWithTransform: true,
                                             kCGImageSourceThumbnailMaxPixelSize: 96]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        } catch { return nil }
    }

    func statusIcon(for photo: NSImage?, webAlert: Bool = false) -> NSImage {
        let icon = statusBase(for: photo)
        guard webAlert else { return icon }
        return NSImage(size: icon.size, flipped: false) { canvas in
            icon.draw(in: canvas)
            let badge = NSBezierPath(ovalIn: NSRect(x: 13.5, y: 11.5, width: 8.5, height: 8.5))
            NSColor.systemOrange.setFill()
            badge.fill()
            let mark = NSBezierPath()
            mark.lineWidth = 1.2
            mark.lineCapStyle = .round
            mark.move(to: NSPoint(x: 17.75, y: 18))
            mark.line(to: NSPoint(x: 17.75, y: 15.5))
            mark.move(to: NSPoint(x: 17.75, y: 13.5))
            mark.line(to: NSPoint(x: 17.75, y: 13.35))
            NSColor.black.setStroke()
            mark.stroke()
            return true
        }
    }

    private func statusBase(for photo: NSImage?) -> NSImage {
        NSImage(size: NSSize(width: 22, height: 20), flipped: false) { [appIcon] _ in
            if let photo {
                let rect = NSRect(x: 0, y: 3, width: 17, height: 17)
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(ovalIn: rect).addClip()
                let scale = max(rect.width / max(photo.size.width, 1), rect.height / max(photo.size.height, 1))
                let w = photo.size.width * scale, h = photo.size.height * scale
                photo.draw(in: NSRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h))
                NSGraphicsContext.restoreGraphicsState()
            } else {
                appIcon.draw(in: NSRect(x: 0, y: 1, width: 19, height: 19))
            }
            let badge = NSBezierPath(roundedRect: NSRect(x: 8.5, y: 0.5, width: 13, height: 8),
                                     xRadius: 4, yRadius: 4)
            NSColor(white: 0.07, alpha: 1).setFill()
            badge.fill()
            NSColor.white.setStroke()
            badge.lineWidth = 1
            badge.stroke()
            let arrow = NSBezierPath()
            arrow.lineCapStyle = .round
            arrow.lineJoinStyle = .round
            arrow.lineWidth = 1.2
            arrow.move(to: NSPoint(x: 11, y: 4.5))
            arrow.line(to: NSPoint(x: 19, y: 4.5))
            for (tip, back) in [(11.0, 13.0), (19.0, 17.0)] {
                arrow.move(to: NSPoint(x: back, y: 6.25))
                arrow.line(to: NSPoint(x: tip, y: 4.5))
                arrow.line(to: NSPoint(x: back, y: 2.75))
            }
            arrow.stroke()
            return true
        }
    }
}

private final class AvatarNetworkPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // A redirect can leave the approved provider or introduce a tracker.
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
                          ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}

private typealias AvatarState<T> = SwiftUI.State<T>

@MainActor
struct AccountAvatar: View {
    let url: URL?
    var badge: WebAvatarBadge? = nil
    @AvatarState private var loadedURL: URL?
    @AvatarState private var image: NSImage?

    var body: some View {
        Group {
            if let image, url != nil, url == loadedURL {
                Image(nsImage: image).resizable().scaledToFill().clipShape(Circle())
            } else if let badge {
                Image(nsImage: badge.image()).resizable().scaledToFit()
            } else {
                Image(nsImage: AccountAvatars.shared.appIcon).resizable().scaledToFit()
            }
        }
        .frame(width: 28, height: 28)
        .accessibilityHidden(true)
        .task(id: url) {
            image = AccountAvatars.shared.cachedImage(for: url)
            loadedURL = url
            let loaded = await AccountAvatars.shared.image(for: url)
            guard !Task.isCancelled else { return }
            loadedURL = url
            image = loaded
        }
    }
}

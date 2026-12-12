import WebKit

struct WebProfilePortrait: Equatable {
    let email: String?
    let photo: URL?
    let badge: WebAvatarBadge?

    @MainActor
    static func read(from web: WKWebView) async -> WebProfilePortrait? {
        guard let origin = web.url, origin.host == "chatgpt.com",
              WebSignInEvidence.accepts(origin), !web.isLoading else { return nil }
        let result = try? await web.evaluateJavaScript(ChatGPTProfileControl.presentationScript, in: nil, contentWorld: .defaultClient)
        guard !Task.isCancelled, web.url == origin, let values = result as? [String: String] else { return nil }
        let photo = values["avatar"].flatMap { address -> URL? in
            guard address.utf8.count <= 4096, let url = URL(string: address), url.scheme == "https",
                  url.host != nil, url.user == nil, url.password == nil else { return nil }
            return url
        }
        let badge = values["initials"].flatMap { initials in
            values["color"].flatMap { WebAvatarBadge(initials: initials, color: $0) }
        }
        let email = values["email"].flatMap { $0.utf8.count <= 320 ? $0 : nil }
        guard photo != nil || badge != nil || email != nil else { return nil }
        return WebProfilePortrait(email: email, photo: photo, badge: badge)
    }
}

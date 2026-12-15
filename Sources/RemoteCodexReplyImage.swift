import Foundation

/// Only desktop-authored Markdown can mint a reference. Do not touch project
/// files while indexing history, syncing snapshots or receiving a phone path.
struct ReplyImage: Hashable, Sendable {
    let path: String
    let filename: String
    let vector: Bool

    static func path(_ raw: String, directory: String) -> String? {
        guard raw.utf8.count < 4096 else { return nil }
        var value = raw
        if value.hasPrefix("<"), value.hasSuffix(">") { value = String(value.dropFirst().dropLast()) }
        if value.hasPrefix("file:///") { value = String(value.dropFirst(7)) }
        if value.hasPrefix("./") { value = String(value.dropFirst(2)) }
        guard let decoded = value.removingPercentEncoding, !decoded.hasPrefix("//"),
              !decoded.contains("\\"), !decoded.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains),
              !decoded.split(separator:"/").contains(where:{ $0 == ".." || $0 == "." }) else { return nil }
        if decoded.hasPrefix("/") { return decoded }
        guard directory.hasPrefix("/"), !decoded.contains(":"), !decoded.contains("?"), !decoded.contains("#") else { return nil }
        return DesktopProjects.normalized(directory) + "/" + decoded
    }

    init?(_ path: String, directory: String, home: URL, thread: String) {
        guard UUID(uuidString:thread) != nil else { return nil }
        let ext = (path as NSString).pathExtension.lowercased()
        guard ["png","jpeg","jpg","webp","gif","svg"].contains(ext) else { return nil }
        let generated = home.appendingPathComponent("generated_images").appendingPathComponent(thread).path
        let working = DesktopProjects.normalized(directory)
        let base: String
        if path.hasPrefix(generated + "/") { base = generated }
        else if directory.hasPrefix("/"), working != "/", working != NSHomeDirectory(),
                path.hasPrefix(working + "/") { base = working }
        else { return nil }
        let relative = path.dropFirst(base.count + 1)
        guard !relative.split(separator:"/").contains(where:{ $0.hasPrefix(".") }),
              !relative.isEmpty, !relative.hasSuffix("/") else { return nil }
        // /tmp and /var are system aliases. The open itself rejects symlinks
        // anywhere in the path, including a directory replaced after indexing.
        self.path = path.hasPrefix("/tmp/") || path.hasPrefix("/var/") ? "/private" + path : path
        filename = (path as NSString).lastPathComponent
        vector = ext == "svg"
    }

    static func staticSVG(_ data: Data) -> Bool {
        guard let xml = String(data:data,encoding:.utf8), !xml.contains("\0"),
              !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY") else { return false }
        let parser = XMLParser(data:data)
        let filter = StaticSVG()
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = true
        parser.delegate = filter
        return parser.parse() && filter.accepted
    }
}

private final class StaticSVG: NSObject, XMLParserDelegate {
    private static let drawing: Set<String> = [
        "svg","title","desc","defs","g","path","rect","circle","ellipse","polygon","polyline","line",
        "text","tspan","textPath","use","symbol","pattern","clipPath","mask","marker","linearGradient",
        "radialGradient","stop","filter","feGaussianBlur","feOffset","feBlend","feColorMatrix","feDropShadow"
    ]
    var accepted = false

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String:String]) {
        guard namespaceURI == "http://www.w3.org/2000/svg", accepted || name == "svg",
              Self.drawing.contains(name) else { parser.abortParsing(); return }
        for (key,value) in attributes {
            let attribute = key.lowercased().split(separator:":").last ?? ""
            let normalized = value.lowercased().filter { !$0.isWhitespace }
            if attribute.hasPrefix("on") || attribute == "base" || attribute == "src" ||
               (attribute == "href" && !value.hasPrefix("#")) || normalized.contains("@import") ||
               normalized.contains("\\") || normalized.replacingOccurrences(of:"url(#",with:"").contains("url(") {
                parser.abortParsing()
                return
            }
        }
        accepted = true
    }

    func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) {
        parser.abortParsing()
    }
}

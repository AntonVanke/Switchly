import AppKit
import ApplicationServices

enum DesktopResumeControl {
    static func press(in process: DesktopProcess, threadID: String, stillSelected: () -> Bool) -> Bool {
        guard AXIsProcessTrusted(), isDesktop(process) else { return false }
        let app = AXUIElementCreateApplication(process.pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        guard let window = focusedWindow(app), let frame = bounds(of: window),
              let web = webArea(in: window), matchesRoute(web, threadID),
              let buttons = visibleButtons(in: web) else { return false }
        let matches = buttons.filter { (attribute($0, "AXDOMClassList") as [String]?)?.contains("size-token-button-composer") == true }
        guard matches.count == 1, let button = matches.first,
              isResumeButton(button, in: frame), inMainConversation(button, web: web),
              isExposed(button, in: app, window: window), stillSelected(),
              isDesktop(process), focusedWindow(app) == window,
              matchesRoute(web, threadID), isResumeButton(button, in: frame) else { return false }
        // A timeout may follow a delivered press. Never dispatch twice.
        _ = AXUIElementPerformAction(button, kAXPressAction as CFString)
        return true
    }

    private static func isDesktop(_ process: DesktopProcess) -> Bool {
        (try? DesktopProcess.current(pid: process.pid)) == process &&
            NSRunningApplication(processIdentifier: process.pid)?.bundleIdentifier == "com.openai.codex"
    }

    private static func attribute<T>(_ element: AXUIElement, _ key: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value as? T
    }

    private static func focusedWindow(_ app: AXUIElement) -> AXUIElement? {
        guard attribute(app, kAXFrontmostAttribute) == true,
              let window: AXUIElement = attribute(app, kAXFocusedWindowAttribute),
              attribute(window, kAXSubroleAttribute) == kAXStandardWindowSubrole,
              attribute(window, kAXMinimizedAttribute) == false,
              (attribute(window, "AXSheets") as [AXUIElement]?)?.isEmpty != false else { return nil }
        return window
    }

    private static func webArea(in window: AXUIElement) -> AXUIElement? {
        var nodes = [window]
        var web: AXUIElement?
        while let node = nodes.popLast() {
            guard let role: String = attribute(node, kAXRoleAttribute) else { return nil }
            if role == "AXWebArea" {
                guard web == nil else { return nil }
                web = node
            } else if [kAXWindowRole, kAXGroupRole, kAXScrollAreaRole, kAXSplitGroupRole].contains(role) {
                let children: [AXUIElement] = attribute(node, kAXChildrenAttribute) ?? []
                nodes.append(contentsOf: children)
            }
        }
        return web
    }

    static func matchesRoute(_ url: URL?, threadID: String) -> Bool {
        guard let url else { return true }
        if url.scheme == "codex", url.host == "threads" {
            return url.path.lowercased() == "/" + threadID
        }
        for path in [url.path, url.fragment ?? ""] {
            let parts = path.split(whereSeparator: { "/?#".contains($0) })
            if let route = parts.firstIndex(where: { $0 == "local" || $0 == "threads" }) {
                return parts.dropFirst(route + 1).first?.lowercased() == threadID
            }
        }
        return true
    }

    private static func matchesRoute(_ web: AXUIElement, _ threadID: String) -> Bool {
        let raw: AnyObject? = attribute(web, kAXURLAttribute)
        let location = (raw as? URL) ?? (raw as? String).flatMap { URL(string: $0) }
        return matchesRoute(location, threadID: threadID)
    }

    private static func visibleButtons(in web: AXUIElement) -> [AXUIElement]? {
        let search: [String: Any] = ["AXSearchKey": "AXButtonSearchKey", "AXVisibleOnly": true, "AXResultsLimit": 256]
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(web, "AXUIElementsForSearchPredicate" as CFString,
                                                          search as CFDictionary, &value) == .success,
              let buttons = value as? [AXUIElement], buttons.count < 256 else { return nil }
        return buttons
    }

    static func isResume(label: String, classes: [String], button: CGRect, window: CGRect) -> Bool {
        ["继续", "繼續", "Resume"].contains(label) &&
            classes.contains("size-token-button-composer") && classes.contains("rounded-full") &&
            window.contains(button) && button.midY > window.midY &&
            (14...72).contains(button.width) && abs(button.width - button.height) <= 3
    }

    private static func isResumeButton(_ button: AXUIElement, in frame: CGRect) -> Bool {
        guard let classes: [String] = attribute(button, "AXDOMClassList"),
              classes.contains("size-token-button-composer"),
              attribute(button, kAXRoleAttribute) == kAXButtonRole,
              attribute(button, kAXEnabledAttribute) == true,
              attribute(button, kAXElementBusyAttribute) != true,
              let bounds = bounds(of: button) else { return false }
        let title: String = attribute(button, kAXTitleAttribute) ?? ""
        let description: String = attribute(button, kAXDescriptionAttribute) ?? ""
        guard title.isEmpty || description.isEmpty || title == description else { return false }
        return isResume(label: title.isEmpty ? description : title, classes: classes, button: bounds, window: frame)
    }

    private static func inMainConversation(_ button: AXUIElement, web: AXUIElement) -> Bool {
        var node = button
        for _ in 0..<48 {
            guard let parent: AXUIElement = attribute(node, kAXParentAttribute), parent != web,
                  attribute(parent, kAXRoleAttribute) == kAXGroupRole else { return false }
            let subrole: String? = attribute(parent, kAXSubroleAttribute)
            if subrole == "AXLandmarkMain" { return true }
            if subrole == "AXApplicationDialog" || subrole == "AXApplicationAlertDialog" { return false }
            node = parent
        }
        return false
    }

    private static func bounds(of element: AXUIElement) -> CGRect? {
        var point = CGPoint.zero, size = CGSize.zero
        guard let position: AXValue = attribute(element, kAXPositionAttribute),
              let dimensions: AXValue = attribute(element, kAXSizeAttribute),
              AXValueGetValue(position, .cgPoint, &point), AXValueGetValue(dimensions, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }

    private static func isExposed(_ button: AXUIElement, in app: AXUIElement, window: AXUIElement) -> Bool {
        var hit: AXUIElement?
        guard let rect = bounds(of: button), let owner: AXUIElement = attribute(button, kAXWindowAttribute),
              owner == window, AXUIElementCopyElementAtPosition(app, Float(rect.midX), Float(rect.midY), &hit) == .success
        else { return false }
        guard let hit else { return false }
        return hit == button || (attribute(hit, kAXRoleAttribute) == kAXImageRole &&
                                 attribute(hit, kAXParentAttribute) == button)
    }
}

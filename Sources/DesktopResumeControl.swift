import AppKit
import ApplicationServices

enum DesktopResumeControl {
    @MainActor
    static func press(in process: DesktopProcess, threadID: String, stillSelected: () async -> Bool) async -> Bool {
        guard isDesktop(process), let app = NSRunningApplication(processIdentifier:process.pid) else { return false }
        return await activate(in:app, threadID:threadID) {
            guard await stillSelected() else { return false }
            return isDesktop(process)
        }
    }

    @MainActor
    static func activate(in application: NSRunningApplication, threadID: String, verify: () async -> Bool) async -> Bool {
        guard AXIsProcessTrusted(), !application.isTerminated, await verify() else { return false }
        do {
            try await DesktopQuestionControl.restoreWindow(application, thread:threadID) {
                guard await verify() else { throw CancellationError() }
            }
        } catch { return false }
        let pid = application.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        guard let window = focusedWindow(app), let web = webArea(in:window),
              matchesRoute(web,threadID), let button = target(in:web,window:window), await verify() else { return false }

        // A just-opened renderer can advertise ▶︎ before it has finished restoring the thread.
        // Focus only that button, then verify it survived hydration before a single activation.
        if !application.isActive {
            _ = application.activate(options:[])
            _ = AXUIElementPerformAction(window,kAXRaiseAction as CFString)
        }
        func unchanged() -> Bool {
            !Task.isCancelled && !application.isTerminated && application.isActive &&
                focusedWindow(app) == window && webArea(in:window) == web && matchesRoute(web,threadID) &&
                target(in:web,window:window) == button && isExposed(button,in:app,window:window)
        }
        guard (try? await Task.sleep(for:.milliseconds(220))) != nil, await verify(), unchanged(),
              AXUIElementSetAttributeValue(button,kAXFocusedAttribute as CFString,kCFBooleanTrue) == .success,
              (try? await Task.sleep(for:.milliseconds(75))) != nil, await verify(), unchanged(),
              attribute(button,kAXFocusedAttribute) == true, attribute(app,kAXFocusedUIElementAttribute) == button,
              let down = CGEvent(keyboardEventSource:nil,virtualKey:49,keyDown:true),
              let up = CGEvent(keyboardEventSource:nil,virtualKey:49,keyDown:false) else { return false }
        down.flags = []
        up.flags = []
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }

    private static func target(in web: AXUIElement, window: AXUIElement) -> AXUIElement? {
        guard let frame = bounds(of:window), let buttons = visibleButtons(in:web) else { return nil }
        let matches = buttons.filter { (attribute($0, "AXDOMClassList") as [String]?)?.contains("size-token-button-composer") == true }
        guard matches.count == 1, let button = matches.first,
              isResumeButton(button,in:frame), inMainConversation(button,web:web),
              attribute(button,kAXWindowAttribute) == window else { return nil }
        return button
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
        let windows: [AXUIElement] = attribute(app, kAXWindowsAttribute) ?? []
        let selected: AXUIElement? = attribute(app, kAXFocusedWindowAttribute) ?? attribute(app, kAXMainWindowAttribute)
        guard let window = selected ?? (windows.count == 1 ? windows.first : nil),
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
        DesktopProjects.matchesRoute(url, threadID: threadID)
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

import AppKit
import ApplicationServices

@MainActor
enum DesktopQuestionControl {
    static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    static func search(_ element: AXUIElement, key: String, text: String? = nil, visibleOnly: Bool = true) -> [AXUIElement] {
        var args: [String: Any] = ["AXSearchKey": key, "AXVisibleOnly": visibleOnly, "AXResultsLimit": 256]
        args["AXSearchText"] = text
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, "AXUIElementsForSearchPredicate" as CFString,
                                                         args as CFDictionary, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    static func label(_ node: AXUIElement) -> String {
        for key in [kAXTitleAttribute, kAXDescriptionAttribute] {
            if let name: String = attribute(node, key), !name.isEmpty { return name }
        }
        if attribute(node, kAXRoleAttribute) == kAXStaticTextRole {
            return attribute(node, kAXValueAttribute) ?? ""
        }
        return ""
    }

    static func area(_ root: AXUIElement, depth: Int = 0) -> AXUIElement? {
        if attribute(root, kAXRoleAttribute) == "AXWebArea" { return root }
        guard depth < 8, let children: [AXUIElement] = attribute(root, kAXChildrenAttribute) else { return nil }
        for child in children.prefix(24) where child != root {
            if let room = area(child, depth: depth + 1) { return room }
        }
        return nil
    }

    static func sessionIssue(_ session: [String:Any]?) -> String? {
        if session?["CGSSessionScreenIsLocked"] as? Bool == true {
            return "Mac 已锁屏，请解锁后再操作"
        }
        if session?[kCGSessionOnConsoleKey] as? Bool == false {
            return "请在 Mac 切回运行 Switchly 的桌面"
        }
        return nil
    }

    static var sessionIssue: String? {
        sessionIssue(CGSessionCopyCurrentDictionary() as? [String:Any])
    }

    static func checkAccess() throws {
        if let sessionIssue { throw RemoteCodexError.detail(sessionIssue) }
        guard AXIsProcessTrusted() else {
            throw RemoteCodexError.detail("Switchly 辅助功能未生效。若开关已开，请移除旧条目并重新添加当前应用。")
        }
    }

    static func desktop(home: URL, thread: String) throws -> NSRunningApplication {
        try checkAccess()
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex")
        guard apps.count == 1, let app = apps.first, DesktopProjects.selected(home: home) == thread else {
            throw RemoteCodexError.detail("请在 ChatGPT 打开原对话，可留在后台")
        }
        return app
    }

    static func desktopArea(_ application: NSRunningApplication, thread: String) -> AXUIElement? {
        let app = AXUIElementCreateApplication(application.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.35)
        let windows: [AXUIElement] = attribute(app, kAXWindowsAttribute) ?? []
        let selected: AXUIElement? = attribute(app, kAXFocusedWindowAttribute) ?? attribute(app, kAXMainWindowAttribute)
        guard let window = selected ?? (windows.count == 1 ? windows.first : nil),
              attribute(window, kAXMinimizedAttribute) != true,
              (attribute(window, "AXSheets") as [AXUIElement]?)?.isEmpty != false,
              let web = area(window) else { return nil }
        return matchesThread(web, thread: thread) ? web : nil
    }

    static func matchesThread(_ web: AXUIElement, thread: String, requireExplicit: Bool = false) -> Bool {
        let location: AnyObject? = attribute(web, kAXURLAttribute)
        let url = (location as? URL) ?? (location as? String).flatMap { URL(string: $0) }
        return DesktopProjects.matchesRoute(url, threadID: thread, requireExplicit: requireExplicit)
    }

    static let steerLabels: Set<String> = ["引导", "引導", "Steer", "Steer now", "立即引导", "立即引導"]
    private static let stopLabels: Set<String> = ["停止", "停止生成", "停止执行", "停止執行", "Stop", "Stop generating"]

    static func isComposer(_ button: AXUIElement) -> Bool {
        let classes: [String] = attribute(button, "AXDOMClassList") ?? []
        return classes.contains("size-token-button-composer")
    }

    static func inConversation(_ button: AXUIElement, web: AXUIElement) -> Bool {
        var node = button
        for _ in 0..<48 {
            guard let parent: AXUIElement = attribute(node, kAXParentAttribute), parent != web else { return false }
            switch attribute(parent, kAXSubroleAttribute) as String? {
            case "AXLandmarkMain": return true
            case "AXApplicationDialog", "AXApplicationAlertDialog", "AXLandmarkComplementary": return false
            default: node = parent
            }
        }
        return false
    }

    private static func steerButtons(in web: AXUIElement) -> [AXUIElement] {
        ["引导", "引導", "Steer"].flatMap {
            search(web, key: "AXButtonSearchKey", text: $0, visibleOnly: false)
        }.filter { steerLabels.contains(label($0)) && !isComposer($0) && inConversation($0, web: web) }
    }

    nonisolated static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    nonisolated static func queuePreview(_ text: String) -> String {
        let value = normalized(text)
        return value.count > 80 ? String(value.prefix(79)) + "…" : value
    }

    // The accessible preview preserves list markers and Markdown that the rendered row omits.
    nonisolated static func previewLabel(_ label: String) -> (position: Int, text: String)? {
        guard let split = label.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return nil }
        let prefix = label[..<split]
        guard ["queue", "预览", "預覽", "排队", "排隊", "佇列", "队列"].contains(where: { prefix.localizedCaseInsensitiveContains($0) }),
              let number = prefix.split(whereSeparator: { !$0.isNumber }).last, let position = Int(number) else { return nil }
        return (position, normalized(String(label[label.index(after: split)...])))
    }

    static func matchesRow(_ button: AXUIElement, in web: AXUIElement, text: String, hasAttachment: Bool,
                                   queuePosition: Int?) -> Bool {
        var container = button
        for _ in 0..<7 {
            guard let parent: AXUIElement = attribute(container, kAXParentAttribute), parent != web,
                  attribute(parent, kAXSubroleAttribute) != "AXLandmarkMain",
                  attribute(parent, kAXRoleAttribute) != "AXLandmarkMain" else { return false }
            container = parent
            let actions = search(parent, key: "AXButtonSearchKey", visibleOnly: false)
            guard actions.count < 9, actions.contains(button), !actions.contains(where: {
                $0 != button && (steerLabels.contains(label($0)) || isComposer($0))
            }) else { return false }
            let previews = search(parent, key: "AXAnyTypeSearchKey", visibleOnly: false).compactMap { node in
                attribute(node, kAXRoleAttribute) == kAXGroupRole ? previewLabel(label(node)) : nil
            }
            let image = text.isEmpty && hasAttachment && search(parent, key: "AXGraphicSearchKey", visibleOnly: false)
                .contains { attribute($0, kAXRoleAttribute) == kAXImageRole }
            if let preview = previews.first {
                guard previews.count == 1, queuePosition == nil || queuePosition == preview.position else { return false }
                if !text.isEmpty { return preview.text == queuePreview(text) || preview.text == text }
                return image
            }
            guard actions.contains(where: { ["撤回", "删除待发消息", "删除排队消息", "Delete queued message"].contains(label($0)) }) else { continue }
            if text.isEmpty {
                if image { return true }
            } else {
                let lines = search(parent, key: "AXStaticTextSearchKey", visibleOnly: false).map(label)
                if normalized(lines.joined(separator: " ")) == text || normalized(lines.joined()) == text { return true }
            }
        }
        return false
    }

    static func steerButton(in web: AXUIElement, text: String, hasAttachment: Bool, queuePosition: Int? = nil) -> AXUIElement? {
        let target = normalized(text)
        let buttons = steerButtons(in: web).filter {
            matchesRow($0, in: web, text: target, hasAttachment: hasAttachment, queuePosition: queuePosition)
        }
        guard buttons.count == 1, let button = buttons.first, attribute(button, kAXEnabledAttribute) == true else { return nil }
        return button
    }

    static func stopButton(in web: AXUIElement) -> AXUIElement? {
        let buttons = ["停止", "Stop"].flatMap { search(web, key: "AXButtonSearchKey", text: $0) }
            .filter { stopLabels.contains(label($0)) && isComposer($0) && inConversation($0, web: web) }
        guard buttons.count == 1, let button = buttons.first, attribute(button, kAXEnabledAttribute) == true else { return nil }
        return button
    }

    static func stop(_ application: NSRunningApplication, thread: String, validate: () async throws -> Void) async throws {
        let unavailable = RemoteCodexError.detail("请在 Mac 上展开原对话，确认输入框显示「停止」")
        guard let web = desktopArea(application, thread: thread), let button = stopButton(in: web) else { throw unavailable }
        try await validate()
        guard desktopArea(application, thread: thread) == web, stopButton(in: web) == button else { throw unavailable }
        let result = AXUIElementPerformAction(button, kAXPressAction as CFString)
        if result != .success && result != .cannotComplete { throw unavailable }
    }

    @discardableResult
    static func steer(_ application: NSRunningApplication, thread: String, text: String, hasAttachment: Bool,
                      queuePosition: Int? = nil, validate: () async throws -> Void) async throws -> AXError {

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(4)
        var recheck = clock.now + .milliseconds(750)
        while clock.now < deadline {
            try await Task.sleep(for: .milliseconds(240))
            if clock.now >= recheck {
                try await validate()
                recheck = clock.now + .milliseconds(750)
            }
            guard let web = desktopArea(application, thread: thread),
                  let button = steerButton(in: web, text: text, hasAttachment: hasAttachment, queuePosition: queuePosition) else { continue }
            // Electron can expose the initial row before the attachment preview has finished rebuilding it.
            try await Task.sleep(for: .milliseconds(450))
            guard desktopArea(application, thread: thread) == web,
                  steerButton(in: web, text: text, hasAttachment: hasAttachment, queuePosition: queuePosition) == button else { continue }
            try await validate()
            guard desktopArea(application, thread: thread) == web,
                  steerButton(in: web, text: text, hasAttachment: hasAttachment, queuePosition: queuePosition) == button else { continue }
            try Task.checkCancellation()
            let result = AXUIElementPerformAction(button, kAXPressAction as CFString)
            if result == .success || result == .cannotComplete { return result }
            throw RemoteCodexError.detail("无法点击桌面引导，请在 Mac 上展开原对话")
        }
        throw RemoteCodexError.detail("桌面未显示可引导的待发消息，请确认原对话已展开")
    }

    typealias Reply = RemoteCodexContent.Reply

    private struct Page {
        let field: AXUIElement
        let action: AXUIElement
    }

    private static let submitLabels: Set<String> = ["提交", "提交回答", "提交答案", "Submit", "Submit answer", "Submit answers"]
    private static let sendLabels: Set<String> = ["发送", "Send"]
    private static let nextLabels: Set<String> = ["下一步", "Next", "继续", "Continue"]
    private static let placeholders: Set<String> = [
        "或自行撰写回复", "回复…", "在此输入", "其他回答", "输入你的回答", "或输入其他回答",
        "Or write your own response", "Reply…", "Type here", "Type your answer", "Other"
    ]

    private static func matches(_ node: AXUIElement, reply: Reply) -> Bool {
        let role: String = attribute(node, kAXRoleAttribute) ?? ""
        if reply.isOption {
            guard [kAXButtonRole, kAXRadioButtonRole, kAXCheckBoxRole].contains(role) else { return false }
            let value = label(node)
            return value == reply.text || value == reply.text + "（推荐）" || value == reply.text + " (Recommended)"
        }
        guard [kAXTextFieldRole, kAXTextAreaRole].contains(role),
              attribute(node, kAXSubroleAttribute) != kAXSecureTextFieldSubrole else { return false }
        let placeholder: String = attribute(node, kAXPlaceholderValueAttribute) ?? ""
        return placeholders.contains(placeholder) || placeholders.contains(label(node))
    }

    private static func find(_ reply: Reply, last: Bool, in web: AXUIElement) -> Page? {
        let candidates = search(web, key: "AXStaticTextSearchKey", text: reply.question).filter { label($0) == reply.question }
        guard candidates.count == 1, var container = candidates.first else { return nil }
        for _ in 0..<9 {
            guard let parent: AXUIElement = attribute(container, kAXParentAttribute), parent != web else { return nil }
            container = parent
            let main = attribute(parent, kAXRoleAttribute) == "AXLandmarkMain" || attribute(parent, kAXSubroleAttribute) == "AXLandmarkMain"
            let buttons = search(container, key: "AXButtonSearchKey")
            if buttons.count > 24 { return nil }
            let actions = buttons.enumerated().compactMap { index, node -> AXUIElement? in
                let name = label(node)
                if last && !main && submitLabels.contains(name) { return node }
                // Only the question panel pairs its Send/Next action with a sibling Skip.
                guard (last ? sendLabels : nextLabels).contains(name), index > 0,
                      ["跳过", "Skip"].contains(label(buttons[index - 1])),
                      let row: AXUIElement = attribute(node, kAXParentAttribute),
                      attribute(buttons[index - 1], kAXParentAttribute) == row else { return nil }
                return node
            }
            if main && actions.count != 1 { return nil }
            guard actions.count == 1, let action = actions.first else { continue }
            var controls = search(container, key: "AXControlSearchKey")
            if controls.isEmpty { controls = buttons + search(container, key: "AXTextFieldSearchKey") }
            let inputs = controls.filter { $0 != action && matches($0, reply: reply) }
            guard inputs.count == 1, let field = inputs.first else { return nil }
            return Page(field: field, action: action)
        }
        return nil
    }

    private static func entered(_ reply: Reply, in field: AXUIElement) -> Bool {
        if !reply.isOption { return attribute(field, kAXValueAttribute) == reply.text }
        let checked: NSNumber? = attribute(field, kAXValueAttribute)
        return checked?.intValue == 1 || attribute(field, kAXSelectedAttribute) == true
    }

    static func submit(_ application: NSRunningApplication, home: URL, thread: String,
                       replies: [Reply], validate: () async throws -> Void) async throws {
        let unavailable = RemoteCodexError.detail("请在 Mac 上打开原对话并显示提问卡片")
        try checkAccess()
        // Use the same validated process and conversation as other desktop actions.
        guard let web = desktopArea(application, thread:thread) else { throw unavailable }
        if !application.isActive {
            try await validate()
            _ = application.activate(options: [])
            try await Task.sleep(for:.milliseconds(160))
        }
        try await fill(replies, in: web, validate: validate) {
            application.isActive && desktopArea(application, thread:thread) == web &&
                DesktopProjects.selected(home: home) == thread
        }
    }

    static func fill(_ replies: [Reply], in web: AXUIElement, validate: () async throws -> Void, selected: () -> Bool) async throws {
        let changed = RemoteCodexError.detail("请在 Mac 上打开原对话并显示提问卡片")
        guard Set(replies.map(\.question)).count == replies.count else {
            throw RemoteCodexError.detail("有同名提问，请在 Mac 上核对")
        }
        for (index, reply) in replies.enumerated() {
            let last = index == replies.count - 1
            let mismatch = RemoteCodexError.detail("请在 Mac 显示第 \(index + 1) 题并重试")
            try await validate()
            var page: Page?
            for _ in 0..<15 {
                guard selected() else { throw changed }
                page = find(reply, last: last, in: web)
                if page != nil { break }
                try await Task.sleep(for: .milliseconds(65))
            }
            guard let page else { throw mismatch }
            try await validate()
            guard selected() else { throw changed }
            if !entered(reply, in: page.field) {
                if reply.isOption {
                    guard AXUIElementPerformAction(page.field, kAXPressAction as CFString) == .success else { throw mismatch }
                } else {
                    guard attribute(page.field, kAXValueAttribute) == "" else {
                        throw RemoteCodexError.detail("Mac 第 \(index + 1) 题已有输入，请先核对")
                    }
                    _ = AXUIElementSetAttributeValue(page.field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                    try await Task.sleep(for: .milliseconds(80))
                    try await validate()
                    guard selected(), attribute(page.field, kAXFocusedAttribute) == true,
                          attribute(page.field, kAXValueAttribute) == "",
                          AXUIElementSetAttributeValue(page.field, kAXValueAttribute as CFString, reply.text as CFString) == .success else {
                        throw mismatch
                    }
                }
            }
            var advanced = false
            for _ in 0..<12 {
                try await Task.sleep(for: .milliseconds(85))
                guard selected() else { throw changed }
                guard let fresh = find(reply, last: last, in: web) else {
                    if !last, find(replies[index + 1], last: index + 2 == replies.count, in: web) != nil {
                        advanced = true
                        break
                    }
                    continue
                }
                let legacyButton = reply.isOption && fresh.field == page.field && attribute(fresh.field, kAXRoleAttribute) == kAXButtonRole
                guard (entered(reply, in: fresh.field) || legacyButton), attribute(fresh.action, kAXEnabledAttribute) == true else { continue }
                try await validate()
                guard selected(), let current = find(reply, last: last, in: web),
                      current.action == fresh.action, current.field == fresh.field,
                      (legacyButton || entered(reply, in: current.field)), attribute(current.action, kAXEnabledAttribute) == true, selected(),
                      AXUIElementPerformAction(current.action, kAXPressAction as CFString) == .success else { throw changed }
                advanced = true
                break
            }
            if !advanced { throw mismatch }
        }
    }
}

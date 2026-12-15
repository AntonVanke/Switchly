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

    private struct Page: Equatable {
        let panel: AXUIElement
        let field: AXUIElement
        let action: AXUIElement?
        let editor: AXUIElement?
        let immediate: Bool
    }

    private static let submitLabels: Set<String> = ["提交", "提交回答", "提交答案", "Submit", "Submit answer", "Submit answers"]
    private static let sendLabels: Set<String> = ["发送", "傳送", "送出", "Send"]
    private static let nextLabels: Set<String> = ["下一步", "下一题", "下一題", "Next", "继续", "繼續", "Continue"]
    private static let skipLabels: Set<String> = ["跳过", "跳過", "略過", "Skip"]
    private static let placeholders: Set<String> = [
        "或自行撰写回复", "或自行輸入回覆", "回复…", "回覆…", "在此输入", "其他回答", "输入你的回答", "或输入其他回答",
        "补充说明（选填）", "补充说明（可选）", "或输入你自己的回答", "输入回答…",
        "Or write your own response", "Reply…", "Type here", "Type your answer", "Other"
    ]

    // Chromium may expose wrapped text in pieces and omit emoji presentation selectors.
    nonisolated static func questionLabel(_ text: String) -> String {
        normalized(String(text.unicodeScalars.filter { $0.value != 0xfe0e && $0.value != 0xfe0f }))
    }

    nonisolated static func hasQuestion(_ title: String, lines: [String]) -> Bool {
        var forms = [questionLabel(title)]
        if title.contains(where: { "*_~`[".contains($0) }),
           let markdown = try? AttributedString(markdown:title, options:.init(interpretedSyntax:.inlineOnlyPreservingWhitespace)) {
            forms.append(questionLabel(String(markdown.characters)))
        }
        let pieces = lines.map(questionLabel).filter { !$0.isEmpty }
        for form in Set(forms) where !form.isEmpty {
            for start in pieces.indices where form.hasPrefix(pieces[start]) {
                var tight = "", spaced = ""
                for part in pieces[start...] {
                    tight += part
                    spaced += spaced.isEmpty ? part : " " + part
                    if form == tight || form == spaced { return true }
                    if !form.hasPrefix(tight) && !form.hasPrefix(spaced) { break }
                }
            }
        }
        return false
    }

    nonisolated static func matchOptions(_ labels: [String], expected: [String]) -> Bool {
        let options = expected.map(questionLabel)
        guard !options.contains(""), Set(options).count == options.count, labels.count == options.count else { return false }
        return zip(labels.map(questionLabel),options).allSatisfy { value, option in
            value == option || value == option + "（推荐）" || value == option + "（推薦）" || value == option + " (Recommended)"
        }
    }

    private static func page(_ reply: Reply, action: AXUIElement?, in panel: AXUIElement, modern: Bool) -> Page? {
        // AXControlSearchKey alone can return the editor and omit the radio group.
        var nodes = search(panel, key:"AXAnyTypeSearchKey", visibleOnly:false)
        guard nodes.count < 256 else { return nil }
        for key in ["AXControlSearchKey", "AXTextFieldSearchKey"] {
            for node in search(panel,key:key,visibleOnly:false) where !nodes.contains(node) { nodes.append(node) }
        }
        if let action, !nodes.contains(action) { return nil }
        var radios = [AXUIElement](), editors = [AXUIElement](), buttons = [AXUIElement]()
        for node in nodes {
            switch attribute(node,kAXRoleAttribute) as String? {
            case kAXRadioButtonRole: radios.append(node)
            case kAXButtonRole:
                if isComposer(node) { return nil }
                buttons.append(node)
            case kAXTextFieldRole, kAXTextAreaRole:
                guard attribute(node,kAXSubroleAttribute) != kAXSecureTextFieldSubrole else { return nil }
                editors.append(node)
            default: break
            }
        }
        guard editors.count <= 1 else { return nil }
        let editor = editors.first
        if let editor {
            let placeholder = attribute(editor,kAXPlaceholderValueAttribute) as String? ?? ""
            guard placeholders.contains(placeholder) || placeholders.contains(label(editor)) ||
                    (modern && classes(editor).contains("ProseMirror")) else { return nil }
        }
        let choices = radios.isEmpty ? buttons.filter { node in
            let name = label(node)
            return node != action && !skipLabels.contains(name) && reply.options.contains { matchOptions([name], expected:[$0]) }
        } : radios
        guard matchOptions(choices.map(label), expected:reply.options) else { return nil }
        if reply.isOption, let index = reply.options.firstIndex(of:reply.text) {
            return Page(panel:panel, field:choices[index], action:action, editor:editor, immediate:modern)
        }
        guard !reply.isOption, let editor, action != nil || classes(panel).contains("@container/request-card") else { return nil }
        return Page(panel:panel, field:editor, action:action, editor:editor, immediate:false)
    }

    // Chromium can flatten the question navigator and the answer footer into
    // one AX group. Only the footer's Next commits the current answer.
    private static func isFooterAction(_ button: AXUIElement, skips: [AXUIElement]) -> Bool {
        classes(button).contains("h-token-button-composer") ||
            !skips.contains { classes($0).contains("h-token-button-composer") }
    }

    // The request card may not render its footer until the editor gets focus or input.
    // In that case require the card container, title, ordered options and a unique field.
    private static func requestPage(_ reply: Reply, actions: Set<String>, in web: AXUIElement) -> Page? {
        // Chromium can treat AXRadioButtonSearchKey as "all nodes" and truncate
        // before reaching the card. Find its editor first, then inspect only that card.
        var fields = search(web,key:"AXTextFieldSearchKey")
        fields += search(web,key:"AXControlSearchKey").filter { node in
            let role: String? = attribute(node,kAXRoleAttribute)
            if role == kAXTextFieldRole || role == kAXTextAreaRole { return true }
            return reply.isOption && (role == kAXRadioButtonRole || role == kAXButtonRole) &&
                matchOptions([label(node)], expected:[reply.text])
        }
        var result: Page?
        var seen = [AXUIElement]()
        for node in fields where inConversation(node,web:web) {
            var child = node
            for _ in 0..<16 {
                guard let parent: AXUIElement = attribute(child,kAXParentAttribute), parent != web, parent != child else { break }
                child = parent
                guard classes(parent).contains("@container/request-card") else { continue }
                if seen.contains(parent) { break }
                seen.append(parent)
                let lines = search(parent,key:"AXStaticTextSearchKey",visibleOnly:false).map(label)
                guard hasQuestion(reply.question,lines:lines) else { break }
                let controls = search(parent,key:"AXButtonSearchKey")
                let skips = controls.filter { skipLabels.contains(label($0)) }
                let buttons = controls.filter {
                    actions.contains(label($0)) && !isComposer($0) && isFooterAction($0, skips:skips)
                }
                guard buttons.count <= 1 else { return nil }
                guard let candidate = page(reply,action:buttons.first,in:parent,modern:true) else { break }
                if let result, result != candidate { return nil }
                result = candidate
                break
            }
        }
        return result
    }

    private static func find(_ reply: Reply, last: Bool, in web: AXUIElement) -> Page? {
        // Anchor on the visible footer. A transcript or a screenshot caption may repeat the title.
        let actions = last ? sendLabels.union(submitLabels) : nextLabels
        var visible = search(web,key:"AXButtonSearchKey")
        if visible.count == 256 {
            visible = actions.union(skipLabels).flatMap { name in
                search(web,key:"AXButtonSearchKey",text:name).filter { label($0) == name }
            }
        }
        let buttons = visible.map { ($0,label($0)) }
        let skips = buttons.filter { skipLabels.contains($0.1) }.map(\.0)
        let candidates = buttons.filter { node, name in
            guard actions.contains(name),
                  !isComposer(node), inConversation(node, web:web) else { return false }
            if last && submitLabels.contains(name) { return true }
            guard let row: AXUIElement = attribute(node,kAXParentAttribute) else { return false }
            let nearby = skips.filter { attribute($0,kAXParentAttribute) == row }
            return !nearby.isEmpty && isFooterAction(node, skips:nearby)
        }
        if candidates.isEmpty { return requestPage(reply,actions:actions,in:web) }
        guard candidates.count == 1, let (action, name) = candidates.first else {
            return requestPage(reply,actions:actions,in:web)
        }
        var node = action
        var panels = [AXUIElement]()
        var modern = classes(action).contains("h-token-button-composer")
        for _ in 0..<16 {
            guard let panel: AXUIElement = attribute(node,kAXParentAttribute), panel != web, panel != node else { return nil }
            node = panel
            if classes(panel).contains("@container/request-card") {
                modern = true
                panels = [panel]
                break
            }
            if attribute(panel,kAXSubroleAttribute) == "AXLandmarkMain" {
                if !submitLabels.contains(name) { panels.append(panel) }
                break
            }
            panels.append(panel)
        }
        for panel in panels {
            let lines = search(panel,key:"AXStaticTextSearchKey", visibleOnly:false).map(label)
            if hasQuestion(reply.question,lines:lines) {
                return page(reply, action:action, in:panel, modern:modern)
            }
        }
        return nil
    }

    private static func blank(_ field: AXUIElement) -> Bool {
        let value: String? = attribute(field,kAXValueAttribute)
        return value == "" || (value == "\n" && classes(field).contains("ProseMirror"))
    }

    private static func entered(_ reply: Reply, in field: AXUIElement) -> Bool {
        if !reply.isOption {
            guard let text: String = attribute(field, kAXValueAttribute) else { return false }
            return text == reply.text || (classes(field).contains("ProseMirror") && text == reply.text + "\n")
        }
        let checked: NSNumber? = attribute(field, kAXValueAttribute)
        return checked?.intValue == 1 || attribute(field, kAXSelectedAttribute) == true
    }

    // Chromium's AXPress can return success without activating a radio. Use
    // Space on the verified button only. Never send Return to the conversation.
    private static func activate(_ target: AXUIElement, on page: Page,
                                 confirm: () async throws -> Void) async throws -> AXError {
        let role: String? = attribute(target,kAXRoleAttribute)
        guard (role == kAXRadioButtonRole || role == kAXButtonRole), !isComposer(target),
              target == page.field || target == page.action else { return .invalidUIElement }
        var pid: pid_t = 0
        if page.immediate, classes(page.panel).contains("@container/request-card"),
           AXUIElementGetPid(target,&pid) == .success, pid > 0,
           let app = NSRunningApplication(processIdentifier: pid), app.isActive,
           AXUIElementSetAttributeValue(target,kAXFocusedAttribute as CFString,kCFBooleanTrue) == .success {
            try await Task.sleep(for:.milliseconds(50))
            try await confirm()
            let root = AXUIElementCreateApplication(pid)
            guard app.isActive, !app.isTerminated,
                  attribute(target,kAXEnabledAttribute) == true,
                  attribute(target,kAXFocusedAttribute) == true,
                  attribute(root,kAXFocusedUIElementAttribute) == target,
                  let down = CGEvent(keyboardEventSource:nil, virtualKey:49, keyDown:true),
                  let up = CGEvent(keyboardEventSource:nil, virtualKey:49, keyDown:false) else {
                throw RemoteCodexError.detail("Mac 提问卡焦点已变化，回答已保留")
            }
            down.flags = []
            up.flags = []
            try Task.checkCancellation()
            down.postToPid(pid)
            up.postToPid(pid)
            return .success
        }
        try await confirm()
        return AXUIElementPerformAction(target,kAXPressAction as CFString)
    }

    static func submit(_ application: NSRunningApplication, home: URL, thread: String,
                       replies: [Reply], validate: () async throws -> Void) async throws {
        let unavailable = RemoteCodexError.detail("请在 Mac 上打开原对话并显示提问卡片")
        try checkAccess()
        // Use the same validated process and conversation as other desktop actions.
        if !application.isActive {
            try await validate()
            _ = application.activate(options: [])
            try await Task.sleep(for:.milliseconds(160))
        }
        guard application.isActive, let web = desktopArea(application, thread:thread),
              DesktopProjects.selected(home:home) == thread else { throw unavailable }
        try await fill(replies, in: web, validate: validate) {
            application.isActive && desktopArea(application, thread:thread) == web &&
                DesktopProjects.selected(home: home) == thread
        }
    }

    static func fill(_ replies: [Reply], in web: AXUIElement, validate: () async throws -> Void, selected: () -> Bool) async throws {
        let changed = RemoteCodexError.detail("请在 Mac 上打开原对话并显示提问卡片")
        guard Set(replies.map { questionLabel($0.question) }).count == replies.count else {
            throw RemoteCodexError.detail("有同名提问，请在 Mac 上核对")
        }
        for (index, reply) in replies.enumerated() {
            let last = index == replies.count - 1
            let mismatch = RemoteCodexError.detail("未能匹配 Mac 第 \(index + 1) 题，回答已保留")
            try await validate()
            var page: Page?
            for _ in 0..<15 {
                guard selected() else { throw changed }
                page = find(reply, last: last, in: web)
                if page != nil { break }
                try await Task.sleep(for: .milliseconds(65))
            }
            guard let page else { throw mismatch }
            let existing = entered(reply, in:page.field)
            if reply.isOption && page.immediate && existing {
                // An option picked on the Mac may already be advancing the card.
                try await Task.sleep(for:.milliseconds(320))
                if find(reply,last:last,in:web) != page { continue }
            }
            try await validate()
            guard selected(), find(reply,last:last,in:web) == page, selected(),
                  attribute(page.field,kAXEnabledAttribute) == true, entered(reply,in:page.field) == existing else { throw changed }
            if let editor = page.editor, !(existing && !reply.isOption), !blank(editor) {
                throw RemoteCodexError.detail("Mac 第 \(index + 1) 题已有输入，请先核对")
            }
            let wasDisabled = page.action.map { attribute($0,kAXEnabledAttribute) == false } ?? false
            let mayAdvance = page.immediate && !existing
            if !existing {
                if reply.isOption {
                    let result = try await activate(page.field, on:page) {
                        try await validate()
                        guard selected(), let fresh = find(reply,last:last,in:web),
                              fresh.panel == page.panel, fresh.field == page.field, fresh.editor == page.editor,
                              fresh.editor.map(blank) != false, attribute(page.field,kAXEnabledAttribute) == true,
                              !entered(reply,in:page.field), selected() else { throw changed }
                    }
                    guard result == .success || result == .cannotComplete else { throw mismatch }
                    if result == .cannotComplete { continue }
                } else {
                    _ = AXUIElementSetAttributeValue(page.field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                    try await Task.sleep(for: .milliseconds(80))
                    try await validate()
                    guard selected(), let focused = find(reply,last:last,in:web),
                          focused.panel == page.panel, focused.editor == page.field, focused.field == page.field, selected(),
                          attribute(page.field,kAXFocusedAttribute) == true, blank(page.field),
                          AXUIElementSetAttributeValue(page.field, kAXValueAttribute as CFString, reply.text as CFString) == .success else {
                        throw mismatch
                    }
                }
            }
            var advanced = false
            for attempt in 0..<12 {
                try await Task.sleep(for: .milliseconds(85))
                guard selected() else { throw changed }
                guard let fresh = find(reply, last: last, in: web) else {
                    if mayAdvance { advanced = true; break }
                    if !last, find(replies[index + 1], last: index + 2 == replies.count, in: web) != nil {
                        advanced = true
                        break
                    }
                    continue
                }
                if mayAdvance {
                    guard fresh.panel == page.panel, fresh.field == page.field else { throw changed }
                    // Immediate cards animate the selection before advancing.
                    if attempt < 3 { continue }
                }
                let legacyButton = reply.isOption && !page.immediate && wasDisabled && fresh.field == page.field &&
                    attribute(fresh.field, kAXRoleAttribute) == kAXButtonRole
                guard let action = fresh.action, (entered(reply, in: fresh.field) || legacyButton),
                      attribute(action, kAXEnabledAttribute) == true else { continue }
                let result = try await activate(action, on:fresh) {
                    try await validate()
                    guard selected(), let current = find(reply, last: last, in: web),
                          current == fresh, (legacyButton || entered(reply, in: current.field)),
                          !reply.isOption || current.editor.map(blank) != false,
                          attribute(action, kAXEnabledAttribute) == true, selected() else { throw changed }
                }
                guard result == .success || result == .cannotComplete else { throw changed }
                advanced = true
                break
            }
            if !advanced {
                if mayAdvance { throw RemoteCodexError.unconfirmed("Mac 未确认第 \(index + 1) 题的选择，回答已保留") }
                throw mismatch
            }
        }
    }
}

import AppKit
import ApplicationServices

extension DesktopQuestionControl {
    enum Action {
        case send, queue, steer

        init?(_ title: String) {
            switch title {
            case "发送", "傳送", "傳送訊息", "Send", "Send message": self = .send
            case "排队", "排隊", "排队发送", "排入队列", "入队", "加入队列", "加入佇列", "队列", "佇列", "跟随", "Queue": self = .queue
            case "引导", "引導", "Steer": self = .steer
            default: return nil
            }
        }
    }

    static func classes(_ node: AXUIElement) -> [String] { attribute(node, "AXDOMClassList") ?? [] }

    // Only explicit desktop actions may restore a window. Polling the desktop never changes focus.
    static func restoreWindow(_ app: NSRunningApplication, thread: String?,
                              validate: () async throws -> Void) async throws {
        try checkAccess()
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.35)
        let windows: [AXUIElement] = attribute(root, kAXWindowsAttribute) ?? []
        func selected() -> AXUIElement? {
            attribute(root, kAXFocusedWindowAttribute) ?? attribute(root, kAXMainWindowAttribute)
        }
        let issue = RemoteCodexError.detail("无法确认 ChatGPT 窗口，请在 Mac 打开目标对话")
        let matches = windows.count > 1 ? windows.filter { window in
            guard let thread, let web = area(window) else { return false }
            return matchesThread(web, thread: thread, requireExplicit: true)
        } : []
        guard matches.count <= 1, let window = matches.first ?? selected() ?? (windows.count == 1 ? windows.first : nil),
              (attribute(window, "AXSheets") as [AXUIElement]?)?.isEmpty != false else { throw issue }
        let minimized = attribute(window, kAXMinimizedAttribute) == true
        if !minimized && !app.isHidden && window == selected() { return }
        guard windows.count <= 1 || matches.count == 1 || (!minimized && window == selected()) else { throw issue }
        try await validate()
        guard !app.isTerminated, (attribute(root, kAXWindowsAttribute) as [AXUIElement]?)?.contains(window) == true else {
            throw issue
        }
        if app.isHidden { _ = app.unhide() }
        if minimized {
            let result = AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            guard result == .success || result == .cannotComplete else { throw issue }
        }
        _ = app.activate(options: [])
        _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        for _ in 0..<30 {
            try await Task.sleep(for: .milliseconds(100))
            guard !app.isTerminated else { throw issue }
            if app.isActive, selected() == window, attribute(window, kAXMinimizedAttribute) == false,
               (attribute(window, "AXSheets") as [AXUIElement]?)?.isEmpty != false, area(window) != nil {
                try await validate()
                guard app.isActive, selected() == window else { throw issue }
                return
            }
        }
        throw RemoteCodexError.detail("ChatGPT 窗口未能恢复，请在 Mac 查看")
    }

    static func windowArea(_ app: NSRunningApplication) -> AXUIElement? {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.35)
        guard let window: AXUIElement = attribute(root, kAXFocusedWindowAttribute) ?? attribute(root, kAXMainWindowAttribute),
              attribute(window, kAXMinimizedAttribute) != true,
              (attribute(window, "AXSheets") as [AXUIElement]?)?.isEmpty != false else { return nil }
        return area(window)
    }

    static func press(_ button: AXUIElement, issue: String) throws {
        try Task.checkCancellation()
        guard attribute(button, kAXEnabledAttribute) == true,
              AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else {
            throw RemoteCodexError.detail(issue)
        }
    }

    // Sidebar navigation stays inside the running app. Do not use LaunchServices,
    // which can relaunch ChatGPT if the target process exits.
    static func select(_ app: NSRunningApplication, home: URL, thread: DesktopIndex.Thread?, project: String?,
                       validate: () async throws -> Void) async throws -> Composer {
        try await restoreWindow(app, thread: thread?.id, validate: validate)
        let issue = RemoteCodexError.detail("请在 Mac 展开目标对话并保持输入框可见")
        guard let web = windowArea(app) else { throw issue }
        if thread == nil || DesktopProjects.selected(home: home) != thread?.id,
           let activeID = DesktopProjects.selected(home: home),
           let active = Composer(app:app, home:home, web:web, thread:activeID, project:nil) {
            try active.empty()
        }
        if let thread, DesktopProjects.selected(home: home) != thread.id {
            let title = thread.name
            let candidates = search(web, key: "AXButtonSearchKey", text: title, visibleOnly: false).filter {
                label($0) == title && classes($0).contains("before:pointer-events-auto") && !inConversation($0, web: web)
            }
            guard !title.isEmpty, candidates.count == 1, let button = candidates.first else { throw issue }
            try await validate()
            guard windowArea(app) == web, label(button) == title else { throw issue }
            try press(button, issue: "请在 Mac 打开目标对话")
        } else if thread == nil {
            let names = project.map { ["在 \($0) 中开始新聊天","Start new chat in \($0)","New chat in \($0)"] }
                ?? ["新聊天","新对话","New chat"]
            let candidates = search(web, key: "AXButtonSearchKey", visibleOnly: false).filter {
                names.contains(label($0)) && !inConversation($0, web: web) &&
                    (project != nil || classes($0).contains("cursor-interaction") || classes($0).contains("focus-visible:outline-solid"))
            }
            guard candidates.count == 1, let button = candidates.first else {
                throw RemoteCodexError.detail("请在 Mac 展开侧边栏及目标项目")
            }
            try await validate()
            guard windowArea(app) == web, names.contains(label(button)) else { throw issue }
            try press(button, issue: "Mac 未能新建对话")
            try await Task.sleep(for: .milliseconds(350))
        }
        for _ in 0..<28 {
            if let current = windowArea(app),
               let composer = Composer(app: app, home: home, web: current, thread: thread?.id, project: project),
               composer.matches() {
                try await Task.sleep(for: .milliseconds(140))
                if composer.matches() { return composer }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw issue
    }

    @MainActor struct Composer {
        let app: NSRunningApplication
        let home: URL
        let web: AXUIElement
        let thread: String?
        let project: String?
        let field: AXUIElement
        let panel: AXUIElement
        private let changed = RemoteCodexError.detail("桌面对话或输入框已变化，请核对 Mac")
        private let draft = RemoteCodexError.detail("Mac 输入框已有草稿或附件，已保留两端内容")

        init?(app: NSRunningApplication, home: URL, web: AXUIElement, thread: String?, project: String?) {
            let fields = search(web, key: "AXTextFieldSearchKey", visibleOnly: false).filter {
                classes($0).contains("ProseMirror") && inConversation($0, web: web)
            }
            guard fields.count == 1, let field = fields.first else { return nil }
            var node = field
            for _ in 0..<9 {
                guard let parent: AXUIElement = attribute(node, kAXParentAttribute), parent != web,
                      attribute(parent, kAXSubroleAttribute) != "AXLandmarkMain" else { return nil }
                node = parent
                let buttons = search(node, key: "AXButtonSearchKey", visibleOnly: false)
                if buttons.contains(where: { classes($0).contains("h-token-button-composer") }) {
                    self.app = app
                    self.home = home
                    self.web = web
                    self.thread = thread
                    self.project = project
                    self.field = field
                    panel = node
                    return
                }
            }
            return nil
        }

        func matches() -> Bool {
            guard !app.isTerminated, windowArea(app) == web, inConversation(field, web: web),
                  classes(field).contains("ProseMirror"), attribute(field, kAXEnabledAttribute) == true else { return false }
            if let thread {
                return DesktopProjects.selected(home: home) == thread && desktopArea(app, thread: thread) == web
            }
            guard let path = DesktopProjects.route(home: home), ["/", "/new", "/new-thread", "/home"].contains(path) else { return false }
            let labels = search(web, key: "AXButtonSearchKey").filter { inConversation($0, web: web) }.map(label)
            if let project { return labels.contains(project) || labels.contains("项目 " + project) }
            let known = Set(DesktopProjects(home: home).byID.values.map(\.name))
            return known.isDisjoint(with: labels)
        }

        private func buttons() -> [AXUIElement] { search(panel, key: "AXButtonSearchKey", visibleOnly: false) }
        private func content() -> String? {
            let text: String? = attribute(field, kAXValueAttribute)
            return text?.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .newlines)
        }
        private func attachments() -> [AXUIElement] {
            buttons().filter { node in
                let title = label(node)
                return ["移除","删除附件","删除图片","移除附件","移除图片","Remove ","Remove","Delete attachment"].contains {
                    title.hasPrefix($0)
                } || classes(node).contains { $0.lowercased().contains("attachmentremove") }
            }
        }
        func empty() throws {
            guard matches() else { throw changed }
            guard content() == "", attachments().isEmpty, !buttons().contains(where: {
                Action(label($0)) != nil && isComposer($0) && attribute($0,kAXEnabledAttribute) == true
            }) else { throw draft }
        }

        private func picker() -> AXUIElement? {
            let list = buttons().filter {
                let name = label($0).lowercased()
                return classes($0).contains("h-token-button-composer") &&
                    (name.contains("gpt-") || name.contains("gpt ") || ["选择模型","模型","select model"].contains(name))
            }
            return list.count == 1 ? list.first : nil
        }
        private func compact(_ text: String) -> String {
            text.lowercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "·" }
        }
        private func check(_ choice: RemoteModelOptions.Choice, depth: Bool) -> Bool {
            guard let button = picker() else { return false }
            let title = compact(label(button))
            let model = compact(choice.name)
            guard title.hasPrefix(model) else { return false }
            let suffix = String(title.dropFirst(model.count))
            if depth, let level = choice.depth {
                return RemoteModelOptions.levels[level]?.contains { compact($0) == suffix } == true
            }
            return suffix.isEmpty || RemoteModelOptions.levels.values.joined().contains { compact($0) == suffix }
        }

        // Electron puts menus in a portal at the end of the page. A search from
        // the beginning can hit the AX result limit in long conversations.
        private func menu() -> [AXUIElement] {
            var result = [AXUIElement]()
            var remaining = 220
            func visit(_ node: AXUIElement, depth: Int, inMenu: Bool) {
                guard depth < 14, remaining > 0 else { return }
                remaining -= 1
                let role: String = attribute(node, kAXRoleAttribute) ?? ""
                let subrole: String = attribute(node, kAXSubroleAttribute) ?? ""
                guard !["AXLandmarkMain","AXLandmarkNavigation","AXLandmarkComplementary"].contains(subrole),
                      !["AXStaticText","AXImage","AXTextArea"].contains(role) else { return }
                if ["AXMenuItem","AXMenuItemRadio","AXMenuItemCheckbox"].contains(role)
                    || (inMenu && ["AXRadioButton","AXCheckBox","AXButton"].contains(role)) {
                    result.append(node)
                    return
                }
                let children: [AXUIElement] = attribute(node,kAXChildrenAttribute) ?? []
                for child in children.reversed() {
                    visit(child, depth:depth+1, inMenu:inMenu || role == "AXMenu")
                }
            }
            visit(web, depth:0, inMenu:false)
            return result
        }

        private func choose(_ labels: [String], issue: String) async throws {
            let names = Set(labels.map(compact))
            for _ in 0..<10 {
                try await Task.sleep(for: .milliseconds(80))
                guard matches() else { throw changed }
                let targets = menu().filter { names.contains(compact(label($0))) }
                if targets.count == 1, let target = targets.first {
                    try press(target, issue: issue)
                    try await Task.sleep(for: .milliseconds(220))
                    return
                }
            }
            throw RemoteCodexError.detail(issue)
        }

        private func openPicker() async throws {
            guard matches(), let button = picker() else { throw changed }
            if attribute(button,kAXExpandedAttribute) == true { return }
            guard menu().isEmpty else { throw RemoteCodexError.detail("请先关闭 Mac 上的菜单") }
            try press(button, issue: "请在 Mac 打开模型选择器")
            try await Task.sleep(for: .milliseconds(180))
        }

        private func adjustSlider(_ choice: RemoteModelOptions.Choice, target: String, issue: String) async throws {
            let order = ["none","minimal","low","medium","high","xhigh","max","ultra","persistent"]
            guard let goal = order.firstIndex(of:target) else { throw RemoteCodexError.detail(issue) }
            var prior: Int?
            for _ in order {
                guard matches(), check(choice, depth:false), let button = picker(),
                      let current = order.firstIndex(where: { level in
                          let title = compact(label(button))
                          return RemoteModelOptions.levels[level]?.contains { title == compact(choice.name) + compact($0) } == true
                      }), prior != current else { throw RemoteCodexError.detail(issue) }
                if current == goal { return }
                prior = current
                let controls = menu().filter { node in
                    classes(node).contains(where: { $0.hasPrefix("SliderKeyboardControl-") }) &&
                        !["持续","持續","Persistent"].contains(label(node))
                }
                guard controls.count == 1, let control = controls.first else { throw RemoteCodexError.detail(issue) }
                _ = AXUIElementSetAttributeValue(control,kAXFocusedAttribute as CFString,kCFBooleanTrue)
                try await Task.sleep(for:.milliseconds(80))
                guard matches(), app.isActive, attribute(control,kAXFocusedAttribute) == true,
                      attribute(button,kAXExpandedAttribute) == true else { throw changed }
                let code: CGKeyCode = goal > current ? 124 : 123
                try post(code, flags:[])
                try await Task.sleep(for:.milliseconds(180))
            }
            throw RemoteCodexError.detail(issue)
        }

        func configure(_ choice: RemoteModelOptions.Choice) async throws {
            try empty()
            let issue = "未能确认所选模型和思考深度，请在 Mac 输入框选择后再操作"
            if !check(choice, depth: false) {
                try await openPicker()
                if !menu().contains(where: { compact(label($0)) == compact(choice.name) }) {
                    try await choose(["选择模型","選擇模型","Select model","更多模型","More models"], issue: issue)
                }
                try await choose([choice.name], issue: issue)
            }
            if let depth = choice.depth, !check(choice, depth: true) {
                try await openPicker()
                let names = RemoteModelOptions.levels[depth] ?? []
                if depth == "persistent" || menu().contains(where: { names.contains(label($0)) }) {
                    try await choose(names, issue: issue)
                } else {
                    try await adjustSlider(choice, target: depth, issue: issue)
                }
            }
            if let fast = choice.fast {
                try await openPicker()
                let on = ["启用快速模式","开启快速模式","Enable fast mode"]
                let off = ["启用标准模式","开启标准模式","Enable standard mode"]
                let controls = menu().filter { (on + off).contains(label($0)) }
                guard controls.count == 1, let toggle = controls.first else {
                    throw RemoteCodexError.detail("请在 Mac 输入框核对速度设置")
                }
                if on.contains(label(toggle)) == fast {
                    try press(toggle, issue: "未能切换速度")
                    try await Task.sleep(for: .milliseconds(180))
                    try await openPicker()
                    guard menu().contains(where: { (fast ? off : on).contains(label($0)) }) else {
                        throw RemoteCodexError.detail("请在 Mac 核对速度设置")
                    }
                }
            }
            if let button = picker(), matches(), attribute(button,kAXExpandedAttribute) == true {
                try press(button, issue: issue)
                try await Task.sleep(for: .milliseconds(140))
            }
            guard check(choice, depth: true), menu().isEmpty else { throw RemoteCodexError.detail(issue) }
        }

        private func key(_ code: CGKeyCode, flags: CGEventFlags) throws {
            guard matches(), app.isActive, attribute(field, kAXFocusedAttribute) == true else { throw changed }
            try post(code, flags: flags)
        }

        private func post(_ code: CGKeyCode, flags: CGEventFlags) throws {
            try Task.checkCancellation()
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else { throw changed }
            down.flags = flags
            up.flags = flags
            down.postToPid(app.processIdentifier)
            up.postToPid(app.processIdentifier)
        }

        private func focus() async throws {
            guard matches() else { throw changed }
            if !app.isActive { _ = app.activate(options: []) }
            try await Task.sleep(for: .milliseconds(110))
            guard matches(), app.isActive else { throw changed }
            _ = AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            try await Task.sleep(for: .milliseconds(90))
            guard matches(), attribute(field, kAXFocusedAttribute) == true else { throw changed }
        }

        // Paste file URLs only into the verified desktop composer. Restore the user's
        // clipboard unless another application has replaced it in the meantime.
        private func paste(_ files: [URL]) async throws {
            let board = NSPasteboard.general
            let before = board.changeCount
            let issue = RemoteCodexError.detail("附件未确认，请核对 Mac 输入框")
            let saved = try (board.pasteboardItems ?? []).map { item in
                let copy = NSPasteboardItem()
                for kind in item.types {
                    guard let bytes = item.data(forType: kind), copy.setData(bytes, forType: kind) else { throw issue }
                }
                return copy
            }
            guard before == board.changeCount else { throw issue }
            board.clearContents()
            let written = board.writeObjects(files as [NSURL])
            let marker = board.changeCount
            defer {
                if board.changeCount == marker {
                    board.clearContents()
                    if !saved.isEmpty { board.writeObjects(saved) }
                }
            }
            guard written else { throw issue }
            try key(9, flags: .maskCommand)
            for _ in 0..<36 {
                try await Task.sleep(for: .milliseconds(110))
                guard matches(), board.changeCount == marker else { throw issue }
                if attachments().count == files.count { return }
            }
            throw issue
        }

        func submit(_ action: Action, text: String, files: [URL], choice: RemoteModelOptions.Choice?,
                    validate: () async throws -> Void) async throws {
            try empty()
            if let choice {
                try await validate()
                if !app.isActive {
                    _ = app.activate(options: [])
                    try await Task.sleep(for: .milliseconds(160))
                }
                guard app.isActive else { throw changed }
                try await configure(choice)
            }
            try await validate()
            try await focus()
            try empty()
            if !text.isEmpty {
                guard AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, text as CFString) == .success else {
                    throw RemoteCodexError.detail("无法填写 Mac 输入框")
                }
                try await Task.sleep(for: .milliseconds(180))
            }
            guard matches(), content() == text, attachments().isEmpty else { throw changed }
            if !files.isEmpty { try await paste(files) }
            try await Task.sleep(for: .milliseconds(180))
            try await validate()
            try Task.checkCancellation()
            guard matches(), app.isActive, attribute(field,kAXFocusedAttribute) == true,
                  content() == text, attachments().count == files.count,
                  choice.map({ check($0, depth: true) }) ?? true else { throw changed }
            let targets = buttons().filter { isComposer($0) && Action(label($0)) != nil && attribute($0,kAXEnabledAttribute) == true }
            guard targets.count == 1, let target = targets.first, let current = Action(label(target)) else {
                throw RemoteCodexError.detail("Mac 未显示可用的发送操作，请核对输入框")
            }
            guard matches(), content() == text, attribute(target, kAXEnabledAttribute) == true,
                  Action(label(target)) == current else { throw changed }
            if current == action {
                let result = AXUIElementPerformAction(target, kAXPressAction as CFString)
                guard result == .success || result == .cannotComplete else { throw changed }
            } else {
                guard action != .send, current != .send, content() == text else { throw changed }
                // The desktop's one-message alternate action never changes the user's default.
                let flags = try DesktopShortcut.alternate(home: home)
                guard matches(), Action(label(target)) == current else { throw changed }
                try key(36, flags: flags)
            }
        }
    }
}

enum DesktopShortcut {
    static func alternate(home: URL) throws -> CGEventFlags {
        let issue = RemoteCodexError.detail("无法确认 Mac 的跟随快捷键，请核对键盘设置")
        let values = DesktopIndex(home: home).rows(DesktopIndex.settings, """
            SELECT DISTINCT value FROM settings WHERE key IN ('composerEnterBehavior','composer-enter-behavior','electron-initial-composer-enter-behavior')
            """).compactMap { try? JSONDecoder().decode(String.self, from: Data($0[0].utf8)) }
        guard values.count < 2 else { throw issue }
        var behavior = values.first ?? "enter"
        let config = home.appendingPathComponent("config.toml")
        if FileManager.default.fileExists(atPath: config.path) {
            guard let contents = try? String(contentsOf: config, encoding: .utf8) else { throw issue }
            for raw in contents.split(separator: "\n") {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("#") { continue }
                if line.contains("composer.submit") || line.contains("composer.queue") || line.contains("composer.steer") { throw issue }
                if line.contains("composerEnterBehavior") || line.contains("composer_enter_behavior") {
                    guard let value = line.split(separator: "=").last else { throw issue }
                    behavior = String(value).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                }
            }
        }
        switch behavior {
        case "enter": return .maskCommand
        case "cmdAlways","cmdIfMultiline": return [.maskCommand,.maskShift]
        default: throw issue
        }
    }
}

import AppKit
import ApplicationServices
import Carbon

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
        guard matches.count <= 1, let window = matches.first ?? selected() ?? (windows.count == 1 ? windows.first : nil), window != root,
              (attribute(window, "AXSheets") as [AXUIElement]?)?.isEmpty != false else { throw issue }
        let minimized = attribute(window, kAXMinimizedAttribute) == true
        // A main window alone does not establish that the web editor is accessible.
        if !minimized && !app.isHidden && window == selected() && area(window) != nil { return }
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
        let selected: AXUIElement? = attribute(root, kAXFocusedWindowAttribute) ?? attribute(root, kAXMainWindowAttribute)
        let windows: [AXUIElement] = selected == nil ? attribute(root,kAXWindowsAttribute) ?? [] : []
        guard let window = selected ?? (windows.count == 1 ? windows.first : nil), window != root,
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

    private static func openNewChat(_ button: AXUIElement, in web: AXUIElement, app: NSRunningApplication,
                                    validate: () async throws -> Void) async throws {
        let name = label(button)
        let root = AXUIElementCreateApplication(app.processIdentifier)
        let issue = RemoteCodexError.detail("未能打开新对话，请核对 Mac 上的项目")
        func live() -> Bool {
            !app.isTerminated && windowArea(app) == web && label(button) == name &&
                attribute(button,kAXRoleAttribute) == kAXButtonRole && attribute(button,kAXEnabledAttribute) == true &&
                !inConversation(button,web:web)
        }
        // The nested '+' reports AXPress success even when only the parent
        // project expands. Activate the exact focused button via its native key.
        if !app.isActive {
            _ = app.activate(options:[])
            for _ in 0..<15 where !app.isActive { try await Task.sleep(for:.milliseconds(50)) }
        }
        try await validate()
        guard app.isActive, live(),
              AXUIElementSetAttributeValue(button,kAXFocusedAttribute as CFString,kCFBooleanTrue) == .success else {
            throw issue
        }
        for _ in 0..<12 {
            try await Task.sleep(for:.milliseconds(50))
            if attribute(root,kAXFocusedUIElementAttribute) == button { break }
        }
        try await validate()
        guard live(), app.isActive, attribute(button,kAXFocusedAttribute) == true,
              attribute(root,kAXFocusedUIElementAttribute) == button else { throw issue }
        try postKey(49,flags:[],to:app)
    }

    static func sidebarProject(_ row: AXUIElement, web: AXUIElement) -> String? {
        var node = row
        for _ in 0..<16 {
            guard let parent: AXUIElement = attribute(node,kAXParentAttribute), parent != web else { break }
            if classes(parent).contains("group/cwd") { return label(parent) }
            node = parent
        }
        return nil
    }

    enum SidebarDestination {
        case row(AXUIElement), collapsed(AXUIElement), missing, ambiguous
    }

    // ChatGPT mirrors the same row under its project and in Recents. Neither the
    // number nor the order of title matches identifies the destination.
    static func sidebarDestination(_ web: AXUIElement, home: URL, thread: DesktopIndex.Thread)
        -> SidebarDestination {
        let title = thread.name
        guard !title.isEmpty else { return .missing }
        let candidates = search(web,key:"AXButtonSearchKey",text:title,visibleOnly:false).filter {
            label($0) == title && classes($0).contains("before:pointer-events-auto") && !inConversation($0,web:web)
        }
        if let exact = candidates.first(where: {
            matchesThread($0,thread:thread.id,requireExplicit:true) || attribute($0,"AXDOMIdentifier") == thread.id
        }) { return .row(exact) }
        let rows = candidates.filter {
            let identifier: String = attribute($0,"AXDOMIdentifier") ?? ""
            return UUID(uuidString:identifier) == nil && matchesThread($0,thread:thread.id)
        }
        let matches = DesktopIndex(home:home).rows("state_5.sqlite", """
            SELECT id,cwd,project_id FROM threads WHERE \(DesktopIndex.visible) AND coalesce(nullif(name,''),title)=? LIMIT 65
            """,title)
        if matches.count == 1, matches.first?.first == thread.id, let row = rows.first { return .row(row) }
        let projects = DesktopProjects(home:home)
        if let project = projects.project(thread.id,id:thread.project,directory:thread.directory),
           !project.name.isEmpty, projects.ordered.filter({ $0.name == project.name }).count == 1 {
            // A collapsed or truncated list may expose only the *other* chat
            // with this title in the same project. Check hidden matches as well.
            guard matches.count <= 64, matches.filter({
                projects.project($0[0],id:$0[2],directory:$0[1])?.id == project.id
            }).map({ $0[0] }) == [thread.id] else { return .ambiguous }
            let scoped = rows.filter { sidebarProject($0,web:web) == project.name }
            if scoped.count == 1, let row = scoped.first { return .row(row) }
            if scoped.isEmpty {
                let headers = search(web,key:"AXButtonSearchKey",text:project.name,visibleOnly:false).filter {
                    label($0) == project.name && classes($0).contains("cursor-interaction") &&
                    !classes($0).contains("before:pointer-events-auto") && !inConversation($0,web:web) &&
                    sidebarProject($0,web:web) == project.name && attribute($0,kAXExpandedAttribute) == false
                }
                if headers.count == 1, let header = headers.first { return .collapsed(header) }
            }
        }
        return rows.isEmpty ? .missing : .ambiguous
    }

    // Address the already running process only. A successful GURL event is
    // just a navigation request; the route still has to be confirmed below.
    static func requestThreadURL(_ app: NSRunningApplication, thread: String,
                                 validate: () async throws -> Void) async throws -> Bool {
        guard UUID(uuidString:thread)?.uuidString.lowercased() == thread, !app.isTerminated else { return false }
        let pid = app.processIdentifier
        let allowed = await Task.detached {
            let target = NSAppleEventDescriptor(processIdentifier:pid)
            return AEDeterminePermissionToAutomateTarget(target.aeDesc,AEEventClass(kInternetEventClass),
                                                         AEEventID(kAEGetURL),false) == noErr
        }.value
        guard allowed else { return false }
        try await validate()
        try Task.checkCancellation()
        guard !app.isTerminated, NSRunningApplication(processIdentifier:pid) == app else { return false }
        let event = NSAppleEventDescriptor(eventClass:AEEventClass(kInternetEventClass),eventID:AEEventID(kAEGetURL),
            targetDescriptor:NSAppleEventDescriptor(processIdentifier:pid),returnID:AEReturnID(kAutoGenerateReturnID),
            transactionID:AETransactionID(kAnyTransactionID))
        event.setParam(NSAppleEventDescriptor(string:"codex://threads/" + thread),forKeyword:AEKeyword(keyDirectObject))
        return AESendMessage(event.aeDesc,nil,AESendMode(kAENoReply | kAENeverInteract),60) == noErr
    }

    // Sidebar navigation stays inside the running app. Do not use LaunchServices,
    // which can relaunch ChatGPT if the target process exits.
    static func navigate(_ app: NSRunningApplication, home: URL, thread: DesktopIndex.Thread?, project: String?,
                         validate: () async throws -> Void) async throws {
        try await restoreWindow(app, thread: thread?.id, validate: validate)
        let issue = RemoteCodexError.detail("请在 Mac 展开目标对话并保持输入框可见")
        guard let web = windowArea(app) else { throw issue }
        // Navigation uses ChatGPT's own per-thread draft storage. Never edit the departing field.
        if let thread, DesktopProjects.selected(home:home) != thread.id || !matchesThread(web,thread:thread.id) {
            try await openSidebarIfHidden(app,web:web,validate:validate)
            try await validate()
            guard windowArea(app) == web else { throw issue }
            var destination = sidebarDestination(web,home:home,thread:thread)
            if case .collapsed(let header) = destination {
                try press(header,issue:"请在 Mac 展开目标项目")
                for _ in 0..<12 {
                    try await Task.sleep(for:.milliseconds(100))
                    try await validate()
                    guard windowArea(app) == web else { throw issue }
                    destination = sidebarDestination(web,home:home,thread:thread)
                    if case .row = destination { break }
                }
            }
            if case .row(let button) = destination {
                guard label(button) == thread.name else { throw issue }
                try press(button,issue:"请在 Mac 打开目标对话")
            } else {
                guard app.bundleIdentifier == "com.openai.codex",
                      try await requestThreadURL(app,thread:thread.id,validate:validate) else {
                    if case .ambiguous = destination {
                        throw RemoteCodexError.detail("无法区分同名对话，请在 Mac 打开目标对话")
                    }
                    throw issue
                }
            }
        } else if thread == nil {
            // Opening another new chat can replace an existing project draft.
            if Composer(app:app,home:home,web:web,thread:nil,project:project)?.matches() == true { return }
            try await openSidebarIfHidden(app,web:web,validate:validate)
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
            try await openNewChat(button,in:web,app:app,validate:validate)
        }
        // A question, a stop button or a queue row can be usable even when the
        // message field is not mounted. These controls need only the right thread.
        guard let thread else { return }
        for _ in 0..<28 {
            if DesktopProjects.selected(home:home) == thread.id, desktopArea(app,thread:thread.id) != nil { return }
            try await Task.sleep(for:.milliseconds(100))
        }
        throw issue
    }

    static func currentModel(_ app: NSRunningApplication, home: URL, models: [RemoteModelOptions.Object],
                             thread: String? = nil, project: String? = nil) -> RemoteModelOptions.Object? {
        guard !models.isEmpty, let web = windowArea(app),
              let editor = Composer(app:app,home:home,web:web,thread:thread,project:project),
              var selection = editor.selection(models:models) else { return nil }
        let matched = editor.matches()
        guard thread == nil || matched else { return nil }
        selection["source"] = matched ? "composer" : "desktop"
        return selection
    }

    static func matchingComposer(_ app: NSRunningApplication, home: URL, thread: String?, project: String?) -> Composer? {
        guard let web = windowArea(app),
              let composer = Composer(app:app,home:home,web:web,thread:thread,project:project),
              composer.matches() else { return nil }
        return composer
    }

    static func select(_ app: NSRunningApplication, home: URL, thread: DesktopIndex.Thread?, project: String?,
                       validate: () async throws -> Void) async throws -> Composer {
        try await navigate(app,home:home,thread:thread,project:project,validate:validate)
        for _ in 0..<28 {
            if let composer = matchingComposer(app,home:home,thread:thread?.id,project:project) {
                try await Task.sleep(for: .milliseconds(140))
                if composer.matches() { return composer }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw RemoteCodexError.detail("请在 Mac 展开目标对话并保持输入框可见")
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

        init?(app: NSRunningApplication, home: URL, web: AXUIElement, thread: String?, project: String?) {
            let fields = search(web, key: "AXTextFieldSearchKey", visibleOnly: false).filter {
                classes($0).contains("ProseMirror") && inConversation($0, web: web)
            }
            // Question cards also use ProseMirror. Only the actual composer owns a
            // size-token-button-composer action in its own toolbar.
            let editors = fields.compactMap { field -> (AXUIElement, AXUIElement)? in
                var node = field
                for _ in 0..<9 {
                    guard let parent: AXUIElement = attribute(node, kAXParentAttribute), parent != web,
                          attribute(parent, kAXSubroleAttribute) != "AXLandmarkMain" else { return nil }
                    node = parent
                    let buttons = search(node, key: "AXButtonSearchKey", visibleOnly: false)
                    if buttons.contains(where: isComposer) {
                        guard search(node,key:"AXTextFieldSearchKey",visibleOnly:false)
                            .filter({ classes($0).contains("ProseMirror") }) == [field] else { return nil }
                        return (field, node)
                    }
                    if buttons.contains(where: { classes($0).contains("h-token-button-composer") }) { return nil }
                }
                return nil
            }
            guard editors.count == 1, let editor = editors.first else { return nil }
            self.app = app
            self.home = home
            self.web = web
            self.thread = thread
            self.project = project
            field = editor.0
            panel = editor.1
        }

        func matches() -> Bool {
            guard !app.isTerminated, inConversation(field, web: web),
                  classes(field).contains("ProseMirror"), attribute(field, kAXEnabledAttribute) == true else { return false }
            let layout = homeLayout()
            if let thread {
                return layout == nil && DesktopProjects.selected(home: home) == thread && desktopArea(app, thread: thread) == web
            }
            guard windowArea(app) == web, let path = DesktopProjects.route(home: home,homeComposer:layout != nil),
                  ["/", "/new", "/new-thread", "/home"].contains(path),
                  // The settings database can advance before the web view leaves the previous thread.
                  matchesThread(web, thread: "") else { return false }
            let labels = search(layout ?? web, key: "AXControlSearchKey", visibleOnly:false)
                .filter { inConversation($0, web: web) && $0 != field }.map(label)
            let prefixes = ["切换项目：","切换项目:","切換專案：","切換專案:","Switch project:","Switch project："]
            let selected = labels.compactMap { value -> String? in
                guard let prefix = prefixes.first(where: { value.hasPrefix($0) }) else { return nil }
                return value.dropFirst(prefix.count).trimmingCharacters(in:.whitespacesAndNewlines)
            }
            if !selected.isEmpty { return selected.count == 1 && selected.first == project }
            func showsProject(_ name: String) -> Bool {
                ["","项目 ","專案 ","Project "].contains { labels.contains($0 + name) }
            }
            if let project { return showsProject(project) }
            return !DesktopProjects(home: home).byID.values.contains { showsProject($0.name) }
        }

        private func homeLayout() -> AXUIElement? {
            var node = panel
            for _ in 0..<16 {
                if classes(node).contains("group/home-composer-layout") { return node }
                guard let parent: AXUIElement = attribute(node,kAXParentAttribute), parent != web,
                      attribute(parent,kAXSubroleAttribute) != "AXLandmarkMain" else { break }
                node = parent
            }
            return nil
        }

        private func buttons() -> [AXUIElement] { search(panel, key: "AXButtonSearchKey", visibleOnly: false) }
        private func value() -> String? {
            (attribute(field, kAXValueAttribute) as String?)?.replacingOccurrences(of: "\r\n", with: "\n")
        }
        private func contains(_ text: String) -> Bool {
            guard let raw = value() else { return false }
            return raw == text || text.isEmpty && raw == "\n"
        }

        func stillContainsDraft(_ text: String, fileCount: Int) -> Bool {
            guard !text.isEmpty || fileCount > 0,
                  let editor = matchingComposer(app,home:home,thread:thread,project:project),
                  editor.web == web, editor.panel == panel, editor.field == field else { return false }
            return editor.contains(text) && editor.attachments().count == fileCount
        }

        private func attachments() -> [AXUIElement] {
            buttons().filter { node in
                let title = label(node)
                return ["移除","删除附件","删除图片","删除文件","移除附件","移除图片","Remove","Delete attachment","Delete image"].contains {
                    title.hasPrefix($0)
                } || classes(node).contains { $0.lowercased().contains("attachmentremove") }
            }
        }
        private func actions() -> [AXUIElement] {
            buttons().filter { isComposer($0) && Action(label($0)) != nil && attribute($0,kAXEnabledAttribute) == true }
        }

        private struct Draft {
            let raw: String
            let text: String
            let replacement: String
            let selection: AXValue?
        }

        private func snapshot() throws -> Draft {
            guard matches(), let raw = value() else { throw changed }
            let blank = raw.isEmpty || raw == "\n"
            guard attachments().isEmpty, !raw.contains("\u{fffc}"),
                  search(field,key:"AXGraphicSearchKey",visibleOnly:false).isEmpty,
                  search(field,key:"AXLinkSearchKey",visibleOnly:false).isEmpty,
                  !blank || actions().isEmpty else {
                throw RemoteCodexError.detail("Mac 草稿含附件或引用，请先在 Mac 处理，以免一并发送")
            }
            // Chromium can flatten empty <p> elements out of AXValue. Preserve
            // paragraph boundaries and the trailing break ProseMirror uses for
            // a final empty line. Plain contenteditable fields have no groups.
            let blocks: [AXUIElement] = attribute(field, kAXChildrenAttribute) ?? []
            var text = blank ? "" : raw
            var replacement = text
            if blocks.count > 1, blocks.allSatisfy({ attribute($0, kAXRoleAttribute) == kAXGroupRole }) {
                let paragraphs = try blocks.map { block -> String in
                    let children: [AXUIElement] = attribute(block,kAXChildrenAttribute) ?? []
                    if children.isEmpty, attribute(block,kAXSubroleAttribute) == "AXEmptyGroup" { return "" }
                    guard children.count == 1, let line = children.first,
                          attribute(line,kAXRoleAttribute) == kAXStaticTextRole,
                          let body: String = attribute(line,kAXValueAttribute) else {
                        throw RemoteCodexError.detail("Mac 草稿含特殊格式，请先在 Mac 保留原稿")
                    }
                    return body
                }
                text = paragraphs.joined(separator:"\n")
                guard text.filter({ !$0.isNewline }) == raw.filter({ !$0.isNewline }) else { throw changed }
                replacement = text.hasSuffix("\n") ? text + "\n" : text
            } else if blocks.count == 1, let block = blocks.first,
                      attribute(block,kAXRoleAttribute) == kAXGroupRole, raw.hasSuffix("\n\n") {
                text.removeLast()
            }
            let range: CFTypeRef? = attribute(field,kAXSelectedTextRangeAttribute)
            return Draft(raw:raw, text:text, replacement:replacement,
                         selection: range.flatMap { CFGetTypeID($0) == AXValueGetTypeID() ? ($0 as! AXValue) : nil })
        }

        private func picker() -> AXUIElement? {
            let list = buttons().filter {
                let name = label($0).lowercased()
                return classes($0).contains("h-token-button-composer") &&
                    (name.hasPrefix("gpt-") || name.hasPrefix("gpt‑") || name.hasPrefix("gpt ") ||
                     ["选择模型","選擇模型","模型","select model"].contains(name))
            }
            return list.count == 1 ? list.first : nil
        }
        fileprivate func selection(models: [RemoteModelOptions.Object]) -> RemoteModelOptions.Object? {
            guard let button = picker() else { return nil }
            return RemoteModelOptions.selection(label(button),models:models)
        }

        private func check(_ choice: RemoteModelOptions.Choice, depth: Bool) -> Bool {
            guard let current = selection(models:[["id":choice.id,"name":choice.name]]) else { return false }
            return !depth || choice.depth == nil || current["depth"] as? String == choice.depth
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

        private func choose(_ labels: [String], issue: String, validate: () async throws -> Void) async throws {
            let names = Set(labels.map(RemoteModelOptions.compact))
            for _ in 0..<10 {
                try await Task.sleep(for: .milliseconds(80))
                guard matches() else { throw changed }
                let targets = menu().filter { names.contains(RemoteModelOptions.compact(label($0))) }
                if targets.count == 1, let target = targets.first {
                    try await validate()
                    guard matches(), names.contains(RemoteModelOptions.compact(label(target))) else { throw changed }
                    try press(target, issue: issue)
                    try await Task.sleep(for: .milliseconds(220))
                    return
                }
            }
            throw RemoteCodexError.detail(issue)
        }

        private func adjustSlider(_ choice: RemoteModelOptions.Choice, target: String, issue: String,
                                  validate: () async throws -> Void) async throws {
            let order = ["none","minimal","low","medium","high","xhigh","max","ultra","persistent"]
            guard let goal = order.firstIndex(of:target) else { throw RemoteCodexError.detail(issue) }
            var prior: Int?
            for _ in order {
                guard matches(), let button = picker(),
                      let currentDepth = selection(models:[["id":choice.id,"name":choice.name]])?["depth"] as? String,
                      let current = order.firstIndex(of:currentDepth), prior != current else {
                    throw RemoteCodexError.detail(issue)
                }
                if current == goal { return }
                prior = current
                let controls = menu().filter { node in
                    classes(node).contains(where: { $0.hasPrefix("SliderKeyboardControl-") }) &&
                        RemoteModelOptions.levels["persistent"]?.contains(label(node)) != true
                }
                guard controls.count == 1, let control = controls.first else { throw RemoteCodexError.detail(issue) }
                try await validate()
                guard matches(), picker() == button, attribute(button,kAXExpandedAttribute) == true else { throw changed }
                if !app.isActive { _ = app.activate(options: []) }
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

        private func configure(_ choice: RemoteModelOptions.Choice, validate: () async throws -> Void) async throws {
            let issue = "未能确认所选模型和思考深度，请在 Mac 输入框选择后再操作"
            guard matches(), let initial = picker() else { throw changed }
            guard attribute(initial,kAXExpandedAttribute) != true, menu().isEmpty else {
                throw RemoteCodexError.detail("请先关闭 Mac 上的菜单")
            }
            if check(choice,depth:true), choice.fast == nil { return }
            var opened: AXUIElement?
            func openPicker() async throws {
                try await validate()
                guard matches(), let button = picker() else { throw changed }
                if attribute(button,kAXExpandedAttribute) == true {
                    guard button == opened else { throw changed }
                    return
                }
                guard menu().isEmpty else { throw RemoteCodexError.detail("请先关闭 Mac 上的菜单") }
                try press(button, issue: "请在 Mac 打开模型选择器")
                opened = button
                try await Task.sleep(for: .milliseconds(180))
            }
            defer {
                if let opened, picker() == opened, matches(), attribute(opened,kAXExpandedAttribute) == true {
                    _ = AXUIElementPerformAction(opened, kAXPressAction as CFString)
                }
            }
            if !check(choice, depth: false) {
                try await openPicker()
                let names = [choice.name,choice.id].map(RemoteModelOptions.compact)
                if !menu().contains(where: { names.contains(RemoteModelOptions.compact(label($0))) }) {
                    try await choose(["选择模型","選擇模型","Select model","更多模型","More models"], issue:issue,validate:validate)
                }
                try await choose([choice.name,choice.id], issue:issue,validate:validate)
                guard check(choice,depth:false) else { throw RemoteCodexError.detail(issue) }
            }
            if let depth = choice.depth, !check(choice, depth: true) {
                try await openPicker()
                let names = RemoteModelOptions.levels[depth] ?? []
                let aliases = names.map(RemoteModelOptions.compact)
                if depth == "persistent" || menu().contains(where: { aliases.contains(RemoteModelOptions.compact(label($0))) }) {
                    try await choose(names, issue:issue,validate:validate)
                } else {
                    try await adjustSlider(choice, target:depth, issue:issue, validate:validate)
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
                    try await validate()
                    guard matches(), (fast ? on : off).contains(label(toggle)) else { throw changed }
                    try press(toggle, issue: "未能切换速度")
                    try await Task.sleep(for: .milliseconds(180))
                    try await openPicker()
                    guard menu().contains(where: { (fast ? off : on).contains(label($0)) }) else {
                        throw RemoteCodexError.detail("请在 Mac 核对速度设置")
                    }
                }
            }
            if let opened, picker() == opened, matches(), attribute(opened,kAXExpandedAttribute) == true {
                try press(opened, issue: issue)
                try await Task.sleep(for: .milliseconds(140))
            }
            guard matches(), check(choice, depth: true), menu().isEmpty else { throw RemoteCodexError.detail(issue) }
        }

        func switchModel(_ choice: RemoteModelOptions.Choice, models: [RemoteModelOptions.Object],
                         validate: () async throws -> Void) async throws -> RemoteModelOptions.Object {
            try await validate()
            guard matches(), let draft = value() else { throw changed }
            let files = attachments().map(label)
            func unchanged() async throws {
                try await validate()
                guard matches(), draft == value(), files == attachments().map(label) else { throw changed }
            }
            try await configure(choice, validate:unchanged)
            try await unchanged()
            guard var result = selection(models:models), result["model"] as? String == choice.id,
                  choice.depth == nil || result["depth"] as? String == choice.depth else { throw changed }
            if let fast = choice.fast {
                guard (result["fast"] as? Bool ?? fast) == fast else { throw changed }
                result["fast"] = fast
            }
            return result
        }

        private func key(_ code: CGKeyCode, flags: CGEventFlags) throws {
            guard matches(), app.isActive, attribute(field, kAXFocusedAttribute) == true else { throw changed }
            try post(code, flags: flags)
        }

        private func post(_ code: CGKeyCode, flags: CGEventFlags) throws {
            try postKey(code, flags:flags, to:app)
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
        private func paste(_ files: [URL], alongside text: String) async throws {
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
            guard written, attachments().isEmpty, contains(text) else { throw issue }
            try key(9, flags: .maskCommand)
            for _ in 0..<36 {
                try await Task.sleep(for: .milliseconds(110))
                guard matches(), board.changeCount == marker else { throw issue }
                if attachments().count == files.count { return }
            }
            throw issue
        }

        private func write(_ text: String, replacing previous: String) throws {
            guard matches(), attachments().isEmpty, value() == previous else { throw changed }
            guard AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, text as CFString) == .success else {
                throw RemoteCodexError.detail("无法填写 Mac 输入框")
            }
        }

        // An AX write can succeed before the editor has applied its change. In
        // particular, do not reuse the enabled Send button of a previous draft.
        private func waitForText(_ text: String) async throws {
            for _ in 0..<16 {
                try await Task.sleep(for: .milliseconds(75))
                guard matches(), attachments().isEmpty else { throw changed }
                if contains(text), !text.isEmpty || actions().isEmpty { return }
            }
            throw RemoteCodexError.detail("Mac 输入框未同步，请核对桌面内容")
        }

        // Restore only into a cleared composer (or our own unsubmitted text).
        // Never replace a newer edit or put a Mac draft on the phone or clipboard.
        private func restore(_ original: Draft, replacing text: String, submitted: Bool) async -> Bool {
            var editor = self
            for _ in 0..<24 {
                if submitted { try? await Task.sleep(for: .milliseconds(90)) }
                if !editor.matches() {
                    guard submitted, let thread, windowArea(app) == web,
                          let fresh = Composer(app:app,home:home,web:web,thread:thread,project:project),
                          fresh.matches() else { return false }
                    editor = fresh
                }
                guard let current = editor.value() else { return false }
                if !submitted && current == original.raw { return true }
                let blank = current.isEmpty || current == "\n"
                let empty = blank && editor.actions().isEmpty
                if submitted && !empty && (blank || current == text) { continue }
                if !editor.attachments().isEmpty {
                    if submitted { continue }
                    return false
                }
                guard empty || !submitted && current == text else { return false }
                if empty && original.text.isEmpty { return true }
                do { try editor.write(original.replacement, replacing:current) } catch { return false }
                for _ in 0..<12 {
                    try? await Task.sleep(for: .milliseconds(75))
                    guard editor.matches() else { return false }
                    if editor.contains(original.replacement) {
                        if let selection = original.selection, attribute(editor.field,kAXFocusedAttribute) == true {
                            _ = AXUIElementSetAttributeValue(editor.field,kAXSelectedTextRangeAttribute as CFString,selection)
                        }
                        return true
                    }
                }
                return false
            }
            return false
        }

        func submit(_ action: Action, text: String, files: [URL], choice: RemoteModelOptions.Choice?,
                    recover: @MainActor (String) -> Void = DesktopDraftRecovery.show,
                    validate: () async throws -> Void) async throws {
            guard action != .queue else { throw RemoteCodexError.detail("跟随消息应等待当前任务完成") }
            let primary = try DesktopShortcut.primary(home:home, text:text)
            let original = try snapshot()
            if let choice {
                try await validate()
                if !app.isActive {
                    _ = app.activate(options: [])
                    try await Task.sleep(for: .milliseconds(160))
                }
                guard app.isActive else { throw changed }
                try await configure(choice, validate:validate)
            }
            try await validate()
            try await focus()
            try Task.checkCancellation()
            let focused = try snapshot()
            guard focused.text == original.text, focused.raw == original.raw else { throw changed }
            var edited = false
            do {
                if !original.text.isEmpty {
                    try write("", replacing:original.raw)
                    edited = true
                    try await waitForText("")
                }
                if !text.isEmpty {
                    let blank = try snapshot()
                    guard blank.text.isEmpty, attribute(field, kAXFocusedAttribute) == true else { throw changed }
                    try write(text, replacing:blank.raw)
                    edited = true
                    try await waitForText(text)
                }
                if !files.isEmpty { try await paste(files, alongside:text) }
                try await trigger(action, primary:primary, text:text, fileCount:files.count, choice:choice, validate:validate)
            } catch {
                // Unpairing or cancellation must not cancel restoration halfway through.
                if edited {
                    let restored = await Task { await restore(original, replacing:text, submitted:false) }.value
                    if !restored && !original.text.isEmpty {
                        recover(original.text)
                        throw RemoteCodexError.detail("手机消息未提交，原草稿已在 Mac 单独保留")
                    }
                }
                throw error
            }
            if !original.text.isEmpty {
                let restored = await Task { await restore(original, replacing:text, submitted:true) }.value
                if !restored { recover(original.text) }
            }
        }

        private func trigger(_ action: Action, primary: CGEventFlags, text: String, fileCount: Int,
                             choice: RemoteModelOptions.Choice?, validate: () async throws -> Void) async throws {
            // The desktop may briefly show the action for the previous draft.
            // Require a stable control, its meaning and the same attachments.
            var previous: AXUIElement?
            var previousAction: Action?
            var files: [AXUIElement] = []
            for _ in 0..<16 {
                try await Task.sleep(for:.milliseconds(90))
                guard matches(), app.isActive, attribute(field,kAXFocusedAttribute) == true,
                      contains(text) else { throw changed }
                let attached = attachments()
                guard attached.count == fileCount else { throw changed }
                let targets = actions()
                guard targets.count == 1, let target = targets.first, let current = Action(label(target)),
                      current == action || (action == .steer && current == .queue) else {
                    previous = nil
                    continue
                }
                guard target == previous, previousAction == current, files == attached else {
                    previous = target
                    previousAction = current
                    files = attached
                    continue
                }
                try await validate()
                let flags = current == action ? primary : try DesktopShortcut.alternate(home:home)
                guard try DesktopShortcut.primary(home:home,text:text) == primary,
                      stillContainsDraft(text,fileCount:fileCount), attachments() == files,
                      choice.map({ check($0,depth:true) }) ?? true,
                      actions() == [target], Action(label(target)) == current else { throw changed }
                // A button press may return success without submitting. Use one
                // native shortcut only, then wait for this message's receipt.
                try key(36, flags:flags)
                return
            }
            throw RemoteCodexError.detail(action == .steer ? "Mac 未显示可用的引导操作，请核对当前任务" : "Mac 未显示可用的发送操作，请核对输入框")
        }
    }

    private static func postKey(_ code: CGKeyCode, flags: CGEventFlags, to app: NSRunningApplication) throws {
        try Task.checkCancellation()
        guard app.isActive, !app.isTerminated,
              let down = CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:true),
              let up = CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:false) else {
            throw RemoteCodexError.detail("桌面焦点已变化，请核对 Mac")
        }
        down.flags = flags
        up.flags = flags
        down.postToPid(app.processIdentifier)
        up.postToPid(app.processIdentifier)
    }
}

enum DesktopShortcut {
    private enum Behavior: String { case enter, cmdAlways, cmdIfMultiline }

    static func primary(home: URL, text: String) throws -> CGEventFlags {
        switch try behavior(home: home) {
        case .enter: return []
        case .cmdAlways: return .maskCommand
        case .cmdIfMultiline: return text.contains(where: \.isNewline) ? .maskCommand : []
        }
    }

    static func alternate(home: URL) throws -> CGEventFlags {
        switch try behavior(home: home) {
        case .enter: return .maskCommand
        case .cmdAlways, .cmdIfMultiline: return [.maskCommand,.maskShift]
        }
    }

    private static func behavior(home: URL) throws -> Behavior {
        let issue = RemoteCodexError.detail("无法确认 Mac 的发送快捷键，请核对键盘设置")
        // An empty aggregate means no override. A failed query must not silently choose Return.
        let rows = DesktopIndex(home: home).rows(DesktopIndex.settings, """
            SELECT json_group_array(value) FROM settings
            WHERE key IN ('composerEnterBehavior','composer-enter-behavior','composer_enter_behavior',
                          'electron-initial-composer-enter-behavior')
            HAVING NOT EXISTS (SELECT 1 FROM settings WHERE key IN ('composer.submit','composer.queue','composer.steer'))
            """)
        let decoder = JSONDecoder()
        guard let raw = rows.first?.first,
              let values = try? decoder.decode([String].self, from: Data(raw.utf8)) else { throw issue }
        var choices = Set<String>()
        for value in values {
            guard let decoded = try? decoder.decode(String.self, from: Data(value.utf8)) else { throw issue }
            choices.insert(decoded)
        }
        let config = home.appendingPathComponent("config.toml")
        if FileManager.default.fileExists(atPath: config.path) {
            guard let contents = try? String(contentsOf: config, encoding: .utf8) else { throw issue }
            for raw in contents.split(whereSeparator: \.isNewline) {
                let line = raw.prefix { $0 != "#" }.trimmingCharacters(in: .whitespaces)
                let compact = line.filter { !$0.isWhitespace && !"\"'".contains($0) }
                if ["composer.submit","composer.queue","composer.steer"].contains(where: { compact.contains($0) }) { throw issue }
                let key = compact.prefix { $0 != "=" }
                guard let name = key.split(separator: ".").last,
                      ["composerEnterBehavior","composer_enter_behavior","composer-enter-behavior"].contains(String(name)) else { continue }
                guard let equal = line.firstIndex(of: "=") else { throw issue }
                let value = line[line.index(after:equal)...].trimmingCharacters(in: .whitespaces)
                guard value.count >= 2, value.first == value.last, value.first == "\"" || value.first == "'" else { throw issue }
                choices.insert(String(value.dropFirst().dropLast()))
            }
        }
        guard choices.count < 2, let behavior = Behavior(rawValue: choices.first ?? "enter") else { throw issue }
        return behavior
    }
}

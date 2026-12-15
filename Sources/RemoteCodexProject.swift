import AppKit
import ApplicationServices

extension DesktopQuestionControl {
    private static func projectDialog(_ item: AXUIElement, web: AXUIElement) -> AXUIElement? {
        var node = item
        for _ in 0..<32 {
            guard let parent: AXUIElement = attribute(node,kAXParentAttribute), parent != web else { break }
            if attribute(parent,kAXSubroleAttribute) == "AXApplicationDialog" { return parent }
            node = parent
        }
        return nil
    }

    static func openSidebarIfHidden(_ app:NSRunningApplication, web:AXUIElement,
                                    validate:() async throws -> Void) async throws {
        let labels = ["展开边栏","展开侧边栏","显示边栏","显示侧边栏","顯示側邊欄","Show sidebar","Expand sidebar"]
        let buttons = search(web,key:"AXButtonSearchKey").filter {
            labels.contains(label($0)) && !inConversation($0,web:web) && projectDialog($0,web:web) == nil
        }
        guard buttons.count == 1, let button = buttons.first else { return }
        try await validate()
        guard windowArea(app) == web, labels.contains(label(button)) else { throw RemoteCodexError.disconnected }
        try press(button,issue:"请在 Mac 展开侧边栏")
        try await Task.sleep(for:.milliseconds(300))
    }

    private static func projectNodes(_ dialog:AXUIElement) -> [AXUIElement] {
        var stack = [dialog], result = [AXUIElement]()
        while let node = stack.popLast(), result.count < 200 {
            result.append(node)
            if let children:[AXUIElement] = attribute(node,kAXChildrenAttribute) {
                stack.append(contentsOf:children.prefix(200).reversed())
            }
        }
        return result
    }

    static func createProject(_ app:NSRunningApplication, name:String,
                              beforeCreate:() async throws -> Void = {},
                              validate:() async throws -> Void) async throws {
        try await restoreWindow(app,thread:nil,validate:validate)
        let issue = RemoteCodexError.detail("请在 Mac 打开 Codex 侧边栏的「添加新项目」")
        guard let web = windowArea(app) else { throw issue }
        try await openSidebarIfHidden(app,web:web,validate:validate)
        let launch = ["添加新项目","新增專案","新增專案計畫","Add new project"]
        let buttons = search(web,key:"AXButtonSearchKey",visibleOnly:false).filter {
            launch.contains(label($0)) && !inConversation($0,web:web) && projectDialog($0,web:web) == nil
        }
        let formIssue = RemoteCodexError.detail("请在 Mac 核对「创建项目」窗口，未提交")
        guard buttons.count == 1, let add = buttons.first else { throw issue }
        func current() async throws {
            try await validate()
            guard !app.isTerminated, windowArea(app) == web, sessionIssue == nil else { throw RemoteCodexError.disconnected }
        }
        func controls() -> [AXUIElement] { search(web,key:"AXControlSearchKey") }
        guard !controls().contains(where:{ projectDialog($0,web:web) != nil }) else { throw formIssue }
        try await current()
        guard launch.contains(label(add)) else { throw issue }
        try press(add,issue:"Mac 未能打开新建项目")
        let scratch = ["从头开始","从零开始","從頭開始","Start from scratch"]
        let local = ["本地","本機","Local"]
        let next = ["下一步","繼續","Next"]
        let fieldNames = ["项目名称","專案名稱","Project name"]
        let submit = ["创建项目","建立專案","Create project"]
        let sources = ["源文件夹","源文件夾","來源資料夾","Source folders","添加文件夹","新增資料夾","Add folder",
                       "此计算机","此电脑","这台电脑","本机","This computer"]
        var openedMenu = false, choseLocal = false, advanced = false
        var typed: AXUIElement?
        let deadline = ContinuousClock.now + .seconds(6)
        while ContinuousClock.now < deadline {
            try await Task.sleep(for:.milliseconds(120))
            try await current()
            let all = controls()
            if !openedMenu && !advanced && typed == nil {
                let items = search(web,key:"AXAnyTypeSearchKey").filter {
                    attribute($0,kAXRoleAttribute) == kAXMenuItemRole && scratch.contains(label($0))
                }
                if items.count == 1, let item = items.first {
                    try press(item,issue:"请在 Mac 选择「从头开始」")
                    openedMenu = true
                    continue
                }
            }
            let dialogs = Set(all.compactMap { projectDialog($0,web:web) })
            guard dialogs.count == 1, let dialog = dialogs.first else { continue }
            let nodes = projectNodes(dialog)
            let names = nodes.map(label)
            guard names.contains(where:submit.contains) else { continue }
            func matches(_ role:String, _ labels:[String]) -> [AXUIElement] {
                nodes.filter { attribute($0,kAXRoleAttribute) == role && labels.contains(label($0)) }
            }
            let radios = nodes.filter { attribute($0,kAXRoleAttribute) == kAXRadioButtonRole }
            if !radios.isEmpty {
                if advanced { continue }
                let choices = radios.filter { radio in
                    let text = label(radio)
                    return local.contains { text == $0 || text.hasPrefix($0+" ") || text.hasPrefix($0+"\n") }
                }
                let actions = matches(kAXButtonRole,next)
                guard choices.count == 1, let choice = choices.first, actions.count == 1, let action = actions.first else {
                    throw formIssue
                }
                guard (attribute(choice,kAXValueAttribute) as NSNumber?)?.intValue == 1 else {
                    if !choseLocal {
                        try press(choice,issue:"请在 Mac 选择本地项目")
                        choseLocal = true
                    }
                    continue
                }
                guard attribute(action,kAXEnabledAttribute) == true else { continue }
                try press(action,issue:"Mac 未能打开本地项目")
                advanced = true
                continue
            }
            let fields = nodes.filter {
                attribute($0,kAXRoleAttribute) == kAXTextFieldRole &&
                (fieldNames.contains(label($0)) || fieldNames.contains(attribute($0,kAXPlaceholderValueAttribute) ?? ""))
            }
            let actions = matches(kAXButtonRole,submit)
            guard fields.count == 1, let field = fields.first, actions.count == 1, let action = actions.first else { continue }
            guard (advanced || names.contains(where:sources.contains)),
                  let value:String = attribute(field,kAXValueAttribute) else { throw formIssue }
            if typed == nil {
                guard value.isEmpty else { throw RemoteCodexError.detail("Mac 已有项目名称，请先处理桌面草稿") }
                guard AXUIElementSetAttributeValue(field,kAXValueAttribute as CFString,name as CFString) == .success else {
                    throw formIssue
                }
                typed = field
                continue
            }
            guard typed == field, value == name else { throw formIssue }
            guard attribute(action,kAXEnabledAttribute) == true else { continue }
            try await beforeCreate()
            try await current()
            guard projectDialog(field,web:web) == dialog, projectDialog(action,web:web) == dialog,
                  attribute(field,kAXValueAttribute) == name, submit.contains(label(action)),
                  attribute(action,kAXEnabledAttribute) == true else { throw formIssue }
            // A delayed result may still create the project. Only observe the catalog after this press.
            let status = AXUIElementPerformAction(action,kAXPressAction as CFString)
            guard status == .success || status == .cannotComplete else { throw formIssue }
            return
        }
        throw formIssue
    }
}

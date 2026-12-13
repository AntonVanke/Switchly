import AppKit
import ApplicationServices

@MainActor
enum DesktopQuestionControl {
    private static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    private static func visible(_ element: AXUIElement, key: String, text: String? = nil) -> [AXUIElement] {
        var args: [String: Any] = ["AXSearchKey": key, "AXVisibleOnly": true, "AXResultsLimit": 64]
        args["AXSearchText"] = text
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, "AXUIElementsForSearchPredicate" as CFString,
                                                         args as CFDictionary, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    private static func label(_ node: AXUIElement) -> String {
        for key in [kAXTitleAttribute, kAXDescriptionAttribute] {
            if let name: String = attribute(node, key), !name.isEmpty { return name }
        }
        if attribute(node, kAXRoleAttribute) == kAXStaticTextRole {
            return attribute(node, kAXValueAttribute) ?? ""
        }
        return ""
    }

    private static func area(_ root: AXUIElement, depth: Int = 0) -> AXUIElement? {
        if attribute(root, kAXRoleAttribute) == "AXWebArea" { return root }
        guard depth < 8, let children: [AXUIElement] = attribute(root, kAXChildrenAttribute) else { return nil }
        for child in children.prefix(24) {
            if let room = area(child, depth: depth + 1) { return room }
        }
        return nil
    }

    private static func find(_ question: String, in web: AXUIElement, choice: String?) -> (AXUIElement, AXUIElement?)? {
        let candidates = visible(web, key: "AXStaticTextSearchKey", text: question).filter { label($0) == question }
        guard candidates.count == 1, var container = candidates.first else { return nil }
        for _ in 0..<6 {
            guard let parent: AXUIElement = attribute(container, kAXParentAttribute), parent != web,
                  attribute(parent, kAXRoleAttribute) != "AXLandmarkMain" else { return nil }
            container = parent
            let buttons = visible(container, key: "AXButtonSearchKey")
            if buttons.count > 18 { return nil }
            let submits = buttons.filter { ["提交", "提交回答", "提交答案", "Submit", "Submit answer", "Submit answers"].contains(label($0)) }
            guard submits.count == 1, let submit = submits.first else { continue }
            if let choice {
                let options = (buttons + visible(container, key: "AXRadioGroupSearchKey")).filter { label($0) == choice && $0 != submit }
                guard options.count == 1 else { continue }
                return (submit, options.first)
            }
            let fields = visible(container, key: "AXTextFieldSearchKey").filter {
                let placeholder: String = attribute($0, kAXPlaceholderValueAttribute) ?? ""
                return ["其他回答", "输入你的回答", "或输入其他回答", "Type your answer", "Other"].contains(placeholder)
                    && attribute($0, kAXSubroleAttribute) != kAXSecureTextFieldSubrole
            }
            if fields.count == 1 { return (submit, fields.first) }
        }
        return nil
    }

    static func submit(home: URL, thread: String, question: String, text: String, option: Bool) async throws {
        let unavailable = RemoteCodexError.detail("请在 Mac 上打开原对话并显示这张提问卡片")
        guard AXIsProcessTrusted() else { throw RemoteCodexError.detail("请在 Mac 的辅助功能中允许 Switchly 操作提问卡片") }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex")
        guard let application = apps.first(where: \.isActive) else { throw unavailable }
        let app = AXUIElementCreateApplication(application.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let window: AXUIElement = attribute(app, kAXFocusedWindowAttribute), let web = area(window) else { throw unavailable }
        func selected() -> Bool {
            application.isActive && attribute(app, kAXFocusedWindowAttribute) == window &&
                DesktopProjects.selected(home: home) == thread && (attribute(window, "AXSheets") as [AXUIElement]?)?.isEmpty != false
        }
        guard selected(), let (submit, input) = find(question, in: web, choice: option ? text : nil),
              let input, selected() else { throw unavailable }
        if option {
            guard AXUIElementPerformAction(input, kAXPressAction as CFString) == .success else { throw unavailable }
        } else {
            guard attribute(input, kAXValueAttribute) == "",
                  AXUIElementSetAttributeValue(input, kAXValueAttribute as CFString, text as CFString) == .success else { throw unavailable }
        }
        try await Task.sleep(for: .milliseconds(170))
        guard selected(), let (current, field) = find(question, in: web, choice: option ? text : nil), current == submit,
              field == input, attribute(current, kAXEnabledAttribute) == true, selected(),
              AXUIElementPerformAction(current, kAXPressAction as CFString) == .success else {
            throw RemoteCodexError.detail("请核对 Mac 上的提问卡片")
        }
    }
}

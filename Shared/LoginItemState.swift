struct LoginItemState: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable {
        case disabled, enabled, requiresApproval, unavailable
    }

    var status: Status
    var failure: String?

    var message: String? {
        if let failure { return failure }
        switch status {
        case .requiresApproval: return "需要在系统设置中允许 Switchly 登录时打开。"
        case .unavailable: return "无法读取 Switchly 的登录项，请检查应用安装位置。"
        case .enabled, .disabled: return nil
        }
    }
}

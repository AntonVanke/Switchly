import SwiftUI

struct ActivityIndicator: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case waiting, working, thinking, reconnecting, switching, authorization, quota, billing, login, idle

        var symbol: String {
            switch self {
            case .waiting: "questionmark.bubble.fill"
            case .working: "terminal.fill"
            case .thinking: "brain"
            case .reconnecting: "arrow.triangle.2.circlepath"
            case .switching: "arrow.left.arrow.right"
            case .authorization: "person.crop.circle.badge.exclamationmark"
            case .quota: "gauge.with.dots.needle.0percent"
            case .billing: "calendar.badge.clock"
            case .login: "person.crop.circle"
            case .idle: "checkmark.circle.fill"
            }
        }

        var tint: Color {
            switch self {
            case .waiting, .reconnecting, .billing, .login: .orange
            case .authorization, .quota: .red
            case .working: .teal
            case .thinking: .purple
            case .switching: .blue
            case .idle: .green
            }
        }
    }

    let kind: Kind
    let title: String
    var count: Int = 0
    var waiting: Int = 0
    var running: Int = 0
    var caption: String {
        if waiting > 0 || running > 0 {
            return ["待处理 \(waiting)", "运行中 \(running)"].joined(separator: " · ")
        }
        return count > 0 ? "\(count) 个账号" : "暂无运行中的任务"
    }
}

struct DashboardOverview: Codable, Equatable, Sendable {
    struct Window: Codable, Equatable, Sendable {
        let label: String
        let remaining: Int
        let reset: Date?
    }
    struct Account: Codable, Equatable, Identifiable, Sendable {
        let id: Int
        let name: String
        let plan: String
        let badge: WebAvatarBadge?
        let current: Bool
        let expired: Bool
        let subtitle: String
        let quota: Window?
        let windows: [Window]
        let day: String?
        let dayTitle: String
        let reminder: String?
        let pending: Bool
        let credits: Int?
        let nextExpiry: Date?
        let updated: Date?
        var billingMessage: String? = nil
        var displayedDay: String { day ?? billingMessage ?? (pending ? "待核对" : "–") }
    }
    let accounts: [Account]
    let status: ActivityIndicator
    let rate: Double?
    let estimated: Bool
    let refreshing: Bool
    let busy: Bool
    let showAvatars: Bool
    let showReset: Bool
    let showExpiry: Bool
    let quotaTitle: String
    var current: Account? { accounts.first(where: \.current) }
}

import Foundation

enum WebSignInStatus: String, Codable, Sendable {
    case unknown, signedIn, signedOut, expired, failed

    var label: String {
        switch self {
        case .unknown: "网页登录待确认"
        case .signedIn: "网页已登录"
        case .signedOut: "网页未登录"
        case .expired: "网页登录已过期"
        case .failed: "网页登录失败"
        }
    }

    var needsAttention: Bool {
        requiresLogin || self == .failed
    }

    var requiresLogin: Bool {
        switch self {
        case .signedOut, .expired: true
        case .unknown, .signedIn, .failed: false
        }
    }
}

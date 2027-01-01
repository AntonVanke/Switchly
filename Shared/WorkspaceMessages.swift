import Foundation

struct WorkspaceAccountItem: Codable, Identifiable, Equatable, Sendable {
    let id: Int
    let profile: UUID?
    let title: String
    let status: WebSignInStatus
    let wasSignedIn: Bool
    let current: Bool
    var email: String? = nil
    var badge: WebAvatarBadge? = nil
    var photo: Data? = nil
    var planLabel: String? = nil
    var webIdentityMismatch: Bool? = nil
    var subscriptionDay: String? = nil
    var subscriptionIsRenewal: Bool? = nil
    var authorizationExpired: Bool? = nil
}

struct UpdateDownloadProgress: Codable, Sendable, Equatable {
    let received: Int64
    let total: Int64?

    var fraction: Double? {
        guard let total, total > 0 else { return nil }
        return min(1, Double(received) / Double(total))
    }
}

struct UpdateState: Codable, Sendable, Equatable {
    var currentVersion: String = ""
    var availableVersion: String? = nil
    var checking = false
    var installing = false
    var download: UpdateDownloadProgress?
    var message: String? = nil
    var lastChecked: Date? = nil
}

struct RemoteDeviceState: Codable, Sendable, Equatable, Identifiable {
    let id: String
    var name: String
    var renamed = false
    var lastSeen: Date?
    var status = "离线"
    var online = false
    var needsPairing: Bool?
    var isWatch: Bool?
}

struct RemoteSettingsState: Codable, Sendable, Equatable {
    var host = ""
    var status = ""
    var devices = [RemoteDeviceState]()
    var desktopAnswersEnabled = false
    var desktopTasksEnabled = false
    var accessibilityTrusted: Bool?
    var paired: Bool { !devices.isEmpty }
    var connectingRelay = false
    var pairing: Bool { connectingRelay || pairingURL != nil }
    var relayLocked: Bool { !host.isEmpty && devices.contains { $0.needsPairing != true } }
    var hasRelayFile = false
    var watchCheck: String?
    var pairingURL: String?
    var pairingDevice: String?
}

struct WorkspaceDisplayCommand: Codable, Sendable {
    let kind: String
    var flow: UUID? = nil
    var account: Int? = nil
    var accounts: [WorkspaceAccountItem]? = nil
    var snapshot: UsagePresentation? = nil
    var profile: UUID? = nil
    var title: String? = nil
    var url: URL? = nil
    var afterAuthorization: Bool? = nil
    var preferences: WorkspaceSettingsPreferences? = nil
    var settingsBusy: Bool? = nil
    var removalNotice: String? = nil
    var update: UpdateState? = nil
    var authenticator: WorkspaceAuthenticatorResult? = nil
    var backup: WorkspaceBackupResult? = nil
    var remote: RemoteSettingsState? = nil
    var loginItem: LoginItemState? = nil
}

enum VerificationBackupAction: String, Codable, Identifiable, Sendable {
    case backup, restore
    var id: Self { self }
}

struct WorkspaceBackupRequest: Codable, Sendable {
    let id: UUID
    let action: VerificationBackupAction
    let password: String
    var file: Data? = nil
    static let maximumFileBytes = 1_048_576
}

struct WorkspaceBackupResult: Codable, Sendable {
    let id: UUID
    var file: Data? = nil
    var message: String? = nil
    var error: String? = nil
}

enum AuthenticatorAction: String, Codable, Sendable { case read, bind, remove }

struct WorkspaceAuthenticatorRequest: Codable, Sendable {
    let id: UUID
    let account: Int
    let action: AuthenticatorAction
    var input: String? = nil
}

struct WorkspaceAuthenticatorResult: Codable, Sendable {
    let id: UUID
    let account: Int
    let isBound: Bool?
    var code: String? = nil
    var expiresAt: Date? = nil
    var error: String? = nil
}

enum DashboardTab: String, CaseIterable, Codable, Sendable {
    case overview = "概览", speed = "速度", usage = "用量", sessions = "会话"
}

struct WorkspaceReply: Codable, Sendable {
    let kind: String
    var setting: WorkspaceSettingChange? = nil
    var flow: UUID? = nil
    var visible: Bool? = nil
    var dashboardTab: DashboardTab? = nil
    var account: Int? = nil
    var profile: UUID? = nil
    var status: WebSignInStatus? = nil
    var email: String? = nil
    var billingPeriod: BillingPeriod? = nil
    var billingIssue: BillingStatus? = nil
    var avatar: URL? = nil
    var badge: WebAvatarBadge? = nil
    var authenticator: WorkspaceAuthenticatorRequest? = nil
    var backup: WorkspaceBackupRequest? = nil
    var relayHost: String? = nil
    var relayToken: String? = nil
    var watchCode: String? = nil
    var remoteDevice: String? = nil
    var deviceName: String? = nil
    var desktopAnswersEnabled: Bool? = nil
    var desktopTasksEnabled: Bool? = nil
    var loginItemEnabled: Bool? = nil
}

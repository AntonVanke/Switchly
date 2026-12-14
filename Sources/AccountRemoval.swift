import Foundation

struct AccountRemovalTarget: Equatable {
    let id: Int
    let email, user, workspace: String?
    let profile: Int?
    let browser, authenticator: UUID?
    let current: Bool

    init?(_ id: Int, in state: WorkspaceState, currentSlot: Int?) {
        guard let record = state.accounts[id] else { return nil }
        self.id = id
        email = record.email
        user = record.userID
        workspace = record.accountID
        profile = state.profileID(for: id)
        browser = record.browserProfileID
        authenticator = record.authenticatorID
        current = currentSlot == id
    }
}

struct AccountRemovalConfirmations {
    private struct Entry {
        let id = UUID().uuidString
        let target: AccountRemovalTarget
        let expires: ContinuousClock.Instant
    }
    private var pending: [String: Entry] = [:]

    mutating func prepare(_ target: AccountRemovalTarget, device: String, now: ContinuousClock.Instant = .now) -> String {
        let entry = Entry(target: target, expires: now.advanced(by: .seconds(120)))
        pending[device] = entry
        return entry.id
    }

    mutating func consume(_ code: String, target: AccountRemovalTarget, device: String,
                          now: ContinuousClock.Instant = .now) -> Bool {
        guard let entry = pending.removeValue(forKey: device) else { return false }
        return entry.id == code && entry.expires > now && entry.target == target
    }

    mutating func cancel(_ device: String) { pending[device] = nil }
    mutating func removeAll() { pending.removeAll() }
}

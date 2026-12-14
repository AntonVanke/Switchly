import Foundation

@main enum AccountRemovalChecks {
    static func main() {
        let account = AccountRecord(email: "demo@example.invalid", signedIn: false, updated: .now,
                                    accountID: "team", userID: "one", browserProfileID: UUID(), authenticatorID: UUID())
        let active = AccountRecord(email: "other@example.invalid", signedIn: true, updated: .now)
        var state = WorkspaceState(accounts: [1: account, 2: active], selection: 1, originalSlot: 2,
                                   profileBindings: [1: 31, 2: 32])
        state.setPinned(true, id: 1)
        var approvals = AccountRemovalConfirmations()
        let now = ContinuousClock.now
        let target = AccountRemovalTarget(1, in: state, currentSlot: 2)!
        let other = AccountRemovalTarget(2, in: state, currentSlot: 2)!
        func issue() -> String { approvals.prepare(target, device: "phone", now: now) }
        func consume(_ code: String, _ candidate: AccountRemovalTarget, device: String = "phone", seconds: Int = 1) -> Bool {
            approvals.consume(code, target: candidate, device: device, now: now.advanced(by: .seconds(seconds)))
        }

        let first = issue()
        precondition(!consume(first, target, device: "tablet"))
        precondition(consume(first, target))
        precondition(!consume(first, target))
        precondition(!consume(issue(), target, seconds: 120))
        let offline = issue()
        approvals.cancel("phone")
        precondition(!consume(offline, target))
        let restarted = issue()
        approvals.removeAll()
        precondition(!consume(restarted, target))
        let replaced = issue()
        _ = issue()
        precondition(!consume(replaced, target))
        precondition(!consume(issue(), other))
        precondition(!consume(issue(), AccountRemovalTarget(1, in: state, currentSlot: 1)!))
        var changed = state
        changed.accounts[1]?.authenticatorID = UUID()
        precondition(!consume(issue(), AccountRemovalTarget(1, in: changed, currentSlot: 2)!))
        changed = state
        changed.accounts[1]?.userID = "someone-else"
        precondition(!consume(issue(), AccountRemovalTarget(1, in: changed, currentSlot: 2)!))
        let approved = issue()
        state.accounts[1]?.updated = .distantFuture
        precondition(consume(approved, AccountRemovalTarget(1, in: state, currentSlot: 2)!))
        state.removeAccount(1)
        precondition(AccountRemovalTarget(1, in: state, currentSlot: 2) == nil)
        precondition(state.orderedAccounts == [2] && state.selection == 2 && state.originalSlot == 2)
        precondition(state.profileID(for: 2) == 32 && state.pendingProfileRemovals == [31])
        precondition(state.pendingWebsiteRemovals == [account.browserProfileID!])
        precondition(state.pendingAuthenticatorRemovals == [account.authenticatorID!])
        print("Account removal checks passed using in-memory records.")
    }
}

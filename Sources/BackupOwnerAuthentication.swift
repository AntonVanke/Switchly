import Foundation
import LocalAuthentication

@MainActor
struct BackupOwnerAuthentication {
    var verify: @MainActor @Sendable () async throws -> Void = authenticate

    enum Failure: LocalizedError {
        case cancelled, unavailable, failed

        var errorDescription: String? {
            switch self {
            case .cancelled: "已取消身份验证。"
            case .unavailable: "这台 Mac 当前无法进行系统身份验证。"
            case .failed: "系统身份验证未通过。"
            }
        }
    }

    private static func authenticate() async throws {
        try Task.checkCancellation()
        let prompt = OwnerPrompt()
        defer { prompt.invalidate() }
        try await withTaskCancellationHandler {
            try await prompt.evaluate()
        } onCancel: {
            Task { @MainActor in prompt.invalidate() }
        }
        try Task.checkCancellation()
    }

    @MainActor private final class OwnerPrompt {
        private let context = LAContext()

        func invalidate() { context.invalidate() }

        func evaluate() async throws {
            try Task.checkCancellation()
            context.touchIDAuthenticationAllowableReuseDuration = 0
            guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { throw Failure.unavailable }
            try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, Error>) in
                context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "导出账号的双重验证码备份") { success, error in
                    if success { completion.resume(); return }
                    switch (error as? LAError)?.code {
                    case .userCancel, .systemCancel, .appCancel: completion.resume(throwing: Failure.cancelled)
                    default: completion.resume(throwing: Failure.failed)
                    }
                }
            }
        }
    }
}

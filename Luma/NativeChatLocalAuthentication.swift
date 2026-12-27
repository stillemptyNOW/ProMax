import Foundation
import LocalAuthentication

/// Fresh, biometric-only system prompt. No app PIN, automatic passcode
/// fallback, cached successful evaluation, or server credentials. This adapter
/// is deliberately not attached to any live UI or test fixture yet.
@MainActor final class NativeChatLocalAuthentication: NativeChatBiometricAuthenticator {
    private var context: LAContext?
    private var used = false

    func authenticate() async -> NativeChatBiometricResult {
        guard !used, !Task.isCancelled else { return .cancelled }
        used = true
        // Apple requires this description for Face ID. Refuse rather than
        // calling LAContext in a target without the product's explicit consent
        // copy. Add INFOPLIST_KEY_NSFaceIDUsageDescription only at integration.
        guard let purpose = Bundle.main.object(forInfoDictionaryKey:"NSFaceIDUsageDescription") as? String,
              !purpose.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return .unavailable }
        let attempt = LAContext()
        context = attempt
        attempt.localizedFallbackTitle = ""
        attempt.touchIDAuthenticationAllowableReuseDuration = 0
        defer {
            if context === attempt { context = nil; attempt.invalidate() }
        }
        let policy = LAPolicy.deviceOwnerAuthenticationWithBiometrics
        var availability: NSError?
        guard attempt.canEvaluatePolicy(policy,error:&availability) else {
            return Self.classify(availability)
        }
        // A missing/cancelled/stale context must never be treated as success.
        guard context === attempt, !Task.isCancelled else { return .cancelled }
        do {
            let authenticated = try await attempt.evaluatePolicy(policy,localizedReason:"Разблокировать защищённый чат ProMax")
            guard context === attempt, !Task.isCancelled else { return .cancelled }
            return authenticated ? .verified : .failed
        } catch {
            guard context === attempt, !Task.isCancelled else { return .cancelled }
            return Self.classify(error)
        }
    }

    func cancel() {
        used = true
        let previous = context
        context = nil
        previous?.invalidate()
    }

    private static func classify(_ error: Error?) -> NativeChatBiometricResult {
        guard let error = error as? LAError else { return .failed }
        switch error.code {
        case .appCancel, .systemCancel, .userCancel, .userFallback, .invalidContext:
            return .cancelled
        case .biometryNotAvailable, .biometryNotEnrolled, .biometryLockout, .passcodeNotSet, .notInteractive:
            return .unavailable
        default:
            return .failed
        }
    }
}

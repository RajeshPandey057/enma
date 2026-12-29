import AppKit
import LocalAuthentication

/// Asks whether the person at the Mac is its owner.
@MainActor enum Owner {
    enum Answer { case yes, no, unavailable }

    /// Touch ID or a paired Apple Watch, and the Mac's password where there is neither. Tests replace it.
    static var ask: (String) async -> Answer = { reason in
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return .unavailable }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true ? .yes : .no
    }
}

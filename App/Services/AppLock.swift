import LocalAuthentication
import Observation

@MainActor @Observable
final class AppLock {
    private(set) var isLocked = false
    private var isAsking = false

    func lock() { if !isAsking { isLocked = true } }

    func unlock() async {
        guard isLocked, !isAsking else { return }
        isAsking = true
        defer { isAsking = false }
        if await Self.confirm("Unlock Tsuzuki") { isLocked = false }
    }

    /// Asks for Face ID, Touch ID or the device passcode.
    static func confirm(_ reason: String) async -> Bool {
        (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }

    static var isAvailable: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) }
}

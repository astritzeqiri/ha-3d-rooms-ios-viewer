import LocalAuthentication
import Observation
import UIKit

@MainActor
@Observable
final class AppLock {
    static let shared = AppLock()
    private static let preference = "requireFaceID"
    /// Coming back within this time does not ask for Face ID again.
    private static let gracePeriod = Duration.seconds(5)
    private(set) var enabled = UserDefaults.standard.bool(forKey: preference)
    private(set) var locked = UserDefaults.standard.bool(forKey: preference)
    private(set) var authenticating = false
    private(set) var message: String?
    private var automaticUnlockPending = true
    @ObservationIgnored private var currentContext: LAContext?
    @ObservationIgnored private var lockDeadline: ContinuousClock.Instant?
    @ObservationIgnored private var lockTask: Task<Void, Never>?
    @ObservationIgnored private var backgroundTask = UIBackgroundTaskIdentifier.invalid

    var supportsFaceID: Bool {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return context.biometryType == .faceID
    }

    func enteredBackground() {
        currentContext?.invalidate()
        currentContext = nil
        authenticating = false
        automaticUnlockPending = true
        message = nil
        if enabled && !locked { scheduleLock() }
    }

    /// The deadline is checked here too, in case iOS suspended the app before
    /// the timer could lock it.
    func willEnterForeground() {
        if let lockDeadline, ContinuousClock.now >= lockDeadline { locked = enabled }
        cancelScheduledLock()
    }

    /// Locks while still in the background, so an open sheet is gone before
    /// the app is on screen again.
    private func scheduleLock() {
        cancelScheduledLock()
        let deadline = ContinuousClock.now + Self.gracePeriod
        lockDeadline = deadline
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Lock 3D Rooms") { [weak self] in
            MainActor.assumeIsolated { self?.lockNow() }
        }
        lockTask = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.lockNow()
        }
    }

    private func lockNow() {
        locked = enabled
        cancelScheduledLock()
    }

    private func cancelScheduledLock() {
        lockTask?.cancel()
        lockTask = nil
        lockDeadline = nil
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }

    func becameActive() async {
        guard locked, automaticUnlockPending else { return }
        automaticUnlockPending = false
        await unlock()
    }

    func unlock() async {
        guard locked else { return }
        if await authenticate(.deviceOwnerAuthentication, reason: "Unlock 3D Rooms.") {
            locked = false
        }
    }

    func setEnabled(_ value: Bool) async {
        guard enabled != value, !locked else { return }
        let policy: LAPolicy = value ? .deviceOwnerAuthenticationWithBiometrics : .deviceOwnerAuthentication
        guard await authenticate(policy, reason: value ? "Turn on Face ID for 3D Rooms." : "Turn off Face ID for 3D Rooms.") else { return }
        UserDefaults.standard.set(value, forKey: Self.preference)
        enabled = value
    }

    private func authenticate(_ policy: LAPolicy, reason: String) async -> Bool {
        guard currentContext == nil else { return false }
        let context = LAContext()
        currentContext = context
        authenticating = true
        message = nil
        defer {
            if currentContext === context {
                currentContext = nil
                authenticating = false
            }
        }
        do {
            let success = try await context.evaluatePolicy(policy, localizedReason: reason)
            return currentContext === context && success
        } catch {
            guard currentContext === context else { return false }
            switch (error as? LAError)?.code {
            case .userCancel, .systemCancel, .appCancel: break
            default: message = error.localizedDescription
            }
            return false
        }
    }
}

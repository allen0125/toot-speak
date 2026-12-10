import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Tracks whether the app may use the GPU. iOS stops GPU work once an app leaves the foreground,
/// so on-device generation pauses when the app resigns active and starts again when it returns.
final class AppForegroundGate: @unchecked Sendable {
    static let shared = AppForegroundGate()

    private let lock = NSLock()
    private var active = true
    /// Bumped on every resign, so a run that started before it can tell it was interrupted
    private var counter = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var observers: [NSObjectProtocol] = []

    private init() {
        #if canImport(UIKit)
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: nil) { [weak self] _ in
                self?.setActive(false)
            },
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in
                self?.setActive(true)
            },
        ]
        #endif
    }

    var generation: Int {
        lock.withLock { counter }
    }

    /// True while the app is active and has not resigned since `generation` was read.
    func isActive(generation: Int) -> Bool {
        lock.withLock { active && counter == generation }
    }

    func waitUntilActive() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeNow = lock.withLock { () -> Bool in
                if active { return true }
                waiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    private func setActive(_ value: Bool) {
        let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            active = value
            if !value {
                counter += 1
                return []
            }
            defer { waiters.removeAll() }
            return waiters
        }
        ready.forEach { $0.resume() }
    }
}

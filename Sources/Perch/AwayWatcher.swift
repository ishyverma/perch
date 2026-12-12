import AppKit

/// Notices when the user leaves the Mac and comes back.
@MainActor
final class AwayWatcher {
    private let onReturn: (_ left: Date, _ back: Date) -> Void
    private var leftAt: Date?
    private var isLocked = false
    private var inputMonitor: Any?
    private var timer: Timer?

    init(onReturn: @escaping (Date, Date) -> Void) {
        self.onReturn = onReturn
        let system = DistributedNotificationCenter.default(), workspace = NSWorkspace.shared.notificationCenter
        observe(system, .init("com.apple.screenIsLocked")) { $0.isLocked = true; $0.leave() }
        observe(system, .init("com.apple.screenIsUnlocked")) { $0.isLocked = false; $0.comeBack() }
        observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.leave() }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { watcher in
            // A lock can be reported just after the screen wakes.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { watcher.comeBack() }
        }
        // Also covers walking away with the screen on.
        let timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                if Self.idleSeconds >= Recap.minimumAway { self?.leave() }
            }
        }
        timer.tolerance = 20
        self.timer = timer
    }

    private static var idleSeconds: TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping (AwayWatcher) -> Void) {
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self.map(action) }
        }
    }

    private func leave() {
        guard leftAt == nil else { return }
        leftAt = Date(timeIntervalSinceNow: -Self.idleSeconds)
        // Pointer only: watching keys would need a permission.
        inputMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .scrollWheel]) { [weak self] _ in
            MainActor.assumeIsolated { self?.comeBack() }
        }
    }

    private func comeBack() {
        guard let left = leftAt, !isLocked else { return }
        leftAt = nil
        inputMonitor.map(NSEvent.removeMonitor)
        inputMonitor = nil
        let back = Date()
        if back.timeIntervalSince(left) >= Recap.minimumAway { onReturn(left, back) }
    }
}

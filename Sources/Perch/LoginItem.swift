import AppKit
import ServiceManagement

/// Opens Perch when the user logs in. Off until they turn it on.
@MainActor
enum LoginItem {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }

    /// macOS remembers where the app is, so it must not run from the disk image.
    private static var isInstalled: Bool {
        let path = Bundle.main.bundlePath
        return path.hasPrefix("/Applications/") || path.hasPrefix(NSHomeDirectory() + "/Applications/")
    }

    static func toggle() {
        if isOn {
            do { try SMAppService.mainApp.unregister() } catch { show("Could not turn this off", error.localizedDescription) }
            return
        }
        guard isInstalled else {
            return show("Move Perch to Applications first", "Then open it from there and turn this on.")
        }
        do {
            try SMAppService.mainApp.register()
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch {
            show("Could not turn this on", error.localizedDescription)
        }
    }

    private static func show(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        NSApp.activate()
        alert.runModal()
    }
}

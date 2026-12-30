import IOKit.pwr_mgt

/// Keeps the Mac from falling asleep while agents work. The screen may still turn off.
@MainActor
final class KeepAwake {
    private var assertion: IOPMAssertionID?

    var isOn: Bool {
        get { assertion != nil }
        set {
            guard newValue != isOn else { return }
            if let assertion { IOPMAssertionRelease(assertion); self.assertion = nil; return }
            var id = IOPMAssertionID(0)
            let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                     "Agents are working" as CFString, &id)
            if result == kIOReturnSuccess { assertion = id }
        }
    }
}

#if os(macOS)
import AppKit
import IOKit.ps
import Observation

@MainActor @Observable
final class HostWakefulness {
    enum State: Equatable { case off, needsPower, needsDisplay, ready, connected }
    private(set) var state = State.off
    @ObservationIgnored private var activity: (any NSObjectProtocol)?
    @ObservationIgnored private var monitor: Task<Void,Never>?
    private var connected = false

    static func evaluate(enabled: Bool, ac: Bool, external: Bool, connected: Bool) -> State {
        guard enabled else { return .off }
        guard ac else { return .needsPower }
        guard external else { return .needsDisplay }
        return connected ? .connected : .ready
    }

    func update(enabled: Bool, connected: Bool) {
        self.connected = connected
        guard enabled else {
            monitor?.cancel()
            monitor = nil
            transition(.off)
            return
        }
        sample()
        if monitor == nil {
            monitor = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for:.seconds(5)) } catch { return }
                    guard let self else { return }
                    self.sample()
                }
            }
        }
    }

    private func sample() {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let source = IOPSGetProvidingPowerSourceType(info).takeUnretainedValue() as String
        let external = NSScreen.screens.contains { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 else { return false }
            return CGDisplayIsBuiltin(id) == 0 && CGDisplayIsActive(id) != 0
        }
        transition(Self.evaluate(enabled:true, ac:source == kIOPSACPowerValue, external:external, connected:connected))
    }

    private func transition(_ next:State) {
        guard state != next else { return }
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        state = next
        guard next == .connected || next == .ready else { return }
        var options: ProcessInfo.ActivityOptions = [.idleSystemSleepDisabled]
        if next == .connected { options.insert(.idleDisplaySleepDisabled) }
        activity = ProcessInfo.processInfo.beginActivity(options:options,reason:"SoSoRemote closed-display hosting")
    }

    isolated deinit {
        monitor?.cancel()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
    }
}
#endif

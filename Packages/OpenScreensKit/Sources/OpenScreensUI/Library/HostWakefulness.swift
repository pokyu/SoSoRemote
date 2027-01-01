#if os(macOS)
import Foundation
import IOKit.ps
import Observation

/// A published Mac must renew its lease even with no windows or awake displays.
/// Only the authenticated desktop session itself may request an awake display.
@MainActor @Observable
final class HostWakefulness {
    enum State: Equatable { case off, needsPower, ready }
    private(set) var state = State.off
    @ObservationIgnored private var activity: (any NSObjectProtocol)?
    @ObservationIgnored private var monitor: Task<Void,Never>?
    private let onAC: () -> Bool

    init(onAC: @escaping () -> Bool = {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return source as String == kIOPSACPowerValue
    }) {
        self.onAC = onAC
    }

    func update(enabled: Bool) {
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
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    guard !Task.isCancelled, let self else { return }
                    self.sample()
                }
            }
        }
    }

    private func sample() {
        transition(onAC() ? .ready : .needsPower)
    }

    private func transition(_ next: State) {
        guard state != next else { return }
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        state = next
        guard next == .ready else { return }
        // userInitiated keeps the background listener responsive and includes
        // idleSystemSleepDisabled. Let macOS turn off and lock the display.
        activity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiated, reason: "SoSoRemote awaiting remote connections on AC power")
    }

    isolated deinit {
        monitor?.cancel()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
    }
}
#endif

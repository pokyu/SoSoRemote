import Foundation

/// Identify what the user actually saw. A new decode can race the main
/// thread drawing the screen, but must never refresh an older frame's age.
struct PhoneInputFrame {
    let session: UUID
    let revision: UInt32
    let sequence: UInt64
    let received: ContinuousClock.Instant

    func usable(with latest: PhoneInputFrame, at now: ContinuousClock.Instant = .now) -> Bool {
        session == latest.session && revision == latest.revision &&
            revision > 0 && revision & (1 << 30) == 0 &&
            sequence > 0 && sequence <= latest.sequence &&
            received <= latest.received && latest.received <= now && now-received < .milliseconds(1800)
    }
}

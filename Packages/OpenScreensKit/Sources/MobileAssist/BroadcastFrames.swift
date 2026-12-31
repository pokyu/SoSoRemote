import Foundation

/// Keep one newest sample while a viewer is behind. A quiet ReplayKit source
/// may stop calling us entirely, so the timer must also be able to flush it.
struct BroadcastFrames {
    typealias Time = ContinuousClock.Instant
    private var latest: (UInt32,Data)?
    private var dirty = false
    private var sent: UInt64 = 0
    private var received: UInt64 = 0
    private var base: UInt64 = 0
    private var lastSend: Time?
    private var progress: Time?

    mutating func offer(_ jpeg:Data, revision:UInt32) throws {
        guard (1...UInt32(Int32.max)).contains(revision), jpeg.starts(with:[0xff,0xd8]),
              jpeg.count <= AssistCipher.frameLimit - 64 else { throw AssistError.size }
        latest = (revision,jpeg)
        dirty = true
    }

    mutating func acknowledge(_ frame:UInt64, at now:Time) throws {
        guard frame > 0, frame <= sent else { throw AssistError.sequence }
        if frame > received {
            received = frame
            progress = now
        }
    }

    mutating func next(at now:Time) throws -> Data? {
        guard let (revision,jpeg) = latest else { return nil }
        let age = lastSend.map { now - $0 } ?? .zero
        let pending = sent - received
        if pending > 0, let progress, now - progress >= .seconds(15) { throw AssistError.sequence }
        let resend = pending > 0 && age >= .seconds(3)
        let heartbeat = !dirty && pending == 0 && base > 0 && age >= .seconds(2)
        guard resend || heartbeat || (dirty && pending < 2) else { return nil }
        if pending == 0 { progress = now }
        sent += 1
        lastSend = now
        var body = withUnsafeBytes(of:revision.bigEndian,Data.init(_:))
        if heartbeat {
            // An authenticated still refers only to a confirmed full image.
            body.append(1)
            body.append(withUnsafeBytes(of:base.bigEndian,Data.init(_:)))
        } else {
            body.append(jpeg)
            base = sent
            dirty = false
        }
        return body
    }
}

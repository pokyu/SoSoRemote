import Foundation

@main struct Compare {
    static func main() {
        var old = BaselineClock()
        var new = VideoPlayoutClock()
        for i in 0..<120 {
            let ready = 5_000_000_000 + UInt64(i) * 1_000_000_000 / 60 + (i < 60 ? 0 : 30_000_000)
            _ = old.presentationTime(rtpTimestamp: UInt32(i) * 400, readyNanos: ready)
            _ = new.presentationTime(rtpTimestamp: UInt32(i) * 400, readyNanos: ready)
        }
        let resume: UInt64 = 10_000_000_000
        let a = old.presentationTime(rtpTimestamp: 120_000, readyNanos: resume)
        let b = new.presentationTime(rtpTimestamp: 120_000, readyNanos: resume)
        precondition(a > b && b == resume + 2_000_000)
        print("Idle resume delay (ns)", a - resume, "->", b - resume)
        for fps in [30, 60, 120] {
            let step = UInt32(24000 / fps)
            var seed: UInt64 = 42
            var last: UInt64 = 0
            let frames: [(UInt32, UInt64)] = (0..<30000).map { i in
                seed = seed &* 6364136223846793005 &+ 1
                let jitter = i % 700 < 300 ? (seed >> 32) % 32_000_000 : 0
                let nominal = UInt64(i) * 1_000_000_000 / UInt64(fps)
                last = max(last, nominal + jitter + 5_000_000_000)
                let stamp = UInt32.max &- 5000 &+ (UInt32(i) &* step)
                return (stamp, last)
            }
            var reference = BaselineClock()
            var current = VideoPlayoutClock()
            var expected = [UInt64]()
            let before = ContinuousClock().measure {
                for (stamp, time) in frames {
                    expected.append(reference.presentationTime(rtpTimestamp: stamp, readyNanos: time))
                }
            }
            var result = [UInt64]()
            let after = ContinuousClock().measure {
                for (stamp, time) in frames {
                    result.append(current.presentationTime(rtpTimestamp: stamp, readyNanos: time))
                }
            }
            precondition(expected == result)
            print(fps, "fps", frames.count, "identical decisions", before, "->", after)
        }
    }
}

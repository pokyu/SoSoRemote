import Foundation

/// When the sender took a decoded picture.
public struct VideoFrameTiming: Sendable, Equatable {
    /// The picture's RTP timestamp, or nil when it is not known.
    public var rtpTimestamp: UInt32?

    public init(rtpTimestamp: UInt32? = nil) {
        self.rtpTimestamp = rtpTimestamp
    }
}

/// Decides when each decoded picture of a High Performance stream is shown.
///
/// A Mac takes its pictures at the even pace of its display, and stamps each
/// with the time it was taken. They do not reach the screen here at that
/// pace: the network delivers a picture's packets late by a varying amount,
/// a Wi-Fi network or a VPN in bursts, and decoding takes longer for some
/// pictures than for others. Shown the moment it is ready, a picture that is
/// a little late lands on the same refresh of the display as the one after
/// it, which is then never seen, and the refresh before it shows the old
/// picture again. A moving thing stops and jumps: that is what a TestUFO
/// pattern shows as uneven motion, even with every picture arriving.
///
/// So each picture is shown at the time it was taken plus one delay that
/// stays the same from picture to picture: the pictures keep their spacing,
/// and each gets a refresh of its own. The delay is the least that covers
/// how late pictures have been in the last two seconds, and no more than
/// ``Configuration/maximumDelayNanos``. A picture later than that is shown
/// at once, as all of them used to be.
///
/// The clocks are the sender's RTP timestamps and the host's uptime in
/// nanoseconds. Their offset is learned from the pictures themselves, so the
/// two clocks need not agree on anything, and a slow drift between them is
/// followed.
public struct VideoPlayoutClock: Sendable {
    public struct Configuration: Sendable, Equatable {
        /// The RTP clock of the video stream: 24 kHz for Apple's screen video.
        public var clockRate: Double
        /// How far back the lateness of pictures is remembered.
        public var windowNanos: UInt64
        /// The most the pictures are held back. Pictures later than this
        /// are shown as soon as they are ready.
        public var maximumDelayNanos: UInt64
        /// Time kept in hand for handing a picture to the display.
        public var marginNanos: UInt64
        /// The share of pictures that have to be in time.
        public var coverage: Double
        /// How long pictures have to have been in time by a good deal more
        /// than the delay takes before it comes down, in one step. Raising
        /// it happens at once. Each change moves every picture after it, and
        /// a delay that crept down picture by picture would carry the
        /// pictures across a refresh of the display again and again.
        public var calmBeforeLoweringNanos: UInt64
        /// How much more delay than needed is kept before lowering it.
        public var loweringThresholdNanos: UInt64
        /// How much more delay the window has to ask for before it is
        /// given. Small rises come and go as pictures leave the window; each
        /// one given moves every picture after it.
        public var increaseHysteresisNanos: UInt64

        public init(
            clockRate: Double = 24_000,
            windowNanos: UInt64 = 2_000_000_000,
            maximumDelayNanos: UInt64 = 40_000_000,
            marginNanos: UInt64 = 2_000_000,
            coverage: Double = 0.97,
            calmBeforeLoweringNanos: UInt64 = 3_000_000_000,
            loweringThresholdNanos: UInt64 = 3_000_000,
            increaseHysteresisNanos: UInt64 = 1_000_000
        ) {
            self.clockRate = clockRate
            self.windowNanos = windowNanos
            self.maximumDelayNanos = maximumDelayNanos
            self.marginNanos = marginNanos
            self.coverage = coverage
            self.calmBeforeLoweringNanos = calmBeforeLoweringNanos
            self.loweringThresholdNanos = loweringThresholdNanos
            self.increaseHysteresisNanos = increaseHysteresisNanos
        }
    }

    public let configuration: Configuration

    private var lastTimestamp: UInt32?
    /// The RTP timestamp unwrapped into a count that does not wrap.
    private var mediaTicks: Int64 = 0
    /// For each recent picture, when it was ready and how much later than
    /// the time it was taken, on the host clock.
    private var history: [(readyNanos: UInt64, offsetNanos: Int64)] = []
    private var historyStart = 0
    // The same samples as the active history suffix, ordered by offset.
    // Subtracting the minimum preserves rank, including duplicate offsets.
    private var offsets: [Int64] = []
    /// The offset pictures are shown at: the time a picture was taken plus
    /// this is when it is shown. Nil until the first picture.
    private var playoutOffsetNanos: Int64?
    /// Since when the pictures have needed less delay than they are given.
    private var calmSinceNanos: UInt64?

    /// How much later than the earliest picture of the last two seconds
    /// pictures are shown now. For the statistics.
    public private(set) var currentDelayNanos: UInt64 = 0

    /// A jump in the timestamps of more than this starts the clock again:
    /// the sender started a new stream.
    private static let discontinuityNanos: Double = 10_000_000_000

    /// Read once per stream, outside the frame delivery path.
    public static func pacingEnabled(
        defaults: UserDefaults = .standard,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        environment["ROOTSHELL_VNC_PACING"].map { $0 == "1" }
            ?? defaults.bool(forKey: "SoSoRemote.videoPacing")
    }

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    public mutating func reset() {
        lastTimestamp = nil
        mediaTicks = 0
        history.removeAll(keepingCapacity: true)
        offsets.removeAll(keepingCapacity: true)
        historyStart = 0
        playoutOffsetNanos = nil
        calmSinceNanos = nil
        currentDelayNanos = 0
    }

    /// When the picture taken at `rtpTimestamp` and ready at `readyNanos`
    /// is to be shown, on the host clock. A time no later than `readyNanos`
    /// means at once.
    public mutating func presentationTime(rtpTimestamp: UInt32, readyNanos: UInt64) -> UInt64 {
        if let last = lastTimestamp {
            let delta = Int64(Int32(bitPattern: rtpTimestamp &- last))
            let deltaNanos = Double(delta) * 1_000_000_000 / configuration.clockRate
            // A quiet desktop can resume before the stream discontinuity
            // threshold. Discard stale jitter only if both clocks skipped the
            // whole sample window. A network stall alone may deliver a burst.
            let window = configuration.windowNanos
            let idle = deltaNanos > Double(window) && history.last.map {
                readyNanos > $0.readyNanos && readyNanos - $0.readyNanos > window
            } == true
            if idle || abs(deltaNanos) > Self.discontinuityNanos {
                reset()
            } else {
                mediaTicks += delta
            }
        }
        lastTimestamp = rtpTimestamp
        let mediaNanos = Int64((Double(mediaTicks) * 1_000_000_000 / configuration.clockRate).rounded())
        let offset = Int64(clamping: readyNanos) - mediaNanos

        remember(readyNanos: readyNanos, offsetNanos: offset)
        let earliest = offsets[0]
        let index = min(offsets.count - 1, Int((Double(offsets.count) * configuration.coverage).rounded(.down)))
        let covered = UInt64(offsets[index] - earliest)
        let delay = min(configuration.maximumDelayNanos, covered + configuration.marginNanos)
        let wanted = earliest + Int64(delay)

        let chosen: Int64
        if let current = playoutOffsetNanos {
            if wanted > current + Int64(configuration.increaseHysteresisNanos) {
                // Late pictures: hold the pictures back further at once. The
                // margin is still in hand for one a little over.
                chosen = wanted
                calmSinceNanos = nil
            } else if wanted + Int64(configuration.loweringThresholdNanos) < current {
                // Ahead of time by a good deal: come down once that has
                // lasted, not because of one quiet moment.
                let since = calmSinceNanos ?? readyNanos
                calmSinceNanos = since
                if readyNanos - since >= configuration.calmBeforeLoweringNanos {
                    chosen = wanted
                    calmSinceNanos = nil
                } else {
                    chosen = current
                }
            } else {
                chosen = current
                calmSinceNanos = nil
            }
        } else {
            chosen = wanted
        }
        // Never beyond the largest delay, whatever was chosen before.
        let ceiling = earliest + Int64(configuration.maximumDelayNanos)
        playoutOffsetNanos = min(chosen, ceiling)
        currentDelayNanos = UInt64(max(0, playoutOffsetNanos! - earliest))

        let presentation = mediaNanos + playoutOffsetNanos!
        return presentation > 0 ? UInt64(presentation) : 0
    }

    private func lowerBound(_ offset: Int64) -> Int {
        var low = 0
        var high = offsets.count
        while low < high {
            let mid = low + (high - low) / 2
            if offsets[mid] < offset { low = mid + 1 } else { high = mid }
        }
        return low
    }

    private mutating func remember(readyNanos: UInt64, offsetNanos: Int64) {
        history.append((readyNanos, offsetNanos))
        offsets.insert(offsetNanos, at: lowerBound(offsetNanos))
        let oldest = readyNanos > configuration.windowNanos ? readyNanos - configuration.windowNanos : 0
        while historyStart < history.count - 1, history[historyStart].readyNanos < oldest {
            offsets.remove(at: lowerBound(history[historyStart].offsetNanos))
            historyStart += 1
        }
        // Drop what has gone out of the window now and then, not each time.
        if historyStart > 256, historyStart * 2 > history.count {
            history.removeFirst(historyStart)
            historyStart = 0
        }
    }
}

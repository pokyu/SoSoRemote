import Foundation

// Frame-level adaptation for the ordered encrypted stream. Unlike RTP/TWCC,
// loss is hidden by TCP on relay connections. Use differences between arrival
// and send intervals, never subtract timestamps belonging to different clocks.
struct MediaCongestion {
    private struct Sample {
        let id: UInt64
        let time: Double
        let size: Int
    }
    private var flight = [Sample]()
    private var serial: UInt64 = 0
    private var routeBoundary: UInt64 = 0
    private var previous: (send:Double, receive:Double)?
    private var trend = [(time: Double, delay: Double)]()
    private var history = [(time:Double, rtt:Double)]()
    private var accumulated = 0.0
    private var smoothed = 0.0
    private var lastChange = -Double.infinity
    private var recentBytes = 0
    private var bucketStart: Double?
    private var throughput = 0.0
    private var overloaded = 0
    private var direct: Bool?
    private let maximum: Int
    private(set) var target: Int
    private(set) var baseline = 0.25
    private(set) var queue = 0.0
    private(set) var slope = 0.0
    private var urgentUntil = 0.0
    private var limit: Int { direct == true ? maximum : min(maximum,12000000) }
    init(maximum: Int) {
        self.maximum = maximum
        self.target = min(maximum,6000000)
    }

    mutating func route(direct: Bool) {
        guard self.direct != direct else { return }
        self.direct = direct
        routeBoundary = serial
        target = direct ? maximum : min(6000000,maximum)
        baseline = direct ? 0.03 : 0.25
        history.removeAll()
        resetTrend()
        queue = 0
        throughput = 0
        lastChange = -.infinity
    }

    mutating func interaction(now: Double) { urgentUntil = now + 0.08 }

    func canSend(now: Double) -> Bool {
        let relay = direct != true
        let urgent = now < urgentUntil
        let frames = relay ? min(32,max(6,Int(ceil(baseline*30))+2)) : min(12,max(4,Int(ceil(baseline*60))+1))
        let budget = Double(target)/8 * (baseline + (relay ? 0.035 : 0.016))
        let bytes = max(65536,min(relay ? 524288 : 393216,Int(budget)))
        return flight.count < frames + (urgent ? 1 : 0) &&
            flight.reduce(0,{ $0+$1.size }) < bytes + (urgent ? 16384 : 0)
    }

    mutating func sent(bytes: Int, now: Double) {
        serial += 1
        flight.append(Sample(id:serial,time:now,size:bytes))
        urgentUntil = 0
    }

    private mutating func resetTrend() {
        previous = nil
        trend.removeAll()
        accumulated = 0
        smoothed = 0
        slope = 0
        overloaded = 0
        bucketStart = nil
        recentBytes = 0
    }

    mutating func feedback(id: UInt64?, arrival: Double?, now: Double) {
        guard let first = flight.first else { return }
        let index: Int
        if let id {
            guard id >= first.id, id <= serial else { return }
            index = Int(id-first.id)
        } else { index = 0 }
        let sample = flight[index]
        let bytes = flight.prefix(index+1).reduce(0) { $0 + $1.size }
        flight.removeFirst(index+1)
        // Release old flight credit, but never train the new route on its predecessor.
        guard sample.id > routeBoundary else { return }
        let rtt = max(0.001,min(5,now-sample.time))
        history.append((now,rtt))
        history.removeAll { now-$0.time > 15 }
        baseline = history.map(\.rtt).min() ?? rtt
        queue = 0.8*queue + 0.2*max(0,rtt-baseline)
        let rx = arrival ?? now
        guard rx.isFinite, rx >= 0, rx < 1e12 else { resetTrend(); return }
        if let prior = previous {
            let gap = sample.time-prior.send
            let interval = rx-prior.receive
            if gap > 0.55 || interval < 0 || interval > 1.5 {
                resetTrend()
            } else {
                accumulated += min(0.25,max(-0.25,interval-gap))
                smoothed += 0.25*(accumulated-smoothed)
                trend.append((rx,smoothed))
                if trend.count > 18 { trend.removeFirst() }
                if trend.count >= 5, rx-trend[0].time > 0.075 {
                    let n = Double(trend.count)
                    let x = trend.reduce(0) { $0+$1.time }/n
                    let y = trend.reduce(0) { $0+$1.delay }/n
                    var variance = 0.0, covariance = 0.0
                    for point in trend {
                        variance += (point.time-x)*(point.time-x)
                        covariance += (point.time-x)*(point.delay-y)
                    }
                    slope = covariance / max(variance,0.000001)
                }
            }
        }
        previous = (sample.time,rx)
        if let start = bucketStart {
            recentBytes += bytes
            if rx-start >= 0.25 {
                let measured = Double(recentBytes)*8/(rx-start)
                throughput = throughput == 0 ? measured : throughput*0.7+measured*0.3
                recentBytes = 0
                bucketStart = rx
            }
        } else { bucketStart = rx }
        overloaded = (slope > 0.06 && queue > 0.022) || queue > 0.16 ? overloaded+1 : 0
        if overloaded >= 3, now-lastChange > max(0.25,baseline*0.6) {
            let reduced = Double(target)*0.80
            let estimate = throughput > 0 ? max(Double(target)*0.65,throughput*0.88) : reduced
            target = max(650000,Int(min(reduced,estimate)))
            lastChange = now
            overloaded = 0
        } else if trend.count >= 6, queue < 0.035, abs(slope) < 0.04, now-lastChange > 0.8 {
            target = min(limit,target+max(100000,target/14))
            lastChange = now
        }
    }
}

import Darwin
import Foundation
import os

/// A single foreground invitation can own one optional direct socket. The
/// directory socket remains responsible for consent, revocation and expiry.
final class AssistPath: Sendable {
    enum Event: Sendable {
        case offer(String), received(Data), relay(Data), displayed(UInt64), direct(Bool), fallback, stopped
    }
    private struct State {
        var closed = false
        var relayOnly = false
        var active = false
        var candidate: String?
        var lease = ContinuousClock.now
        var queue = [Data]()
        var shown: UInt64 = 0
    }
    private let state = OSAllocatedUnfairLock(initialState:State())
    private let ready = DispatchSemaphore(value:0)
    private let keys: AssistDatagramKeys
    private let host: Bool
    private let event: @Sendable (Event) -> Void

    init(keys: AssistDatagramKeys, host: Bool, event: @escaping @Sendable (Event) -> Void) {
        self.keys = keys
        self.event = event
        self.host = host
    }
    func start() {
        Thread.detachNewThread { [self] in run() }
    }
    func accept(_ hint:String) {
        guard hint.utf8.count == 48 else { return }
        if state.withLock({ s in
            guard !s.closed, s.candidate == nil else { return false }
            s.candidate = hint
            return true
        }) { ready.signal() }
    }
    func renew() { state.withLock { $0.lease = .now } }
    func send(_ sealed:Data) -> Bool {
        state.withLock { s in
            guard s.active, !s.closed, !s.relayOnly, s.queue.count < 4, s.lease + .seconds(9) > .now else { return false }
            s.queue.append(sealed)
            return true
        }
    }
    func acknowledge(_ n:UInt64) { state.withLock { $0.shown = n } }
    func useRelay() {
        state.withLock { $0.relayOnly = true }
        ready.signal()
    }
    func close() {
        state.withLock { $0.closed = true; $0.queue.removeAll() }
        ready.signal()
    }
    private var stopped: Bool { state.withLock { $0.closed || $0.relayOnly } }

    private func run() {
        var connected = false
        defer { if !connected && !stopped { event(.direct(false)) } }
        let fd = socket(AF_INET,SOCK_DGRAM,0)
        guard fd >= 0 else { return }
        defer { Darwin.close(fd) }
        var buffer: Int32 = 524288
        _ = setsockopt(fd,SOL_SOCKET,SO_RCVBUF,&buffer,4)
        guard fcntl(fd,F_SETFL,O_NONBLOCK) == 0, !stopped,
              let mapping = AssistMapping.discover(fd), !stopped,
              let hint = try? keys.sealHint(mapping.bytes) else { return }
        event(.offer(hint))
        guard ready.wait(timeout:.now()+14) == .success,
              let value = state.withLock({ $0.candidate }), !stopped,
              let decoded = try? keys.openHint(value), let peer = AssistMapping(decoded),
              peer.connect(fd) else { return }
        connected = true
        exchange(fd)
    }

    // The caller owns a connected socket and has validated the remote endpoint.
    func exchange(_ fd:Int32) {
        var pending: Data?
        pump(fd,pending:&pending)
        let previous = state.withLock { value in
            let copy = value
            value.active = false
            value.queue.removeAll()
            return copy
        }
        if previous.active {
            let last = keys.signed(AssistFragments.make(previous.closed ? 5 : 6,1))
            for _ in 0..<2 {
                _ = last.withUnsafeBytes { Darwin.send(fd,$0.baseAddress,$0.count,0) }
            }
        }
        guard !previous.closed else { return }
        if previous.active && !previous.relayOnly { event(.fallback) }
        event(.direct(false))
        // A queued touch belongs to the old path. It must never be replayed.
        if host {
            if let pending { event(.relay(pending)) }
            for record in previous.queue { event(.relay(record)) }
        }
    }

    private func pump(_ fd:Int32, pending:inout Data?) {
        func packet(_ data: Data) -> Bool {
            keys.signed(data).withUnsafeBytes { Darwin.send(fd,$0.baseAddress,$0.count,0) == $0.count }
        }
        func transmit(_ data: Data) -> Bool {
            let number = data.assistInt(36,8)
            let parts = (data.count+AssistFragments.part-1)/AssistFragments.part
            for index in 0..<parts {
                guard !stopped, packet(AssistFragments.make(3,number,data:data,index:index)) else { return false }
                if index%8 == 7 { usleep(1000) }
            }
            return true
        }
        var next = ContinuousClock.now, deadline = next + .seconds(12), due = next
        var challenge: UInt64 = 0, lastShown: UInt64 = 0
        var fragments = AssistFragments()
        var direct = false, retried = false
        var data = Data(count:AssistFragments.maximum+1)
        while !stopped {
            let time = ContinuousClock.now
            guard time < deadline, state.withLock({ time < $0.lease + .seconds(9) }) else { return }
            if time >= next {
                if challenge == 0 { challenge = UInt64.random(in:1...UInt64.max) }
                guard packet(AssistFragments.make(1,challenge)) else { return }
                next = time + .milliseconds(direct ? 1200 : 390)
            }
            if direct {
                let displayed = state.withLock { $0.shown }
                if !host, displayed > lastShown {
                    lastShown = displayed
                    _ = packet(AssistFragments.make(4,displayed))
                    _ = packet(AssistFragments.make(4,displayed))
                }
                if let item = pending, time >= due {
                    guard !retried, transmit(item) else { return }
                    retried = true
                    due = .now + .milliseconds(420)
                }
                if pending == nil, let item = state.withLock({ $0.queue.isEmpty ? nil : $0.queue.removeFirst() }) {
                    if host {
                        pending = item
                        due = time + .milliseconds(200)
                        retried = false
                    }
                    guard transmit(item) else { return }
                    if !host { _ = transmit(item) }
                }
            }
            var item = pollfd(fd:fd,events:Int16(POLLIN),revents:0)
            let available = poll(&item,1,12)
            if available < 0 && errno != EINTR { return }
            guard available > 0 else { continue }
            let count = data.withUnsafeMutableBytes { recv(fd,$0.baseAddress,$0.count,0) }
            if count < 0 && errno != EAGAIN && errno != EINTR { return }
            guard (47...AssistFragments.maximum).contains(count) else { continue }
            let datagram = Data(data.prefix(count))
            guard keys.authenticated(datagram) else { continue }
            let number = datagram.assistInt(1,8)
            if datagram[0] == 3 {
                // Apple's broadcast extension never receives any gesture.
                guard direct, !host else { continue }
                if lastShown > 0 && number == lastShown {
                    if datagram.assistInt(13,2) == 0 { _ = packet(AssistFragments.make(4,number)) }
                } else if let record = fragments.add(datagram) { event(.received(record)) }
                continue
            }
            guard count == 47 else { continue }
            switch datagram[0] {
            case 1: _ = packet(AssistFragments.make(2,number))
            case 2:
                guard challenge != 0 && number == challenge else { continue }
                challenge = 0
                deadline = .now + .milliseconds(4300)
                if !direct && !stopped {
                    direct = true
                    state.withLock { $0.active = true }
                    event(.direct(true))
                }
            case 4 where direct && host:
                if pending?.assistInt(36,8) == number {
                    pending = nil
                    event(.displayed(number))
                }
            case 6:
                useRelay()
                return
            case 5 where direct:
                close()
                event(.stopped)
                return
            default: break
            }
        }
    }
}

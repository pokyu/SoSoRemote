#!/bin/bash
# Exercise the real path actor without depending on a reachable STUN service.
# Fixtures supply already-authenticated relay records, never open a socket.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat Packages/OpenScreensKit/Sources/OpenScreensCore/Models/DesktopPath.swift >"$work/Check.swift"
cat >>"$work/Check.swift" <<'SWIFT'

struct DesktopInput: Codable {
    var videoCodecs: [String]?
    var route: DesktopOffer?
    static func control(_ name: String) -> DesktopInput { DesktopInput() }
}
enum DesktopVideoDecoder { static let capabilities: [String] = [] }
actor SecureRelay {
    var incoming: [Data]
    var written: [Data] = []
    private var reads = 0
    private let holdRead: Int?
    private(set) var held = false
    init(_ chunks: [Data], holdRead: Int? = nil) {
        incoming = chunks
        self.holdRead = holdRead
    }
    nonisolated func close() {}
    func release() { held = false }
    func read() async throws -> Data {
        reads += 1
        if reads == holdRead {
            held = true
            let deadline = ContinuousClock.now + .seconds(3)
            while held {
                guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
                try await Task.sleep(for: .milliseconds(1))
            }
        }
        guard !incoming.isEmpty else { throw URLError(.badServerResponse) }
        return incoming.removeFirst()
    }
    func write(_ data: Data, prefix: Data? = nil) async throws {
        try await Task.sleep(for: .milliseconds(1))
        if let prefix { written.append(prefix) }
        written.append(data)
    }
}
func word(_ value: UInt32) -> Data {
    var result = Data()
    result.put(value)
    return result
}
func marker(_ id: UInt32, _ size: UInt32 = .max) -> Data {
    Data("SoSoUDP1".utf8) + word(id) + word(size)
}
extension DesktopPath {
    func prepare(_ acked: UInt32, _ delivered: UInt32, _ backlog: [Data], pipeline: Bool = true) {
        peer = DesktopOffer(ip:0, port:0, key:Data(), pipeline:pipeline ? 1 : nil)
        directIn = true
        directOut = true
        received = delivered
        ack = acked
        sent = acked
        for packet in backlog { sent += 1; pending[sent] = packet }
    }
    func receiveMarker(_ bytes: Data) async throws { try await fallback(bytes) }
    func beginTransition() { moveOutboundToRelay() }
    func isSendingDirect() -> Bool { directOut }
    func receivedFrames() -> UInt32 { received }
}
@main struct Check {
    static func main() async throws {
        let key = Data([0,75]), frame = Data([4,0,0,0,2,10,20])
        let next = Data([78])
        let chunks = [word(1), word(2), key, word(7), frame]
        // A keystroke arrived via the fallback. No pending frames on this side.
        // The empty marker must precede the very next painted frame.
        let sink = SecureRelay(chunks)
        let host = DesktopPath(sink)
        await host.prepare(3, 0, [])
        try await host.receiveMarker(marker(2))
        let direct = await host.isSendingDirect()
        precondition(!direct)
        try await host.write(next)
        let sent = await sink.written
        precondition(sent == [marker(3,0),next])
        let k = try await host.read(), prefix = try await host.read(), body = try await host.read()
        precondition(k == Data([75]) && prefix == word(2) && body == Data([10,20]))
        // An ACK was lost. Skip the already-delivered first event, replay outbound
        // frames in order exactly once, even if both ends switched simultaneously.
        for simultaneous in [false,true] {
            let channel = SecureRelay(chunks)
            let path = DesktopPath(channel)
            await path.prepare(6, 1, [frame,key])
            if simultaneous { await path.beginTransition() }
            try await path.receiveMarker(marker(2))
            try await path.write(next)
            let records = await channel.written
            precondition(records == [marker(8),word(7),word(7),frame,word(2),key,next])
            let first = try await path.read(), second = try await path.read()
            precondition(first == word(2) && second == Data([10,20]))
            let count = await path.receivedFrames()
            precondition(count == 2)
        }
        // The second inbound packet is blocked while the first input causes a
        // new frame. Outbound replay must complete without waiting for more reads.
        let paused = SecureRelay(chunks, holdRead: 4)
        let duplex = DesktopPath(paused)
        await duplex.prepare(6, 0, [frame,key])
        let incoming = Task { try await duplex.receiveMarker(marker(2)) }
        for _ in 0..<200 {
            if await paused.held { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        let waiting = await paused.held
        precondition(waiting)
        let event = try await duplex.read()
        precondition(event == Data([75]))
        try await duplex.write(next)
        let beforeResume = await paused.written
        precondition(beforeResume == [marker(8),word(7),word(7),frame,word(2),key,next])
        await paused.release()
        try await incoming.value
        let remainingHeader = try await duplex.read(), remaining = try await duplex.read()
        precondition(remainingHeader == word(2) && remaining == Data([10,20]))
        print("PASS: delivered first input and sent reply in order while second replay record was still blocked")
        // A peer which cannot activate UDP sends an empty marker before any data.
        for modern in [true,false] {
            let sink = SecureRelay([])
            let path = DesktopPath(sink)
            await path.prepare(0,0,[],pipeline:modern)
            try await path.receiveMarker(marker(0,0))
            let direct = await path.isSendingDirect()
            precondition(direct == !modern)
            if modern {
                try await path.write(next)
                let sent = await sink.written
                precondition(sent == [marker(0,0),next])
            }
        }
        // Never switch outbound on an unrecognised marker or a bad replay range.
        for invalid in [Data([1]),marker(11),marker(1,0)] {
            let sink = SecureRelay([word(1)])
            let path = DesktopPath(sink)
            await path.prepare(0,0,[])
            do {
                try await path.receiveMarker(invalid)
                fatalError("Invalid marker accepted")
            } catch URLError.badServerResponse {}
            let direct = await path.isSendingDirect()
            precondition(direct)
        }
        print("PASS: immediate duplex fallback, ordering, empty and pending queues, simultaneous switches, lost ACK, legacy peer and rejected markers")
    }
}
SWIFT
xcrun swiftc -swift-version 6 -parse-as-library "$work/Check.swift" -o "$work/check"
"$work/check"

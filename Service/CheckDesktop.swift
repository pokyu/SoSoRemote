import Foundation
import RFBProtocol
import RFBTransport

// Synthetic RFB 3.8 server. No desktop, password, or listening port.
private func serve(_ peer: RelayDesktopConnection) async throws {
    try await peer.connect()
    let version = Data("RFB 003.008\n".utf8)
    try await peer.send(version.prefix(4))
    try await peer.send(version.suffix(8))
    let greeting = try await peer.read(exactly: 12)
    precondition(greeting == version)
    try await peer.send(Data([1,1]))
    let security = try await peer.read(exactly: 1)
    precondition(security == Data([1]))
    try await peer.send(Data(repeating: 0, count: 4))
    _ = try await peer.read(exactly: 1)
    try await peer.send(Data([0,2,0,2, 32,24,0,1, 0,255,0,255,0,255, 16,8,0,0,0,0,
                              0,0,0,4, 84,101,115,116]))
    var frameSent = false
    var clicked = false
    var typed = false
    while !clicked || !typed {
        let kind = try await peer.read(upTo: 1)
        switch kind.first! {
        case 0: _ = try await peer.read(exactly: 19)
        case 2:
            let header = try await peer.read(exactly: 3)
            let count = Int(header[1]) * 256 + Int(header[2])
            _ = try await peer.read(exactly: count * 4)
        case 3:
            _ = try await peer.read(exactly: 9)
            if !frameSent {
                frameSent = true
                try await peer.send(Data([0,0,0,1, 0,0,0,0,0,2,0,2, 0,0,0,0]) + pixels)
            }
        case 4:
            let key = try await peer.read(exactly: 7)
            precondition(key == Data([1,0,0,0,0,0,65]))
            typed = true
        case 5:
            let pointer = try await peer.read(exactly: 5)
            precondition(pointer == Data([1,0,1,0,1]))
            clicked = true
        default: fatalError("Unexpected RFB message \(kind.first!)")
        }
    }
}

private let pixels = Data([255,0,0,255, 0,255,0,255, 0,0,255,255, 255,255,255,255])

func checkDesktop(_ host: SecureRelay, _ controller: SecureRelay) async throws {
    let desktop = RelayDesktopConnection(host)
    async let served: Void = serve(desktop)
    let transport = RelayDesktopConnection(controller)
    let engine = TransportSession(host: "synthetic.invalid", port: 5900, password: "",
                                  preferredEncodings: [.raw], connection: transport, securityPolicy: .none)
    try await engine.connect()
    var received = false
    for await event in engine.events {
        if case let .framebufferUpdate(rects) = event {
            precondition(rects.count == 1 && rects[0].1 == pixels)
            received = true
            break
        }
    }
    precondition(received)
    try await engine.sendPointerEvent(buttonMask: 1, x: 1, y: 1)
    try await engine.sendKeyEvent(downFlag: true, key: 65)
    try await served
    await engine.disconnect()
    await desktop.close()
    print("RFB engine decoded synthetic pixels and returned pointer and key events")
}

func checkTruncation(_ read: Task<Data, Error>, _ connection: RelayDesktopConnection) async throws {
    do { _ = try await read.value; fatalError("Truncated read succeeded") }
    catch VNCProtocolError.connectionClosed {}
    await connection.close()
    await connection.close()
    do { try await connection.send(Data([0])); fatalError("Closed connection accepted input") }
    catch VNCProtocolError.connectionClosed {}
    print("Large buffered read, truncated EOF and idempotent close passed")
}

import CoreGraphics

func checkLoopback(client: DirectoryClient, trust: RelayTrust, mac: DirectorySession,
                   phone: DirectorySession, host: DirectoryClient.Publication) async throws {
    let context = CGContext(data: nil, width: 320, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 320, height: 200))
    let password = String(UUID().uuidString.prefix(8))
    let fixture = RFBTestServer(image: context.makeImage()!, configuration: .init(password: password))
    let port = try await fixture.start()
    defer { fixture.stop() }
    let (streams, continuation) = AsyncStream<SecureRelay>.makeStream()
    let sharing = Task {
        guard let grant = try await client.answerNextTicket(session: mac, acceptRelay: { $0 == phone.deviceID })
        else { fatalError("No grant") }
        let secure = try await trust.open(client, grant: grant, session: mac)
        continuation.yield(secure)
        continuation.finish()
        try await DirectoryClient.bridge(secure, local: TCPConnection(host: "127.0.0.1", port: port))
    }
    defer { sharing.cancel() }
    let transport = try await client.relayDesktop(host, session: phone, trust: trust)
    let engine = TransportSession(host: "synthetic.invalid", port: 5900, password: password,
                                  preferredEncodings: [.raw], connection: transport, securityPolicy: .vncAuthentication)
    try await engine.connect()
    var frame = false
    for await event in engine.events {
        if case let .framebufferUpdate(rects) = event {
            precondition(rects.first?.1.prefix(3) == Data([0,0,255]))
            frame = true
            break
        }
    }
    precondition(frame)
    if ProcessInfo.processInfo.environment["RELAY_IDLE_CHECK"] == "1" {
        guard let stream = await streams.first(where: { _ in true }) else { fatalError("Missing host stream") }
        for _ in 0..<5 {
            try await Task.sleep(for: .seconds(14))
            _ = try await client.snapshot(mac, heartbeat: true, hostname: host.hostname, responds: true)
        }
        let count = await stream.idleRecords
        precondition(count >= 3)
        precondition(!fixture.events.contains(.disconnected))
        print("70 seconds idle with \(count) authenticated keepalives")
    }
    try await engine.sendPointerEvent(buttonMask: 1, x: 15, y: 27)
    try await engine.sendKeyEvent(downFlag: true, key: 65)
    let matched = await fixture.waitForEvents { events in
        events.contains(.authenticated) && events.contains(.pointer(x: 15, y: 27, buttons: 1))
            && events.contains(.key(keysym: 65, isDown: true))
    }
    precondition(matched)
    sharing.cancel()
    try await sharing.value
    let closed = await fixture.waitForEvents { $0.contains(.disconnected) }
    precondition(closed)
    await engine.disconnect()
    print("Authenticated loopback desktop, encrypted input and host stop passed")
}

// Local wire benchmark, excluding the display decoder and screen capture.
func checkRelayLoad(sender: SecureRelay, viewer: RelayDesktopConnection, probe: RelayStream, grouped: Bool) async throws {
    let chunks = (0..<16).map { Data(repeating: UInt8($0), count: 65536) }
    let expected = chunks.reduce(into: Data()) { $0.append($1) }
    let blocks = 3072
    await probe.setExpandedReads(grouped)
    let before = await probe.receiveCount
    let start = ContinuousClock.now
    let frames = Task {
        for index in 0..<blocks {
            let block = chunks[index % chunks.count]
            try await sender.write(block)
        }
    }
    let receive = Task {
        for _ in 0..<(blocks / 16) {
            let bytes = try await viewer.read(exactly: expected.count)
            precondition(bytes == expected)
        }
        return ContinuousClock.now
    }
    var samples = [(ContinuousClock.Instant, Double)]()
    for index in 0..<120 {
        let event = Data([5, 1, 0, UInt8(index), 0, 1])
        let sent = ContinuousClock.now
        try await viewer.send(event)
        let input = try await sender.read()
        let elapsed = sent.duration(to: .now)
        precondition(input == event)
        samples.append((sent, Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15))
        try await Task.sleep(for: .milliseconds(2))
    }
    try await frames.value
    let finish = try await receive.value
    let elapsed = start.duration(to: finish)
    let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    let times = samples.filter { $0.0 < finish }.map { $0.1 }.sorted()
    precondition(!times.isEmpty)
    let rank = (times.count * 95 + 99) / 100 - 1
    let reads = await probe.receiveCount - before
    await probe.setExpandedReads(false)
    print(grouped ? "65556" : "65536", reads, "receives", String(format:
        "192 MiB %.1f MiB/s, %d input events under load, ms p50 %.3f p95 %.3f max %.3f",
        192 / seconds, times.count, times[(times.count - 1) / 2], times[rank], times.last!))
}

import CoreImage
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

// Feed a generated moving patch into the actual desktop pump. An Intel Mac
// with no HEVC encoder can still use H.264 or a compact JPEG.
func checkAdaptiveDesktop(_ sender: SecureRelay, _ remote: NativeDesktop) async throws {
    let watchdog = Task {
        try await Task.sleep(for: .seconds(30))
        remote.close()
    }
    defer { watchdog.cancel() }
    let width = 1920, height = 1080
    let context = CIContext()
    let decoder = DesktopVideoDecoder()
    let flow = DesktopFlow()
    var hello = DesktopInput.control("compact1")
    let capabilities = DesktopVideoDecoder.capabilities
    hello.videoCodecs = capabilities
    try await remote.send(hello)
    let offer = try await JSONDecoder().decode(DesktopInput.self, from: sender.read())
    let negotiated = await flow.consume(offer)
    precondition(negotiated && offer.videoCodecs == capabilities)
    struct Receipt: Decodable {
        let frameControl: String
        let frameID: UInt64
        let arrival: Double
    }
    let (frames, feed) = AsyncStream<DesktopCapture>.makeStream()
    let streaming = Task { try await flow.pump(frames, over: DesktopPath(sender)) }
    defer { feed.finish(); streaming.cancel() }
    var formats = Set<String>()
    for i in 0..<6 {
        var buffer: CVPixelBuffer?
        let options = [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String:Int]]
        let rc = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                                     options as CFDictionary, &buffer)
        guard rc == 0, let buffer else { throw URLError(.cannotDecodeContentData) }
        let x = 100 + i * 240
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        let patch = CIImage(color: .white).cropped(to: CGRect(x: x, y: 80, width: 100, height: 100))
        context.render(patch.composited(over: CIImage(color: .black)).cropped(to: rect), to: buffer)
        let started = ProcessInfo.processInfo.systemUptime
        feed.yield(DesktopCapture(surface: DesktopSurface(buffer)))
        let frame = try await remote.nextMedia()
        let image: CIImage
        if frame.video {
            guard let tag = frame.data.first, tag == 1 || tag == 2, capabilities & Int(tag) != 0 else {
                throw URLError(.badServerResponse)
            }
            let surface = try await decoder.decode(frame.data)
            image = CIImage(cvPixelBuffer: surface.buffer)
            formats.insert(tag == 2 ? "HEVC" : "H.264")
        } else {
            guard let jpeg = CIImage(data: frame.data) else { throw URLError(.cannotDecodeContentData) }
            image = jpeg
            formats.insert("JPEG")
        }
        precondition(image.extent == rect)
        func sample(_ x: Int) -> UInt8 {
            var rgba = SIMD4<UInt8>()
            context.render(image, toBitmap: &rgba, rowBytes: 4,
                           bounds: CGRect(x: x, y: 130, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
            return rgba.x
        }
        precondition(sample(x + 50) > 190 && sample(i == 0 ? 20 : x - 190) < 50)
        let response = try await sender.read()
        let ack = try JSONDecoder().decode(DesktopInput.self, from: response)
        let receipt = try JSONDecoder().decode(Receipt.self, from: response)
        precondition(ack.kind == .release && receipt.frameControl == "ack1" && receipt.frameID == UInt64(i + 1))
        // Both endpoints of this isolated test use the same monotonic clock.
        precondition(receipt.arrival >= started && receipt.arrival <= ProcessInfo.processInfo.systemUptime)
        let consumed = await flow.consume(ack)
        precondition(consumed)
    }
    feed.finish()
    try await streaming.value
    let mode = formats == ["JPEG"] ? "JPEG fallback only" : "negotiated video"
    print("Desktop relay, six moving 1080p frames and ACKs passed,", mode, "offered mask", capabilities, "received", formats.sorted())
}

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

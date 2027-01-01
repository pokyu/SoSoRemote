#if os(macOS) || os(iOS)
import Foundation
#if os(macOS)
import AppKit
import IOKit.pwr_mgt
import ScreenCaptureKit
#endif
import CoreImage
import Compression

public struct DesktopInput: Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case move, down, up, drag, scroll, keyDown, keyUp, release }
    public let kind: Kind
    public let x, y: Double
    public let code, count: Int
    public let flags: UInt64
    public var characters: String?
    // Optional so pre-upgrade peers see a regular down/up pair. When both ends
    // understand taps, a link stall cannot turn a tap into a held key.
    private var momentary: Bool?
    public static func tap(_ code:Int, flags:UInt64 = 0) -> [Self] {
        [Kind.keyDown,.keyUp].map {
            var event = Self($0,code:code,flags:flags)
            event.momentary = true
            return event
        }
    }
    func deliver(_ apply:(Self) throws -> Void) rethrows {
        guard momentary == true, characters == nil, kind == .keyDown || kind == .keyUp else {
            try apply(self)
            return
        }
        guard kind == .keyDown else { return }
        try apply(Self(.keyDown,code:code,flags:flags))
        try apply(Self(.keyUp,code:code,flags:flags))
    }
    var route: DesktopOffer?
    var videoCodecs: Int?
    // Missing means the original Apple behaviour. Other viewers can still use
    // the compact frame window and rate feedback without an LZFSE decoder.
    var supportsLZFSE: Bool?
    fileprivate var frameID: UInt64?
    fileprivate var arrival: Double?
    fileprivate var frameControl: String?
    static func control(_ name: String) -> DesktopInput {
        var input = DesktopInput(.release)
        input.frameControl = name
        return input
    }
    public init(_ kind: Kind, x: Double = 0, y: Double = 0, code: Int = 0, count: Int = 1, flags: UInt64 = 0) {
        self.kind = kind
        self.x = x
        self.y = y
        self.code = code
        self.count = count
        self.flags = flags
    }
}

public enum NativeQuality: String, CaseIterable, Codable, Sendable {
    case balanced, saver, sharp
    fileprivate var quality: Double {
        switch self { case .balanced: 0.88; case .saver: 0.64; case .sharp: 0.95 }
    }
    public var maxPixels: Int {
        switch self { case .saver: 1280; case .balanced: 2560; case .sharp: 3840 }
    }
    fileprivate var greeting: Data {
        Data((self == .balanced ? "SoSoDesktop/1" : "SoSoDesktop/1/" + rawValue).utf8)
    }
}

#if os(macOS)
/// CGDisplayIsActive is false while an attached display is asleep. Wait for
/// the current primary display before enumerating ScreenCaptureKit targets.
enum DesktopDisplay {
    enum Status { case ready, asleep, unavailable }

    static func currentStatus() -> Status {
        let main = CGMainDisplayID()
        if CGDisplayIsAsleep(main) != 0 { return .asleep }
        return CGDisplayIsActive(main) != 0 ? .ready : .unavailable
    }

    private static func wakeForRemoteUser() throws -> IOPMAssertionID {
        var assertion = IOPMAssertionID(0)
        guard IOPMAssertionDeclareUserActivity("SoSoRemote desktop connection" as CFString,
                                               kIOPMUserActiveRemote, &assertion) == kIOReturnSuccess
        else { throw URLError(.resourceUnavailable) }
        return assertion
    }

    static func waitUntilReady(
        status: () -> Status = currentStatus,
        wake: () throws -> IOPMAssertionID = wakeForRemoteUser,
        release: (IOPMAssertionID) -> Void = { _ = IOPMAssertionRelease($0) },
        retries: Int = 80
    ) async throws {
        var assertion: IOPMAssertionID?
        defer { if let assertion { release(assertion) } }
        for attempt in 0...retries {
            try Task.checkCancellation()
            switch status() {
            case .ready: return
            case .asleep:
                if assertion == nil { assertion = try wake() }
            case .unavailable: break
            }
            guard attempt < retries else { throw URLError(.resourceUnavailable) }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}

private final class DisplayFrames: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    let frames = AsyncStream<DesktopCapture>.makeStream(bufferingPolicy:.bufferingNewest(1))
    func stream(_ stream: SCStream, didStopWithError error: Error) { frames.continuation.finish() }
    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid, let buffer = sample.imageBuffer,
              let metadata = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                              as? [[SCStreamFrameInfo: Any]])?.first,
              metadata[.status] as? Int == SCFrameStatus.complete.rawValue else { return }
        frames.continuation.yield(DesktopCapture(surface: DesktopSurface(buffer)))
    }
}

struct DesktopCapture: Sendable {
    let surface: DesktopSurface
    var verified = false
}

private struct DesktopEvents {
    let display: CGDirectDisplayID
    var keys = Set<CGKeyCode>()
    var buttons = Set<Int>()
    var point = CGPoint.zero
    mutating func release() {
        for key in keys { CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false)?.post(tap: .cghidEventTap) }
        for button in buttons { mouse(button, .up)?.post(tap: .cghidEventTap) }
        keys.removeAll()
        buttons.removeAll()
    }
    func mouse(_ button: Int, _ kind: DesktopInput.Kind) -> CGEvent? {
        let type: CGEventType
        switch kind {
        case .down: type = button == 0 ? .leftMouseDown : .rightMouseDown
        case .up: type = button == 0 ? .leftMouseUp : .rightMouseUp
        case .drag: type = button == 0 ? .leftMouseDragged : .rightMouseDragged
        default: type = .mouseMoved
        }
        return CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point,
                       mouseButton: button == 0 ? .left : .right)
    }
    mutating func apply(_ input: DesktopInput) throws {
        guard AXIsProcessTrusted(), CGPreflightScreenCaptureAccess(), CGDisplayIsActive(display) != 0
        else { throw URLError(.noPermissionsToReadFile) }
        let event: CGEvent?
        switch input.kind {
        case .release: release(); return
        case .keyDown, .keyUp:
            if let text = input.characters {
                guard input.kind == .keyDown, input.code == 255, !text.isEmpty, text.utf16.count <= 20 else { return }
                let units = Array(text.utf16)
                for pressed in [true,false] {
                    let unicode = CGEvent(keyboardEventSource:nil,virtualKey:0,keyDown:pressed)
                    unicode?.flags = []
                    unicode?.keyboardSetUnicodeString(stringLength:units.count,unicodeString:units)
                    unicode?.post(tap:.cghidEventTap)
                }
                return
            }
            guard (0...127).contains(input.code) else { return }
            let key = CGKeyCode(input.code)
            if input.kind == .keyDown { keys.insert(key) } else { keys.remove(key) }
            event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: input.kind == .keyDown)
        case .scroll:
            guard abs(input.x) <= 10000, abs(input.y) <= 10000 else { return }
            event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                            wheel1: Int32(input.y), wheel2: Int32(input.x), wheel3: 0)
        default:
            guard (0...1).contains(input.x), (0...1).contains(input.y), (0...1).contains(input.code) else { return }
            let bounds = CGDisplayBounds(display)
            point = CGPoint(x: bounds.minX + input.x * (bounds.width - 1), y: bounds.minY + input.y * (bounds.height - 1))
            if input.kind == .down { buttons.insert(input.code) }
            if input.kind == .up { buttons.remove(input.code) }
            event = mouse(input.code, input.kind)
            event?.setIntegerValueField(.mouseEventClickState, value: Int64(min(3,max(1,input.count))))
        }
        event?.flags = CGEventFlags(rawValue: input.flags & 0x1e0000)
        event?.post(tap: .cghidEventTap)
    }
}

// The viewer advertises support in a benign release event. Older hosts ignore
// the extra JSON field and continue sending ordinary JPEG records.
actor DesktopFlow {
    private var enabled = false
    private var codecs = 0
    private var useLZFSE = true
    private let preset: NativeQuality
    private let context = CIContext(options:[.cacheIntermediates:false])
    private var encoder: DesktopVideoEncoder?
    private var control: MediaCongestion
    private var nextSend = 0.0
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    init(_ preset: NativeQuality = .balanced) {
        self.preset = preset
        let ceiling: Int
        switch preset { case .sharp: ceiling = 40000000; case .balanced: ceiling = 20000000; case .saver: ceiling = 5000000 }
        control = MediaCongestion(maximum:ceiling)
    }

    private func compress(_ surface: DesktopSurface) -> Data? {
        if encoder == nil {
            let bitrate = control.target
            for mask in [2,1] where codecs & mask != 0 {
                if let candidate = try? DesktopVideoEncoder(width:CVPixelBufferGetWidth(surface.buffer),
                    height:CVPixelBufferGetHeight(surface.buffer),hevc:mask == 2,bitrate:bitrate) {
                    encoder = candidate
                    break
                }
            }
        }
        guard let encoder, let packet = try? encoder.encode(surface) else {
            self.encoder = nil
            codecs = 0
            return nil
        }
        return packet
    }

    private func jpeg(_ surface: DesktopSurface) -> Data? {
        let image = CIImage(cvPixelBuffer:surface.buffer)
        for level in [preset.quality, 0.72, 0.48] where level <= preset.quality {
            if let bytes = context.jpegRepresentation(of:image,colorSpace:CGColorSpaceCreateDeviceRGB(),
                options:[CIImageRepresentationOption(rawValue:kCGImageDestinationLossyCompressionQuality as String):level]),
                bytes.count <= 4194304 { return bytes }
        }
        return nil
    }
    private let credits = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))

    func consume(_ event: DesktopInput) -> Bool {
        if event.kind == .keyDown || event.kind == .down || event.kind == .scroll {
            control.interaction(now:now)
            nextSend = min(nextSend,now)
            credits.continuation.yield(())
        }
        guard event.kind == .release, let command = event.frameControl else { return false }
        if command == "compact1", !enabled {
            enabled = true
            codecs = event.videoCodecs ?? 0
            useLZFSE = event.supportsLZFSE ?? true
        }
        if command == "ack1" {
            let old = control.target
            control.feedback(id:event.frameID,arrival:event.arrival,now:now)
            if old != control.target { encoder?.setRate(control.target) }
            #if SOSO_DESKTOP_LAB
            Lab.trace("feedback base=\(Int(control.baseline*1000)) queue=\(Int(control.queue*1000)) kbps=\(control.target/1000)")
            #endif
            credits.continuation.yield(())
        }
        return true
    }

    private func send(_ bytes: Data, over channel: DesktopPath, video: Bool, direct: Bool) async throws {
        let started = now
        control.sent(bytes:bytes.count,now:started)
        let pacing = direct ? 0 : control.target * 5 / 4
        if pacing > 0 {
            nextSend = started + min(0.1,Double(bytes.count)*8/Double(pacing))
        }
        try await NativeDesktop.sendFrame(bytes,over:channel,compact:!video,video:video,pacing:pacing)
    }

    func pump(_ frames: AsyncStream<DesktopCapture>, over channel: DesktopPath) async throws {
        // Avoid flooding the relay with legacy full frames during negotiation.
        // A legacy viewer still gets its first frame immediately.
        let deadline = ContinuousClock.now + .milliseconds(900)
        var previous = Data()
        var signals = credits.stream.makeAsyncIterator()
        var source = frames.makeAsyncIterator()
        while !Task.isCancelled {
            // Wait before pulling the newest frame, never queue old screenshots.
            let direct = await channel.isDirect
            let old = control.target
            control.route(direct:direct)
            if old != control.target { encoder?.setRate(control.target) }
            while !control.canSend(now:now) {
                guard await signals.next() != nil else { return }
            }
            // Delay before sampling, never queue encoded dependent pictures.
            while nextSend > now {
                try await Task.sleep(for:.milliseconds(3))
            }
            guard let capture = await source.next() else { return }
            if !enabled && previous.isEmpty {
                let grace = ContinuousClock.now + .milliseconds(25)
                while !enabled && ContinuousClock.now < grace { try await Task.sleep(for:.milliseconds(1)) }
            }
            if codecs != 0, let bytes = compress(capture.surface) {
                #if SOSO_DESKTOP_LAB
                if capture.verified { await Lab.expect(bytes) }
                Lab.trace("video \(bytes[0]) size \(bytes.count)")
                #endif
                try await send(bytes,over:channel,video:true,direct:direct)
                continue
            }
            guard let jpeg = jpeg(capture.surface) else { continue }
            #if SOSO_DESKTOP_LAB
            if capture.verified { await Lab.expect(jpeg) }
            #endif
            if enabled {
                let packet = DesktopCodec.pack(jpeg, previous: previous, compress: useLZFSE)
                #if SOSO_DESKTOP_LAB
                Lab.trace("compact \(packet.count)/\(jpeg.count)")
                #endif
                previous = jpeg
                try await send(packet,over:channel,video:false,direct:direct)
            } else {
                try await NativeDesktop.sendFrame(jpeg, over: channel)
                while !enabled && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(15))
                }
            }
        }
    }
}

#endif
actor DesktopCodec {
    private var previous = Data()
    static func pack(_ jpeg: Data, previous: Data, compress: Bool = true) -> Data {
        let limit = min(jpeg.count, previous.count)
        var prefix = 0, suffix = 0
        if limit > 0 {
            jpeg.withUnsafeBytes { (a: UnsafeRawBufferPointer) in
                previous.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                    while prefix < limit && a[prefix] == b[prefix] { prefix += 1 }
                    while suffix < limit-prefix && a[a.count-1-suffix] == b[b.count-1-suffix] { suffix += 1 }
                }
            }
        }
        let middle = jpeg.dropFirst(prefix).dropLast(suffix)
        var result = Data()
        for n in [prefix, suffix, middle.count] {
            withUnsafeBytes(of: UInt32(n).bigEndian) { result.append(contentsOf: $0) }
        }
        if compress, middle.count > 512, let compressed = try? (middle as NSData).compressed(using: .lzfse),
           compressed.length < middle.count {
            result.append(compressed as Data)
        } else { result.append(middle) }
        return result
    }

    func unpack(_ packet: Data) throws -> Data {
        guard packet.count >= 12 else { throw URLError(.badServerResponse) }
        func number(_ i: Int) -> Int { packet[i..<i+4].reduce(0) { ($0 << 8) | Int($1) } }
        let prefix = number(0), suffix = number(4), length = number(8)
        guard prefix + suffix <= previous.count, (1...4194304).contains(prefix+suffix+length),
              packet.count-12 <= length else { throw URLError(.badServerResponse) }
        var jpeg = Data(previous.prefix(prefix))
        if packet.count-12 == length {
            jpeg.append(packet.dropFirst(12))
        } else {
            guard packet.count > 12 else { throw URLError(.badServerResponse) }
            var output = Data(count: length+1)
            let size = output.withUnsafeMutableBytes { dst in
                packet.withUnsafeBytes { src in
                    compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, length+1,
                        src.bindMemory(to: UInt8.self).baseAddress!+12, packet.count-12, nil, COMPRESSION_LZFSE)
                }
            }
            guard size == length else { throw URLError(.badServerResponse) }
            jpeg.append(output.prefix(size))
        }
        jpeg.append(previous.suffix(suffix))
        previous = jpeg
        return jpeg
    }
}

private actor FrameReceipts {
    private var serial: UInt64 = 0
    func issue() -> DesktopInput {
        serial += 1
        var ack = DesktopInput.control("ack1")
        ack.frameID = serial
        ack.arrival = ProcessInfo.processInfo.systemUptime
        return ack
    }
}

public final class NativeDesktop: Sendable {
    private let receipts = FrameReceipts()
    private let decoder = DesktopCodec()
    private let stream: DesktopPath
    private init(_ stream: SecureRelay) { self.stream = DesktopPath(stream) }
    public var usingDirectPath: Bool { get async { await stream.isDirect } }
    public func close() { stream.close() }
    deinit { stream.close() }

    public static func connect(_ client: DirectoryClient, host: DirectoryClient.Publication,
                               session: DirectorySession, quality: NativeQuality = .balanced) async throws -> NativeDesktop {
        let hello = quality.greeting
        guard try await client.allowDesktop(host.id, session: session) else { throw URLError(.userAuthenticationRequired) }
        let grant = try await client.requestRelay(host, session: session)
        let channel = try await RelayTrust.shared.open(client, grant: grant, session: session)
        let desktop = NativeDesktop(channel)
        try await desktop.stream.viewer(hello)
        return desktop
    }

    public func send(_ input: DesktopInput) async throws {
        try await stream.write(JSONEncoder().encode(input))
    }

    public func nextMedia() async throws -> (data: Data, video: Bool) {
        let header = try await stream.read()
        guard header.count == 4 else { throw URLError(.badServerResponse) }
        let marker = header.reduce(0) { ($0 << 8) | Int($1) }
        let compact = marker & 0x80000000 != 0
        let video = marker & 0x40000000 != 0
        guard !video || !compact else { throw URLError(.badServerResponse) }
        let length = marker & 0x3fffffff
        guard (1...(compact ? 4194316 : 4194304)).contains(length) else { throw URLError(.dataLengthExceedsMaximum) }
        var frame = Data()
        while frame.count < length {
            let part = try await stream.read()
            guard part.count <= length - frame.count else { throw URLError(.badServerResponse) }
            frame.append(part)
        }
        if compact || video {
            if compact { frame = try await decoder.unpack(frame) }
            // Send arrival feedback without waiting for the reverse path.
            let ack = await receipts.issue()
            Task { [stream] in
                do { try await stream.write(JSONEncoder().encode(ack)) }
                catch { stream.close() }
            }
        }
        return (frame,video)
    }

    #if os(macOS)
    static func sendFrame(_ frame: Data, over channel: DesktopPath, compact: Bool = false, video: Bool = false, pacing: Int = 0) async throws {
        let marker = UInt32(frame.count) | (compact ? 0x80000000 : video ? 0x40000000 : 0)
        let header = withUnsafeBytes(of: marker.bigEndian) { Data($0) }
        let batch = pacing > 0 ? 16384 : 3 * 65536
        let start = ContinuousClock.now
        for offset in stride(from: 0, to: frame.count, by: batch) {
            if pacing > 0 && offset > batch {
                // Two chunks of burst credit keep small updates immediate.
                let seconds = Double(offset-batch)*8/Double(pacing)
                try await Task.sleep(until:start + .seconds(seconds),clock:.continuous)
            }
            try await channel.write(frame.subdata(in: offset..<min(frame.count,offset+batch)),
                                    prefix: offset == 0 ? header : nil)
        }
    }

    #if SOSO_DESKTOP_TEST
    static func checkFrames(_ host: SecureRelay, _ viewer: SecureRelay) async throws {
        let codec = DesktopCodec()
        let base = Data(repeating: 0xa1, count: 300000)
        let portable = DesktopCodec.pack(base, previous: Data(), compress: false)
        precondition(portable.count == base.count + 12 && portable.dropFirst(12) == base)
        let old = try JSONDecoder().decode(DesktopInput.self, from: JSONEncoder().encode(DesktopInput.control("compact1")))
        precondition(old.supportsLZFSE == nil)
        let android = try JSONDecoder().decode(DesktopInput.self, from:
            Data(#"{"kind":"release","x":0,"y":0,"count":1,"code":0,"flags":0,"frameControl":"compact1","videoCodecs":1,"supportsLZFSE":false}"#.utf8))
        precondition(android.supportsLZFSE == false && android.videoCodecs == 1)
        var edited = base
        edited[20000] = 0xf0
        var previous = Data()
        for frame in [base, edited, edited, Data([1]), Data([1,2]), base] {
            let payload = DesktopCodec.pack(frame, previous: previous)
            let decoded = try await codec.unpack(payload)
            precondition(decoded == frame)
            previous = frame
        }
        for invalid in [Data(), Data(repeating: 255, count: 12), Data(repeating: 0, count: 12)] {
            do {
                _ = try await codec.unpack(invalid)
                preconditionFailure("Invalid frame accepted")
            } catch is URLError {}
        }
        print("Compact desktop roundtrip and invalid records passed")
        let remote = NativeDesktop(viewer)
        let data = Data(repeating: 77, count: 327689)
        async let sending: Void = sendFrame(data, over: DesktopPath(host))
        let received = try await remote.nextMedia().data
        try await sending
        precondition(received == data)
        try await remote.send(.init(.down, x: 0.4, y: 0.7))
        let input = try await JSONDecoder().decode(DesktopInput.self, from: host.read())
        precondition(input.kind == .down && input.x == 0.4 && input.y == 0.7)
        print("Native encrypted multi-record frame and pointer passed")
        try await checkAdaptiveDesktop(host, remote)
        try await checkDesktop(host,viewer)
        withExtendedLifetime(remote) {}
    }
    #endif

    private static func checkHostAccess() throws {
        try Task.checkCancellation()
        guard AXIsProcessTrusted(), CGPreflightScreenCaptureAccess()
        else { throw URLError(.noPermissionsToReadFile) }
    }

    public static func host(_ client: DirectoryClient, grant: DirectoryClient.AcceptedConnection,
                            session: DirectorySession) async throws {
        guard grant.hostID == session.deviceID else { throw URLError(.noPermissionsToReadFile) }
        try checkHostAccess()
        let channel = try await RelayTrust.shared.open(client, grant: grant, session: session)
        let path = DesktopPath(channel)
        defer { path.close() }
        let hello = try await channel.read()
        guard let preset = NativeQuality.allCases.first(where: { $0.greeting == hello }) else { throw URLError(.badServerResponse) }
        try await channel.write(hello)
        try await path.host()
        // An inbox poll or an unverified request must never light the screen.
        // Recheck after the handshake in case the owner stopped access.
        try checkHostAccess()
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleDisplaySleepDisabled], reason: "SoSoRemote connected desktop")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        try await DesktopDisplay.waitUntilReady()
        try checkHostAccess()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() })
        else { throw URLError(.resourceUnavailable) }
        let id = display.displayID
        let config = SCStreamConfiguration()
        let mode = CGDisplayCopyDisplayMode(id)
        let width = mode?.pixelWidth ?? display.width
        let height = mode?.pixelHeight ?? display.height
        let scale = min(1, Double(preset.maxPixels) / Double(max(width,height)))
        config.width = max(2,Int(Double(width) * scale) & ~1)
        config.height = max(2,Int(Double(height) * scale) & ~1)
        config.minimumFrameInterval = CMTime(value: 1, timescale: preset == .saver ? 24 : 60)
        config.showsCursor = true
        config.queueDepth = 3
        let output = DisplayFrames()
        let capture = SCStream(filter: SCContentFilter(display: display, excludingWindows: []),
                               configuration: config, delegate: output)
        try capture.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "SoSoRemote.frames"))
        try checkHostAccess()
        try await capture.startCapture()
        defer { capture.stopCapture(completionHandler: nil) }
        let flow = DesktopFlow(preset)
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await flow.pump(output.frames.stream, over: path) }
            group.addTask {
                var events = DesktopEvents(display: id)
                defer { events.release() }
                while !Task.isCancelled {
                    let data = try await path.read()
                    try Task.checkCancellation()
                    guard data.count < 1024 else { throw URLError(.badServerResponse) }
                    let input = try JSONDecoder().decode(DesktopInput.self, from: data)
                    if await flow.consume(input) { continue }
                    try input.deliver { try events.apply($0) }
                }
            }
            defer { channel.close(); group.cancelAll() }
            try await group.next()
        }
    }
    #endif
}
#endif

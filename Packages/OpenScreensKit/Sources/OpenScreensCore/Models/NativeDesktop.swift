#if os(macOS)
import AppKit
import ScreenCaptureKit
import CoreImage

public struct DesktopInput: Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case move, down, up, drag, scroll, keyDown, keyUp, release }
    public let kind: Kind
    public let x, y: Double
    public let code, count: Int
    public let flags: UInt64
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
        switch self { case .balanced: 0.78; case .saver: 0.58; case .sharp: 0.90 }
    }
    fileprivate var greeting: Data {
        Data((self == .balanced ? "SoSoDesktop/1" : "SoSoDesktop/1/" + rawValue).utf8)
    }
}

private final class DisplayFrames: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    let frames = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private let context = CIContext()
    let quality: Double
    init(_ quality: Double) { self.quality = quality; super.init() }
    func stream(_ stream: SCStream, didStopWithError error: Error) { frames.continuation.finish() }
    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid, let buffer = sample.imageBuffer,
              let metadata = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                              as? [[SCStreamFrameInfo: Any]])?.first,
              metadata[.status] as? Int == SCFrameStatus.complete.rawValue else { return }
        let image = CIImage(cvPixelBuffer: buffer)
        if let data = context.jpegRepresentation(of: image, colorSpace: CGColorSpaceCreateDeviceRGB(),
              options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality]) {
            frames.continuation.yield(data)
        }
    }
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

public final class NativeDesktop: Sendable {
    private let stream: SecureRelay
    private init(_ stream: SecureRelay) { self.stream = stream }
    public func close() { stream.close() }
    deinit { stream.close() }

    public static func connect(_ client: DirectoryClient, host: DirectoryClient.Publication,
                               session: DirectorySession, quality: NativeQuality = .balanced) async throws -> NativeDesktop {
        let hello = quality.greeting
        guard try await client.verifyDevice(host.id, session: session)?.trusted == true else { throw URLError(.userAuthenticationRequired) }
        let grant = try await client.requestRelay(host, session: session)
        let channel = try await RelayTrust.shared.open(client, grant: grant, session: session)
        let desktop = NativeDesktop(channel)
        try await channel.write(hello)
        guard try await channel.read() == hello else { throw URLError(.badServerResponse) }
        return desktop
    }

    public func send(_ input: DesktopInput) async throws {
        try await stream.write(JSONEncoder().encode(input))
    }

    public func nextFrame() async throws -> Data {
        let header = try await stream.read()
        guard header.count == 4 else { throw URLError(.badServerResponse) }
        let length = header.reduce(0) { ($0 << 8) | Int($1) }
        guard (1...4194304).contains(length) else { throw URLError(.dataLengthExceedsMaximum) }
        var frame = Data()
        while frame.count < length {
            let part = try await stream.read()
            guard part.count <= length - frame.count else { throw URLError(.badServerResponse) }
            frame.append(part)
        }
        return frame
    }

    static func sendFrame(_ frame: Data, over channel: SecureRelay) async throws {
        try await channel.write(withUnsafeBytes(of: UInt32(frame.count).bigEndian) { Data($0) })
        for offset in stride(from: 0, to: frame.count, by: 65536) {
            try await channel.write(frame.subdata(in: offset..<min(frame.count,offset+65536)))
        }
    }

    #if SOSO_DESKTOP_TEST
    static func checkFrames(_ host: SecureRelay, _ viewer: SecureRelay) async throws {
        let remote = NativeDesktop(viewer)
        let data = Data(repeating: 77, count: 327689)
        async let sending: Void = sendFrame(data, over: host)
        let received = try await remote.nextFrame()
        try await sending
        precondition(received == data)
        try await remote.send(.init(.down, x: 0.4, y: 0.7))
        let input = try await JSONDecoder().decode(DesktopInput.self, from: host.read())
        precondition(input.kind == .down && input.x == 0.4 && input.y == 0.7)
        print("Native encrypted multi-record frame and pointer passed")
        try await checkDesktop(host,viewer)
        withExtendedLifetime(remote) {}
    }
    #endif

    public static func host(_ client: DirectoryClient, grant: DirectoryClient.AcceptedConnection,
                            session: DirectorySession) async throws {
        guard grant.hostID == session.deviceID, AXIsProcessTrusted(), CGPreflightScreenCaptureAccess()
        else { throw URLError(.noPermissionsToReadFile) }
        let channel = try await RelayTrust.shared.open(client, grant: grant, session: session)
        defer { channel.close() }
        let hello = try await channel.read()
        guard let preset = NativeQuality.allCases.first(where: { $0.greeting == hello }) else { throw URLError(.badServerResponse) }
        try await channel.write(hello)
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() })
        else { throw URLError(.resourceUnavailable) }
        let id = display.displayID
        let config = SCStreamConfiguration()
        let scale = min(1, (preset == .saver ? 1280.0 : 1920.0) / Double(max(display.width,display.height)))
        config.width = Int(Double(display.width) * scale)
        config.height = Int(Double(display.height) * scale)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 24)
        config.showsCursor = true
        config.queueDepth = 3
        let output = DisplayFrames(preset.quality)
        let capture = SCStream(filter: SCContentFilter(display: display, excludingWindows: []),
                               configuration: config, delegate: output)
        try capture.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "SoSoRemote.frames"))
        try Task.checkCancellation()
        try await capture.startCapture()
        defer { capture.stopCapture(completionHandler: nil) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                for await frame in output.frames.stream {
                    try Task.checkCancellation()
                    guard frame.count <= 4194304 else { continue }
                    try await sendFrame(frame, over: channel)
                }
            }
            group.addTask {
                var events = DesktopEvents(display: id)
                defer { events.release() }
                while !Task.isCancelled {
                    let data = try await channel.read()
                    try Task.checkCancellation()
                    guard data.count < 1024 else { throw URLError(.badServerResponse) }
                    try events.apply(JSONDecoder().decode(DesktopInput.self, from: data))
                }
            }
            defer { channel.close(); group.cancelAll() }
            try await group.next()
        }
    }
}
#endif

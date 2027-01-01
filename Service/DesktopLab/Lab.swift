import CoreImage
import CryptoKit
import AppKit
import Foundation

// Only the account sheet and library are replaced. The viewer window, canvas,
// session handshake, transport and frame decoder come from the shipping client.
@MainActor final class DeviceAccount {
    struct Login { let server: URL; let session: DirectorySession }
    struct Destination {
        let deviceID: UUID
        let publication: DirectoryClient.Publication
        let relay = true
        var viewing = false
        let name = "SoSoRemote · Desktop Lab"
    }
    static let shared = DeviceAccount()
    var login: Login?
    var message: String? { didSet { if let message { print(message) } } }
    let accountSessions = AccountSessionRegistry()
    static func client(_ url: URL) throws -> DirectoryClient { try DirectoryClient(endpoint:url) }
}

@MainActor final class InternetCollection {
    var previews = [UUID:CGImage]()
    func connected(_ id: UUID) { print("Viewer decoded first desktop frame") }
    func quality(_ id: UUID) -> NativeQuality { .balanced }
}

struct LabFailure: Error { let reason: String }

final class LabVM: Sendable {
    let process = Process()
    let reader = Pipe()
    let writer = Pipe()
    init() throws {
        process.executableURL = URL(fileURLWithPath:"/usr/bin/env")
        process.arguments = ["docker","run","--rm","-i","--name",ProcessInfo.processInfo.environment["LAB_VM"]!,
          "--network=none","--cap-drop=ALL","--security-opt=no-new-privileges","--memory=512m",
          "--pids-limit=128","--read-only","--tmpfs","/tmp:rw,nosuid,nodev,mode=1777,size=128m","soso-desktop-lab"]
        process.standardInput = writer
        process.standardOutput = reader
        try process.run()
    }
    func stop() {
        try? writer.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
    }
    func bytes(_ length:Int) throws -> Data {
        var data=Data()
        while data.count < length {
            guard let chunk=try reader.fileHandleForReading.read(upToCount:length-data.count), !chunk.isEmpty
            else { throw LabFailure(reason:"X11 desktop stopped") }
            data.append(chunk)
        }
        return data
    }
    func serve(_ channel: SecureRelay) async throws {
        let path = DesktopPath(channel)
        defer { path.close(); stop() }
        let hello=try await channel.read()
        guard hello == Data("SoSoDesktop/1".utf8) else { throw URLError(.badServerResponse) }
        try await channel.write(hello)
        try await path.host()
        let flow = DesktopFlow()
        try await withThrowingTaskGroup(of:Void.self) { group in
            let (frames, sink) = AsyncStream<DesktopCapture>.makeStream(bufferingPolicy: .bufferingNewest(1))
            group.addTask {
                let context = CIContext()
                defer { sink.finish() }
                while !Task.isCancelled {
                    let header = try self.bytes(4).reduce(0) { ($0 << 8) | Int($1) }
                    let length = header & 0x7fffffff
                    guard (1...4194304).contains(length) else { throw URLError(.badServerResponse) }
                    let jpeg = try self.bytes(length)
                    guard let image = CIImage(data:jpeg) else { throw URLError(.badServerResponse) }
                    var buffer: CVPixelBuffer?
                    guard CVPixelBufferCreate(nil,1040,650,kCVPixelFormatType_32BGRA,
                        [kCVPixelBufferIOSurfacePropertiesKey:[:] as [String:Int]] as CFDictionary,&buffer) == 0,
                          let buffer else { throw URLError(.cannotDecodeContentData) }
                    context.render(image,to:buffer)
                    Lab.trace("capture \(jpeg.count)")
                    sink.yield(DesktopCapture(surface:DesktopSurface(buffer),verified:header & 0x80000000 != 0))
                }
            }
            group.addTask {
                try await flow.pump(frames,over:path)
            }
            group.addTask {
                while !Task.isCancelled {
                    let packet = try await path.read()
                    let input = try JSONDecoder().decode(DesktopInput.self,from:packet)
                    if await flow.consume(input) { continue }
                    Lab.trace("input arrived")
                    try input.deliver { event in
                        let record = try JSONEncoder().encode(event)
                        try self.writer.fileHandleForWriting.write(contentsOf:record+Data([10]))
                    }
                }
            }
            defer { channel.close(); self.stop(); group.cancelAll() }
            try await group.next()
        }
    }
}

@main struct Lab {
    static func trace(_ stage:String) {
        if ProcessInfo.processInfo.environment["LAB_TEST"] == "1" {
            print(Int(ProcessInfo.processInfo.systemUptime * 1000),stage)
        }
    }
    @MainActor static var firstKey: ContinuousClock.Instant?
    @MainActor static func measureFirstText(_ canvas: NativeDesktopCanvas, _ image: CGImage) {
        guard let start = firstKey else { return }
        let pixels = NSBitmapImageRep(cgImage: image)
        var ink = 0
        for x in 204..<240 {
            for y in 121..<137 {
                if let color = pixels.colorAt(x:x,y:y)?.usingColorSpace(.deviceRGB),
                   color.redComponent < 0.42 && color.greenComponent < 0.42 {
                    ink += 1
                    break
                }
            }
        }
        if ink >= 4 {
            canvas.displayIfNeeded()
            print("First key to visible text:", ContinuousClock.now - start)
            firstKey = nil
        }
    }
    @MainActor static var expected = Set<Data>()
    @MainActor static func expect(_ jpeg: Data) {
        expected.insert(Data(SHA256.hash(data: jpeg)))
    }
    @MainActor static func main() {
        setbuf(stdout,nil)
        let app=NSApplication.shared
        app.setActivationPolicy(.regular)
        let menu=NSMenu()
        let item=NSMenuItem()
        menu.addItem(item)
        let commands=NSMenu()
        commands.addItem(withTitle:"退出模拟桌面",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        item.submenu=commands
        app.mainMenu=menu
        Task {
            do { try await run(); exit(0) }
            catch { print("Desktop lab failed:",error); exit(1) }
        }
        app.run()
    }

    @MainActor static func run() async throws {
        let env=ProcessInfo.processInfo.environment
        if env["LAB_TEST"] == "1" {
            let surface = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:3840,pixelsHigh:2160,
                bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:surface)
            NSColor.white.setFill()
            NSRect(x:0,y:0,width:3840,height:2160).fill()
            ("SoSoRemote 高清文字 123" as NSString).draw(at:NSPoint(x:60,y:80),
                withAttributes:[.font:NSFont.systemFont(ofSize:16),.foregroundColor:NSColor.black])
            NSGraphicsContext.restoreGraphicsState()
            let jpeg = surface.representation(using:.jpeg,properties:[.compressionFactor:0.95])!
            for quality in NativeQuality.allCases {
                let (image,small) = try await DesktopImageDecoder.decode(jpeg,quality:quality,preview:true)
                guard image.width == quality.maxPixels, small?.width == 600 else { throw LabFailure(reason:"Unexpected decoder limit") }
                if quality == .sharp {
                    let pixels = NSBitmapImageRep(cgImage:image)
                    var dark = 0
                    for y in (image.height-110)..<(image.height-78) {
                        for x in 60..<260 {
                            if let c = pixels.colorAt(x:x,y:y)?.usingColorSpace(.deviceRGB), c.redComponent < 0.4 { dark += 1 }
                        }
                    }
                    guard dark > 100 else { throw LabFailure(reason:"Missing 4K text pixels") }
                    print("4K glyph pixels", dark)
                }
                print("Decoder pixels",image.width,image.height)
            }
        }
        let url=URL(string:"https://remote.sosobase.com")!
        let client=try DirectoryClient(endpoint:url)
        let password=UUID().uuidString
        let name=env["PROBE"]!
        let host=try await client.signIn(email:name,password:password,name:"Lab-Desktop",platform:.mac,register:true,invitation:readLine()!)
        let viewer=try await client.signIn(email:name,password:password,name:"Lab-Viewer",platform:.mac)
        try await client.publishIdentity(session:host)
        try await client.publishIdentity(session:viewer)
        print("Fresh same-account devices, no manual approval")
        let address=host.deviceID.uuidString.lowercased()+".relay.invalid"
        _ = try await client.snapshot(host,heartbeat:true,hostname:address,responds:true)
        let lease=MacPublicationHeartbeat()
        lease.start {
            _ = try? await client.snapshot(host,heartbeat:true,hostname:address,responds:true)
            _ = try? await client.snapshot(viewer,heartbeat:false)
        }
        defer { lease.stop() }
        let vm=try LabVM()
        defer { vm.stop() }
        let listener=Task {
            // Just like the production host, renew the inbox after an empty long poll.
            // A cold simulator may need longer than the first nine-second lease.
            while !Task.isCancelled {
                let grant: DirectoryClient.AcceptedConnection
                do {
                    guard let next=try await client.answerNextTicket(session:host,acceptRelay:{ id in
                        guard id == viewer.deviceID || env["LAB_MOBILE"] != nil else { return false }
                        return (try? await client.allowDesktop(id,session:host)) == true
                    }) else { trace("renewing empty inbox"); continue }
                    grant = next
                } catch where DesktopRecovery.canRetry(error) && !Task.isCancelled {
                    trace("renewing interrupted test inbox")
                    try await Task.sleep(for:.seconds(1))
                    continue
                }
                let stream=try await RelayTrust.shared.open(client,grant:grant,session:host)
                try await vm.serve(stream)
                return
            }
        }
        defer { listener.cancel() }
        if let folder = env["LAB_MOBILE"] {
            let file = URL(fileURLWithPath:folder).appendingPathComponent("lab.json")
            try JSONEncoder().encode([name,password]).write(to:file,options:.atomic)
            defer { try? FileManager.default.removeItem(at:file) }
            for _ in 0..<(env["LAB_UI"] == "1" ? 3450 : 650) {
                if FileManager.default.fileExists(atPath:folder+"/verified") { return }
                try await Task.sleep(for:.milliseconds(100))
            }
            throw LabFailure(reason:"Mobile validation timed out")
        }
        let target=try await client.resolve(host.deviceID,session:viewer)
        DeviceAccount.shared.login = .init(server:url,session:viewer)
        if env["LAB_HEADLESS"] != "1" { NSApp.activate(ignoringOtherApps:true) }
        NativeDesktopWindow.open(.init(deviceID:viewer.deviceID,publication:target),library:InternetCollection())
        guard let canvas=NSApp.windows.compactMap({$0.contentView as? NativeDesktopCanvas}).first,
              let window=canvas.window else { throw LabFailure(reason:"Missing native window") }
        for _ in 0..<400 {
            if canvas.frameImage != nil { break }
            try await Task.sleep(for:.milliseconds(100))
        }
        guard canvas.frameImage != nil else { throw LabFailure(reason:"Missing first frame") }
        if env["LAB_TEST"] == "1" {
            try await test(canvas,window)
            if env["LAB_KEEP_OPEN"] != "1" {
                try await client.blockDesktop(viewer.deviceID,session:host)
                guard try await !client.allowDesktop(viewer.deviceID,session:host) else {
                    throw LabFailure(reason:"Revoked device was readmitted")
                }
                print("PASS: revoked device denied automatic enrollment")
            }
        }
        while window.isVisible || window.isMiniaturized {
            try await Task.sleep(for:.milliseconds(500))
        }
    }

    @MainActor static func test(_ canvas: NativeDesktopCanvas,_ window:NSWindow) async throws {
        try await Task.sleep(for:.seconds(1))
        // An attempted extra character while watching must not appear in the saved document.
        canvas.inputs.setViewing(true)
        canvas.emit(DesktopInput(.keyDown,code:15))
        canvas.emit(DesktopInput(.keyUp,code:15))
        try await Task.sleep(for:.milliseconds(180))
        canvas.inputs.setViewing(false)
        let point=canvas.convert(NSPoint(x:canvas.bounds.width*0.4,y:canvas.bounds.height*0.4),to:nil)
        if ProcessInfo.processInfo.environment["LAB_HEADLESS"] == "1" {
            // Only feed the disposable viewer's input queue. No synthetic system events,
            // and no claim of AppKit window routing coverage in a locked test session.
            print("Headless: isolated viewer queue, no window focus or mouse routing test")
            canvas.emit(DesktopInput(.down,x:0.4,y:0.4))
            canvas.emit(DesktopInput(.up,x:0.4,y:0.4))
        } else {
            if !window.isKeyWindow { NSApp.activate(ignoringOtherApps:true); window.makeKeyAndOrderFront(nil) }
            for _ in 0..<40 where !window.isKeyWindow { try await Task.sleep(for:.milliseconds(100)) }
            guard window.isKeyWindow else {throw LabFailure(reason:"Lab window did not receive focus")}
            for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
                let event=NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                    windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
                window.sendEvent(event)
            }
        }
        let mapping:[Character:UInt16]=["r":15,"e":14,"m":46,"o":31,"t":17," ":49,"a":0,"d":2,"y":16,"s":1,"1":18,"2":19,"3":20]
        var lastKey = ContinuousClock.now
        firstKey = .now
        for char in "remote ready 123s" {
            trace("key")
            if char == "3" { lastKey = .now }
            let flags:NSEvent.ModifierFlags = char == "s" ? .command : []
            for type in [NSEvent.EventType.keyDown,.keyUp] {
                let event=NSEvent.keyEvent(with:type,location:point,modifierFlags:flags,timestamp:ProcessInfo.processInfo.systemUptime,
                    windowNumber:window.windowNumber,context:nil,characters:String(char),charactersIgnoringModifiers:String(char),
                    isARepeat:false,keyCode:mapping[char]!)!
                if type == .keyDown {canvas.keyDown(with:event)} else {canvas.keyUp(with:event)}
            }
            try await Task.sleep(for:.milliseconds(80))
        }
        // Verify returned pixels in the editor's first line, excluding the blinking caret.
        // A successful save by itself does not prove that the window updated.
        var frame: CGImage?
        let start = ContinuousClock.now
        for _ in 0..<1500 {
            try await Task.sleep(for:.milliseconds(20))
            guard let decoded=canvas.frameImage, let jpeg=canvas.lastPayload, expected.contains(Data(SHA256.hash(data:jpeg))) else { continue }
            let pixels=NSBitmapImageRep(cgImage:decoded)
            var columns = 0
            for x in stride(from: 212, to: 400, by: 2) {
                for y in 119..<149 {
                    if let color=pixels.colorAt(x:x,y:y)?.usingColorSpace(.deviceRGB),
                       color.redComponent < 0.42 && color.greenComponent < 0.42 {
                        columns += 1
                        break
                    }
                }
            }
            if columns > 32 {
                canvas.displayIfNeeded()
                print("Last character to confirmed display:", ContinuousClock.now - lastKey)
                frame = decoded
                print("Updated text reached viewer after typing:", ContinuousClock.now - start)
                break
            }
        }
        guard let frame else { throw LabFailure(reason:"No returned text pixels") }
        let image=NSBitmapImageRep(cgImage:frame)
        try image.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:ProcessInfo.processInfo.environment["LAB_RESULT"]!))
        print("Saved returned frame")
        if ProcessInfo.processInfo.environment["LAB_KEEP_OPEN"] != "1" { try await Task.sleep(for:.milliseconds(1400)); window.close() }
    }
}

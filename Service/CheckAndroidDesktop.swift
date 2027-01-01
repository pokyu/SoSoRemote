import Foundation
import CoreGraphics
import CoreText
import CoreVideo

// A loopback-only Mac substitute for the Android client. No display capture,
// input posting, production service, saved account or Keychain is involved.
@main enum Lab {
    static func log(_ line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }
    @MainActor static func expect(_ data: Data) {}
    static func trace(_ stage: String) {
        if stage.hasPrefix("video ") || stage.hasPrefix("compact ") || stage.contains("fallback") {
            log(stage)
        }
    }

    static func main() async throws {
        guard CommandLine.arguments.count == 4, let endpoint = URL(string: CommandLine.arguments[1]),
              endpoint.host == "127.0.0.1", endpoint.scheme == "https", endpoint.port != nil,
              let entry = URL(string: CommandLine.arguments[3]), entry.host == "127.0.0.1",
              entry.scheme == "https", entry.port != nil,
              let invitation = readLine(), let password = readLine(), !password.isEmpty
        else { throw URLError(.badURL) }
        let client = try DirectoryClient(endpoint:endpoint)
        let label = ProcessInfo.processInfo.environment["CHECK_JOIN"]
        let host = try await DirectoryClient(endpoint:entry).signIn(email:"fixture",password:password,
            name:label ?? "Studio Mac",platform:.mac,register:label==nil,invitation:invitation)
        let trust = RelayTrust(storage:InMemorySecretStorage(),reuse:true)
        let key = try await trust.publicKey(service:client.relayEndpoint(),session:host)
        guard try await client.identity(key,for:host.deviceID,session:host)==key else { throw URLError(.userAuthenticationRequired) }
        let name = host.deviceID.uuidString.lowercased()+".relay.invalid"
        _ = try await client.snapshot(host,heartbeat:true,hostname:name,responds:true)
        let heartbeat = Task {
            while !Task.isCancelled {
                try await Task.sleep(for:.seconds(10))
                _ = try await client.snapshot(host,heartbeat:true,hostname:name,responds:true)
            }
        }
        defer { heartbeat.cancel() }
        log("Studio Mac ready")
        while !Task.isCancelled {
            do {
                guard let ticket = try await client.answerNextTicket(session:host,acceptRelay:{ id in
                    do {
                        guard let check = try await trust.verification(client,device:id,session:host) else { return false }
                        if !check.trusted { try await trust.approve(check,client:client,session:host) }
                        return true
                    } catch { return false }
                }) else { continue }
                let channel = try await trust.open(client,grant:ticket,session:host)
                log("Authenticated")
                try await serve(channel)
            } catch {
                log("Session ended")
                try await Task.sleep(for:.milliseconds(150))
            }
        }
    }

    static func serve(_ channel: SecureRelay) async throws {
        let path = DesktopPath(channel)
        defer { path.close() }
        let hello = try await channel.read()
        let preset: NativeQuality
        switch String(decoding:hello,as:UTF8.self) {
        case "SoSoDesktop/1": preset = .balanced
        case "SoSoDesktop/1/saver": preset = .saver
        case "SoSoDesktop/1/sharp": preset = .sharp
        default: throw URLError(.badServerResponse)
        }
        try await channel.write(hello)
        try await path.host()
        log("Desktop \(preset.rawValue) \(await path.isDirect ? "direct" : "relay")")
        let flow = DesktopFlow(preset)
        let display = TestCard()
        let (frames, sink) = AsyncStream<DesktopCapture>.makeStream(bufferingPolicy:.bufferingNewest(1))
        try await withThrowingTaskGroup(of:Void.self) { group in
            group.addTask {
                defer { sink.finish() }
                while !Task.isCancelled {
                    sink.yield(try await display.frame())
                    try await Task.sleep(for:.milliseconds(100))
                }
            }
            group.addTask { try await flow.pump(frames,over:path) }
            group.addTask {
                var first = true
                while !Task.isCancelled {
                    let packet = try await path.read()
                    guard packet.count < 1024 else { throw URLError(.badServerResponse) }
                    var input = try JSONDecoder().decode(DesktopInput.self,from:packet)
                    if first {
                        first = false
                        if ProcessInfo.processInfo.environment["CHECK_JPEG"] == "1" { input.videoCodecs = 0 }
                    }
                    if await flow.consume(input) { continue }
                    await display.accept(input)
                }
            }
            defer { channel.close(); group.cancelAll() }
            try await group.next()
        }
    }
}

private actor TestCard {
    var cursor = CGPoint(x:760,y:270)
    var count = 0
    var text = ""
    var tick = 0
    func accept(_ input: DesktopInput) {
        input.deliver { event in
            switch event.kind {
            case .down, .move, .drag, .up:
                cursor = CGPoint(x:event.x*1280,y:(1-event.y)*720)
                if event.kind == .down { count += 1 }
            case .keyDown:
                if let characters = event.characters {
                    text = String((text + characters).suffix(26))
                    Lab.log("Text units \(characters.utf16.count)")
                    if characters == "你好" { Lab.log("Chinese commit") }
                } else if event.code == 51, !text.isEmpty { text.removeLast() }
            default: break
            }
            Lab.log("Event \(event.kind.rawValue) \(event.code) \(event.count) \(event.flags)")
        }
    }
    func frame() throws -> DesktopCapture {
        var pixel: CVPixelBuffer?
        guard CVPixelBufferCreate(nil,1280,720,kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey:[:] as [String:Int]] as CFDictionary,&pixel)==0,
              let pixel else { throw URLError(.cannotDecodeContentData) }
        CVPixelBufferLockBaseAddress(pixel,[])
        defer { CVPixelBufferUnlockBaseAddress(pixel,[]) }
        guard let ctx = CGContext(data:CVPixelBufferGetBaseAddress(pixel),width:1280,height:720,bitsPerComponent:8,
            bytesPerRow:CVPixelBufferGetBytesPerRow(pixel),space:CGColorSpaceCreateDeviceRGB(),
            bitmapInfo:CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw URLError(.cannotDecodeContentData) }
        let white = CGColor(gray:1,alpha:1)
        let navy = CGColor(red:0.05,green:0.14,blue:0.28,alpha:1)
        let blue = CGColor(red:0.12,green:0.36,blue:0.91,alpha:1)
        func label(_ title:String,_ x:CGFloat,_ y:CGFloat,_ size:CGFloat,_ color:CGColor) {
            let attributes = [kCTFontAttributeName:CTFontCreateWithName("HelveticaNeue-Medium" as CFString,size,nil),
                              kCTForegroundColorAttributeName:color] as CFDictionary
            let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil,title as CFString,attributes))
            ctx.textPosition = CGPoint(x:x,y:y)
            CTLineDraw(line,ctx)
        }
        tick += 1
        ctx.setFillColor(blue)
        ctx.fill(CGRect(x:0,y:0,width:1280,height:720))
        ctx.setFillColor(white)
        ctx.addPath(CGPath(roundedRect:CGRect(x:82,y:76,width:1116,height:570),cornerWidth:32,cornerHeight:32,transform:nil))
        ctx.fillPath()
        label("SoSoRemote     /     Studio Mac",148,548,36,blue)
        label("远程操作测试",148,421,72,navy)
        label("点击次数   \(count)",148,308,50,navy)
        label(text.isEmpty ? "在手机键盘上输入" : text,148,214,42,blue)
        ctx.setFillColor(blue)
        ctx.fill(CGRect(x:148,y:140,width:CGFloat(60+(tick%120)*7),height:9))
        ctx.setFillColor(navy)
        ctx.fillEllipse(in:CGRect(x:cursor.x-12,y:cursor.y-12,width:24,height:24))
        return DesktopCapture(surface:DesktopSurface(pixel))
    }
}

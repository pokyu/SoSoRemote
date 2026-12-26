import AppKit

/// A disposable framebuffer, never a capture of the Mac or an OS input sink.
@main @MainActor struct SharedDesk {
    var lines = ["", "", ""]
    var done = [false, false, false]
    var row = 0
    var pressed = false

    mutating func handle(_ event: RFBTestServer.Event) -> Bool {
        switch event {
        case .pointer(let x, let y, let buttons):
            let down = buttons & 1 != 0
            defer { pressed = down }
            guard down && !pressed, (85..<875).contains(x), (190..<460).contains(y) else { return false }
            row = (y - 190) / 90
            if x < 166 { done[row].toggle() }
        case .key(let code, true):
            switch code {
            case 0xff08, 0xffff: if !lines[row].isEmpty { lines[row].removeLast() }
            case 0xff0d, 0xff09, 0xff54: row = (row + 1) % 3
            case 0xff52: row = (row + 2) % 3
            default:
                let value = code >> 24 == 1 ? code & 0xffffff : code
                guard (code <= 255 || code >> 24 == 1), value >= 32, value != 127,
                      let scalar = UnicodeScalar(value), lines[row].utf8.count < 256 else { return false }
                lines[row].unicodeScalars.append(scalar)
            }
        case .disconnected: pressed = false; return false
        default: return false
        }
        return true
    }

    func image() -> CGImage {
        let ctx = CGContext(data: nil, width: 960, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        func color(_ hex: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                    blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
        func box(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ fill: Int, _ r: CGFloat) {
            color(fill).setFill()
            NSBezierPath(roundedRect: NSRect(x: x,y: 600-y-h,width: w,height: h), xRadius:r,yRadius:r).fill()
        }
        func label(_ text: String, _ x: Int, _ y: Int, _ size: CGFloat, _ ink: Int, _ bold: Bool = false) {
            let font = NSFont.systemFont(ofSize:size, weight:bold ? .semibold : .regular)
            (text as NSString).draw(at:NSPoint(x:CGFloat(x),y:600-CGFloat(y)-font.ascender+font.descender),
                                    withAttributes:[.font:font,.foregroundColor:color(ink)])
        }
        box(0,0,960,600,0x132b46,0)
        box(60,48,840,504,0xffffff,26)
        label("SoSoRemote   /   本机演示",99,76,18,0x27776b,true)
        label("共享清单",97,112,36,0x132b46,true)
        label("已完成  \(done.filter { $0 }.count) / 3",720,124,21,0x27776b,true)
        for i in 0..<3 {
            let y = 190 + i*90
            box(91,y,778,79,i == row ? 0xe5f5f1 : 0xf4f6fa,14)
            box(115,y+23,32,32,done[i] ? 0x107967 : 0xa1b3c7,9)
            if done[i] { label("✓",121,y+24,21,0xffffff,true) }
            else { box(117,y+25,28,28,0xffffff,7) }
            var text = lines[i]
            let font = NSFont.systemFont(ofSize:26)
            while (text as NSString).size(withAttributes:[.font:font]).width > 640 { text.removeFirst() }
            let shown = text.isEmpty ? "点此输入第\(i+1)项" : text
            label(shown + (row == i ? " ▏" : ""),175,y+22,26,text.isEmpty ? 0x66788f : 0x102d46)
        }
        label("点方框勾选   ·   回车换行   ·   两台设备实时同步，请勿输入隐私信息",98,490,19,0x526982)
        return ctx.makeImage()!
    }

    static func main() async throws {
        var desk = SharedDesk()
        let server = RFBTestServer(image: desk.image())
        let port = try await server.start()
        FileHandle.standardOutput.write(Data("\(port)\n".utf8))
        while getppid() != 1 {
            try await Task.sleep(for: .milliseconds(16))
            var dirty = false
            for event in server.drainEvents() { if desk.handle(event) { dirty = true } }
            if dirty { server.setImage(desk.image()) }
        }
    }
}

import AppKit

/// A disposable framebuffer, never a capture of the Mac or an OS input sink.
@main @MainActor struct SharedDesk {
    var lines = Array(repeating: "", count: 5)
    var done = Array(repeating: false, count: 5)
    var row = 0
    var pressed = false

    mutating func handle(_ event: RFBTestServer.Event) -> Bool {
        switch event {
        case .pointer(let x, let y, let buttons):
            let down = buttons & 1 != 0
            defer { pressed = down }
            guard down && !pressed, (42..<598).contains(x), (222..<762).contains(y), (y - 222) % 108 < 94 else { return false }
            row = (y - 222) / 108
            if x < 128 { done[row].toggle() }
        case .key(let code, true):
            switch code {
            case 0xff08, 0xffff: if !lines[row].isEmpty { lines[row].removeLast() }
            case 0xff0d, 0xff09, 0xff54: row = (row + 1) % lines.count
            case 0xff52: row = (row + lines.count - 1) % lines.count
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
        let ctx = CGContext(data: nil, width: 640, height: 960, bitsPerComponent: 8, bytesPerRow: 0,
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
            NSBezierPath(roundedRect: NSRect(x: x,y: 960-y-h,width: w,height: h), xRadius:r,yRadius:r).fill()
        }
        func label(_ text: String, _ x: Int, _ y: Int, _ size: CGFloat, _ ink: Int, _ bold: Bool = false) {
            let font = NSFont.systemFont(ofSize:size, weight:bold ? .semibold : .regular)
            (text as NSString).draw(at:NSPoint(x:CGFloat(x),y:960-CGFloat(y)-font.ascender+font.descender),
                                    withAttributes:[.font:font,.foregroundColor:color(ink)])
        }
        let completed = done.filter { $0 }.count
        box(0,0,640,960,0xf8fafc,0)
        box(0,0,640,191,0x122f44,0)
        label("SoSoRemote",46,32,23,0x78e5c5,true)
        label("本机演示",496,35,21,0xc6dce7)
        label("共享清单",43,79,44,0xffffff,true)
        label("已完成  \(completed) / 5",439,98,24,0xc6dce7,true)
        for i in lines.indices {
            let y = 222 + i*108
            box(44 + 112*i,153,104,7,i < completed ? 0x78e5c5 : 0x37576b,3)
            box(42,y,556,94,i == row ? 0x117966 : 0xdce4eb,18)
            box(44,y+2,552,90,i == row ? 0xe9faf4 : 0xffffff,16)
            box(66,y+26,42,42,done[i] ? 0x107967 : 0xa1b3c7,12)
            if done[i] { label("✓",76,y+27,27,0xffffff,true) }
            else { box(69,y+29,36,36,0xffffff,9) }
            var text = lines[i]
            let font = NSFont.systemFont(ofSize:30)
            while (text as NSString).size(withAttributes:[.font:font]).width > 406 { text.removeFirst() }
            let shown = text.isEmpty ? "点此输入第\(i+1)项" : text
            label(shown + (row == i ? " ▏" : ""),137,y+27,30,text.isEmpty ? 0x687c91 : 0x102d46)
        }
        label("点方框勾选，按回车切换到下一项",45,797,25,0x254860,true)
        label("内容会同步到另一台设备，请勿输入隐私信息。",45,846,22,0x586e81)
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

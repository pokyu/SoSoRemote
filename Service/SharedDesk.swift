import AppKit

/// A disposable framebuffer, never a capture of the Mac or an OS input sink.
@main @MainActor struct SharedDesk {
    var lines = Array(repeating: "", count: 5)
    var done = Array(repeating: false, count: 5)
    var row = 0
    var pressed = false
    // The remote desktop has a single shared insertion point, in grapheme clusters.
    var caret = 0
    private static let font = NSFont.systemFont(ofSize: 30)

    private func width(_ text: Substring) -> CGFloat {
        (String(text) as NSString).size(withAttributes: [.font: Self.font]).width
    }

    private func visibleStart(_ i: Int) -> Int {
        let end = i == row ? caret : lines[i].count
        let prefix = lines[i].prefix(end)
        var start = 0
        while width(prefix.dropFirst(start)) > 404 { start += 1 }
        return start
    }

    private func insertionPoint(_ i: Int, x: Int) -> Int {
        let start = visibleStart(i)
        let text = lines[i].dropFirst(start)
        var previous: CGFloat = 0
        for offset in 0..<text.count {
            let next = width(text.prefix(offset + 1))
            if CGFloat(x - 137) < (previous + next) / 2 { return start + offset }
            previous = next
        }
        return lines[i].count
    }

    mutating func handle(_ event: RFBTestServer.Event) -> Bool {
        switch event {
        case .pointer(let x, let y, let buttons):
            let down = buttons & 1 != 0
            defer { pressed = down }
            guard down && !pressed, (42..<598).contains(x), (222..<762).contains(y), (y - 222) % 108 < 94 else { return false }
            let target = (y - 222) / 108
            if x < 128 {
                done[target].toggle()
            } else {
                caret = insertionPoint(target, x: x)
                row = target
            }
        case .key(let code, true):
            switch code {
            case 0xff08:
                guard caret > 0 else { return false }
                caret -= 1
                lines[row].remove(at: lines[row].index(lines[row].startIndex, offsetBy: caret))
            case 0xffff:
                guard caret < lines[row].count else { return false }
                lines[row].remove(at: lines[row].index(lines[row].startIndex, offsetBy: caret))
            case 0xff51: caret = max(0, caret - 1)
            case 0xff53: caret = min(lines[row].count, caret + 1)
            case 0xff50: caret = 0
            case 0xff57: caret = lines[row].count
            case 0xff0d, 0xff09, 0xff54, 0xff52:
                row = (row + (code == 0xff52 ? lines.count - 1 : 1)) % lines.count
                caret = lines[row].count
            default:
                let value = code >> 24 == 1 ? code & 0xffffff : code
                guard (code <= 255 || code >> 24 == 1), value >= 32, value != 127,
                      let scalar = UnicodeScalar(value),
                      lines[row].utf8.count + scalar.utf8.count <= 256 else { return false }
                let prefix = String(lines[row].prefix(caret)) + String(scalar)
                lines[row] = prefix + lines[row].dropFirst(caret)
                caret = min(prefix.count, lines[row].count)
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
            let start = visibleStart(i)
            let text = lines[i].dropFirst(start)
            ctx.saveGState()
            ctx.clip(to: CGRect(x: 137, y: 960-y-90, width: 431, height: 86))
            if lines[i].isEmpty {
                label("点此输入第\(i+1)项", 145, y+27, 30, 0x687c91)
            } else {
                label(String(text), 137, y+27, 30, 0x102d46)
            }
            if row == i {
                let x = 137 + Int(width(text.prefix(caret - start)).rounded())
                box(x, y+29, 3, 36, 0x107967, 1)
            }
            ctx.restoreGState()
        }
        label("点文字定位光标，按回车切换到下一项",45,797,25,0x254860,true)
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

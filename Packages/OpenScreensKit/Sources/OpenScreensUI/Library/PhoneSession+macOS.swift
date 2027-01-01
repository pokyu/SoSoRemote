#if os(macOS)
import AppKit
import SwiftUI
import OpenScreensCore
import MobileAssist

/// One visible, outgoing invitation per signed-in library. No remote Mac
/// hosting capability, remembered consent or saved screen thumbnails.
@MainActor
final class MacPhoneWindow: NSObject, NSWindowDelegate {
    let session = PhoneAssistance()
    private var window: NSWindow?
    private var landscape: Bool?
    private weak var registry: AccountSessionRegistry?
    private let handle = UUID()

    func request(_ device: AccountDevice, operate: Bool, registry:AccountSessionRegistry) {
        if session.presenting {
            window?.makeKeyAndOrderFront(nil)
            return
        }
        close()
        session.permissions(available:true)
        session.request(device,operate:operate)
        guard session.presenting else { return }
        let panel = NSWindow(contentRect:NSRect(x:0,y:0,width:390,height:464),
                             styleMask:[.titled,.closable,.resizable,.miniaturizable],
                             backing:.buffered,defer:false)
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.tabbingMode = .disallowed
        panel.appearance = NSAppearance(named:.darkAqua)
        panel.title = device.name + " · 手机协助"
        panel.backgroundColor = .black
        panel.contentMinSize = NSSize(width:320,height:320)
        panel.delegate = self
        panel.contentView = NSHostingView(rootView:MacPhoneContent(
            session:session, resize:{ [weak self] size in self?.fit(size) },
            end:{ [weak self] in self?.close() }))
        self.registry = registry
        registry.registerPhone(handle,device:device.id) { [weak self] in self?.close() }
        window = panel
        panel.center()
        panel.makeKeyAndOrderFront(nil)
    }

    private func fit(_ size: CGSize) {
        guard let window, size.width > 0, size.height > 0,
              let screen = window.screen ?? NSScreen.main else { return }
        let wide = size.width > size.height
        guard landscape != wide else { return }
        landscape = wide
        guard !window.styleMask.contains(.fullScreen) else { return }
        let safe = screen.visibleFrame.insetBy(dx:12,dy:12)
        let border = window.frame.height - window.contentLayoutRect.height
        let chrome = MacPhoneContent.chrome + border
        let scale = min((safe.height-chrome)/size.height, min(safe.width,wide ? 880 : 460)/size.width)
        let width = max(320,ceil(size.width*scale))
        let height = max(320+border,ceil(size.height*scale)+chrome)
        let x = min(safe.maxX-width,max(safe.minX,window.frame.midX-width/2))
        let y = min(safe.maxY-height,max(safe.minY,window.frame.midY-height/2))
        window.setFrame(NSRect(x:floor(x),y:floor(y),width:width,height:height),display:true)
    }

    func close() {
        session.end()
        window?.close()
    }
    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        closing.delegate = nil
        registry?.unregister(handle)
        registry = nil
        window = nil
        landscape = nil
        session.end()
    }
}

private struct MacPhoneContent: View {
    let session: PhoneAssistance
    let resize: (CGSize) -> Void
    let end: () -> Void
    static let chrome: CGFloat = 82
    private var dimensions: CGSize {
        guard let image = session.image else { return .zero }
        return CGSize(width:image.pixels.width,height:image.pixels.height)
    }
    private var ready: Bool {
        session.operates && session.image?.allowsInput == true && session.fresh
    }
    private var receiving: Bool {
        if session.operates { return session.fresh }
        // Static Apple broadcasts send a heartbeat every two seconds.
        return session.shown.map { .now - $0 < .seconds(5) } ?? false
    }
    private var mode: String {
        guard session.stage == .viewing else { return "等待确认" }
        guard session.image != nil else { return "正在接收画面" }
        guard receiving else { return "正在刷新画面" }
        if !session.operates { return "仅观看" }
        return ready ? "可操作" : "操作已暂停"
    }
    private var hint: String {
        if session.image == nil { return "仅本次协助有效，双方可随时结束" }
        if !session.operates { return "本次仅观看，鼠标操作不会传给对方" }
        if session.image?.allowsInput == false { return "此页面仅可观看，返回普通应用后可继续操作" }
        if !session.fresh { return "画面更新后可继续操作" }
        return "单击点按，按住并拖动即可滑动"
    }
    private var waiting: some View {
        VStack(spacing:18) {
            Spacer()
            Image(systemName:session.peer?.label == "iPad" ? "ipad" : "iphone")
                .font(.system(size:44,weight:.light)).foregroundStyle(.mint)
            Text(session.peer?.name ?? "手机协助").font(.title2.bold()).lineLimit(2)
            if session.stage == .requesting {
                Text(session.operates ? "已请求操作对方手机" : "已请求查看屏幕").font(.headline)
                Text(session.peer?.isAndroid == true
                     ? "请在手机上确认请求，并按系统提示共享屏幕。"
                     : "请在对方设备上确认请求，在系统面板中选择 SoSoRemote 并开始直播。")
                    .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            } else {
                Text("正在连接，请稍候…").foregroundStyle(.secondary)
            }
            ProgressView().controlSize(.small)
            Spacer()
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal,36)
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(LinearGradient(colors:[Color(red:0.08,green:0.14,blue:0.2),.black],
                                   startPoint:.topLeading,endPoint:.bottomTrailing))
    }

    var body: some View {
        VStack(spacing:0) {
            TimelineView(.periodic(from:.now,by:0.4)) { _ in
                HStack(spacing:8) {
                    Circle().fill(ready ? .mint : receiving ? Color.cyan : Color.orange)
                        .frame(width:7,height:7)
                    Text(mode).fontWeight(.medium).accessibilityIdentifier("phone.mode")
                    if session.image != nil {
                        Text(session.direct ? "公网直连" : "加密中继").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength:4)
                    Button(session.stage == .requesting ? "取消请求" : "结束",action:end)
                        .buttonStyle(.borderedProminent).tint(.red).keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("phone.end")
                }.padding(.horizontal,14).frame(height:46)
            }
            if let image = session.image {
                PhoneSurface(session:session,image:image).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else { waiting }
            TimelineView(.periodic(from:.now,by:0.4)) { _ in
                Text(hint).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                    .padding(.horizontal,8).frame(height:36)
            }
        }
        .background(Color(nsColor:.windowBackgroundColor))
        .preferredColorScheme(.dark)
        .onChange(of:dimensions,initial:true) { resize(dimensions) }
        .onChange(of:session.presenting) { if !session.presenting { end() } }
    }
}

private struct PhoneSurface: NSViewRepresentable {
    let session: PhoneAssistance
    let image: AssistImage

    func makeNSView(context: Context) -> Canvas { Canvas() }
    func updateNSView(_ view: Canvas, context: Context) {
        view.show(image,session:session)
    }

    final class Canvas: NSView {
        override var isFlipped: Bool { true }
        override var isOpaque: Bool { true }
        private weak var session: PhoneAssistance?
        private var image: AssistImage?
        private var pending: PhoneInputFrame?
        private var displayed: PhoneInputFrame?
        private var drawnArea = CGRect.zero
        private var drawnBounds = CGRect.zero
        private var pointer: PhonePointer?
        private var pressed: PhoneInputFrame?
        private var first: CGPoint?
        private var cursor: CGPoint?
        private var area: CGRect {
            guard let picture = image?.pixels else { return .zero }
            return PhonePointer.fit(width:picture.width,height:picture.height,in:bounds)
        }
        private var canPoint: Bool {
            guard let session, let displayed else { return false }
            return NSApp.isActive && window?.isKeyWindow == true && bounds == drawnBounds &&
                session.mayOperate(displayed)
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self,name:NSWindow.didResignKeyNotification,object:nil)
            if let window {
                center.addObserver(self,selector:#selector(cancel),name:NSWindow.didResignKeyNotification,object:window)
            }
            cancel()
        }
        func show(_ frame: AssistImage, session: PhoneAssistance) {
            guard let stamp = session.inputFrame, stamp.sequence == frame.sequence else { return }
            if frame.revision != image?.revision || stamp.session != pending?.session { cancel() }
            pending = stamp
            self.session = session
            image = frame
            setAccessibilityElement(true)
            setAccessibilityRole(.image)
            setAccessibilityIdentifier("phone.screen")
            setAccessibilityLabel(session.operates && frame.allowsInput ? "手机屏幕，可点按或滑动" : "手机屏幕，仅观看")
            needsDisplay = true
        }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.black.setFill()
            bounds.fill()
            guard let image, !area.isEmpty else { return }
            NSImage(cgImage:image.pixels,size:area.size)
                .draw(in:area,from:.zero,operation:.copy,fraction:1,respectFlipped:true,
                      hints:[.interpolation:NSImageInterpolation.high.rawValue])
            displayed = pending
            drawnBounds = bounds
            drawnArea = area
            if let cursor, let first {
                let guide = NSBezierPath()
                guide.move(to:first)
                guide.line(to:cursor)
                guide.lineWidth = 2
                NSColor.systemMint.withAlphaComponent(0.9).setStroke()
                guide.stroke()
                let ring = NSBezierPath(ovalIn:NSRect(x:cursor.x-10,y:cursor.y-10,width:20,height:20))
                ring.lineWidth = 2
                ring.stroke()
            }
        }
        @objc private func cancel() {
            pointer = nil
            pressed = nil
            first = nil
            cursor = nil
            needsDisplay = true
        }
        override func mouseDown(with event: NSEvent) {
            cancel()
            guard canPoint, let displayed, !event.modifierFlags.contains(.control) else { return }
            let point = convert(event.locationInWindow,from:nil)
            guard let start = PhonePointer(at:point,area:drawnArea,viewport:bounds,
                                           revision:displayed.revision,time:event.timestamp) else { return }
            pointer = start
            pressed = displayed
            first = point
            cursor = point
        }
        override func mouseDragged(with event: NSEvent) {
            let point = convert(event.locationInWindow,from:nil)
            guard pointer != nil, canPoint, drawnArea.contains(point) else { cancel(); return }
            cursor = point
            needsDisplay = true
        }
        override func mouseUp(with event: NSEvent) {
            defer { cancel() }
            guard let pointer, canPoint, let displayed, let pressed, pressed.usable(with:displayed),
                  let stroke = pointer.finish(at:convert(event.locationInWindow,from:nil),area:drawnArea,
                                              viewport:bounds,revision:displayed.revision,time:event.timestamp) else { return }
            session?.gesture(.init(x:stroke.from.x,y:stroke.from.y,toX:stroke.to.x,toY:stroke.to.y,ms:stroke.ms,
                                   revision:pressed.revision,frame:pressed.sequence),on:pressed)
        }
    }
}
#endif

#if os(macOS)
import AppKit
import CoreImage
import Metal
import QuartzCore
import SwiftUI
#if !SOSO_DESKTOP_LAB
import OpenScreensCore
#endif

enum DesktopImageDecoder {
    static func decode(_ data: Data, quality: NativeQuality, preview: Bool) async throws -> (CGImage, CGImage?) {
        try await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(data as CFData,nil) else { throw URLError(.cannotDecodeContentData) }
            func thumbnail(_ limit: Int) -> CGImage? {
                CGImageSourceCreateThumbnailAtIndex(source,0,[
                    kCGImageSourceCreateThumbnailFromImageAlways:true,
                    kCGImageSourceShouldCacheImmediately:true,
                    kCGImageSourceThumbnailMaxPixelSize:limit
                ] as CFDictionary)
            }
            guard let image = thumbnail(quality.maxPixels) else { throw URLError(.cannotDecodeContentData) }
            return (image, preview ? thumbnail(600) : nil)
        }.value
    }
}

final class NativeDesktopCanvas: DesktopKeyboardView {
    #if SOSO_DESKTOP_LAB
    var lastPayload: Data?
    #endif
    private let gpu = MTLCreateSystemDefaultDevice()
    private lazy var commands = gpu?.makeCommandQueue()
    private lazy var context = gpu.map { CIContext(mtlDevice:$0,options:[.cacheIntermediates:false]) } ?? CIContext()
    private let videoLayer = CAMetalLayer()
    private var lastSurface: DesktopSurface?
    private var videoSize = CGSize.zero
    var resolution: String {
        if lastSurface != nil { return "\(Int(videoSize.width))×\(Int(videoSize.height))" }
        return frameImage.map { "\($0.width)×\($0.height)" } ?? ""
    }
    var hasFrame: Bool { lastSurface != nil || frameImage != nil }

    func displayVideo(_ surface: DesktopSurface, preview: Bool) -> CGImage? {
        lastSurface = surface
        let image = CIImage(cvPixelBuffer:surface.buffer)
        videoSize = image.extent.size
        if videoLayer.superlayer == nil, let gpu {
            wantsLayer = true
            videoLayer.device = gpu
            videoLayer.pixelFormat = .bgra8Unorm
            videoLayer.framebufferOnly = false
            videoLayer.displaySyncEnabled = true
            videoLayer.isOpaque = true
            layer?.addSublayer(videoLayer)
            needsDisplay = true
        }
        layoutVideo()
        if let command = commands?.makeCommandBuffer(), let drawable = videoLayer.nextDrawable() {
            context.render(image,to:drawable.texture,commandBuffer:command,bounds:image.extent,
                           colorSpace:CGColorSpaceCreateDeviceRGB())
            command.present(drawable)
            command.commit()
            videoLayer.isHidden = false
            #if SOSO_DESKTOP_LAB
            frameImage = context.createCGImage(image,from:image.extent)
            #endif
        } else {
            videoLayer.isHidden = true
            frameImage = context.createCGImage(image,from:image.extent)
        }
        guard preview else { return nil }
        let scale = min(1,600/max(image.extent.width,image.extent.height))
        let small = image.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
        return context.createCGImage(small,from:small.extent)
    }

    func displayJPEG(_ image: CGImage) {
        lastSurface = nil
        videoLayer.isHidden = true
        frameImage = image
    }

    private func layoutVideo() {
        guard lastSurface != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.frame = area
        if videoLayer.drawableSize != videoSize { videoLayer.drawableSize = videoSize }
        CATransaction.commit()
    }
    override func layout() { super.layout(); layoutVideo() }
    var frameImage: CGImage? { didSet { needsDisplay = true } }
    override var textArea: CGRect { area.isEmpty ? bounds : area }
    override var isFlipped: Bool { true }
    private var area: CGRect {
        let size = lastSurface != nil ? videoSize : frameImage.map { CGSize(width:$0.width,height:$0.height) } ?? .zero
        guard size.width > 0, size.height > 0 else { return .zero }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let w = size.width*scale, h = size.height*scale
        return CGRect(x: (bounds.width-w)/2, y: (bounds.height-h)/2, width: w, height: h)
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        bounds.fill()
        if let frameImage, lastSurface == nil || videoLayer.isHidden {
            NSImage(cgImage: frameImage, size: area.size).draw(in: area, from: .zero, operation: .copy,
                                                              fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        }
    }
    private func pointer(_ e: NSEvent, _ kind: DesktopInput.Kind) {
        guard window?.isKeyWindow == true, !area.isEmpty else { return }
        let p = convert(e.locationInWindow, from: nil)
        guard area.contains(p) || kind == .up || kind == .drag else { return }
        let position = CGPoint(x: min(1,max(0,(p.x-area.minX)/area.width)), y: min(1,max(0,(p.y-area.minY)/area.height)))
        if kind == .down { focusText(at: position) }
        emit(.init(kind, x: position.x, y: position.y,
                   code: e.buttonNumber, count: kind == .move ? 1 : e.clickCount, flags: UInt64(e.modifierFlags.rawValue)))
    }
    override func mouseMoved(with e: NSEvent) { pointer(e,.move) }
    override func mouseDown(with e: NSEvent) { pointer(e,.down) }
    override func mouseUp(with e: NSEvent) { pointer(e,.up) }
    override func mouseDragged(with e: NSEvent) { pointer(e,.drag) }
    override func rightMouseDown(with e: NSEvent) { pointer(e,.down) }
    override func rightMouseUp(with e: NSEvent) { pointer(e,.up) }
    override func rightMouseDragged(with e: NSEvent) { pointer(e,.drag) }
    override func scrollWheel(with e: NSEvent) {
        let point = convert(e.locationInWindow,from:nil)
        guard window?.isKeyWindow == true, !area.isEmpty, area.contains(point), inputs.canOperate else { return }
        emit(.init(.move,x:(point.x-area.minX)/area.width,y:(point.y-area.minY)/area.height))
        let scale: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 12
        emit(.init(.scroll, x:e.scrollingDeltaX*scale,y:e.scrollingDeltaY*scale,flags:UInt64(e.modifierFlags.rawValue)))
    }
}

private struct DesktopNotice: View {
    let message: String
    let retry: (() -> Void)?
    let close: () -> Void

    var body: some View {
        VStack(spacing:16) {
            if retry == nil { ProgressView().controlSize(.regular) }
            else { Image(systemName:"display.trianglebadge.exclamationmark").font(.largeTitle) }
            Text(message).font(.headline).multilineTextAlignment(.center).frame(maxWidth:370)
            HStack {
                Button(retry == nil ? "取消" : "返回设备") { close() }
                if let retry { Button("重新连接",action:retry).buttonStyle(.borderedProminent) }
            }
        }
        .foregroundStyle(.white).padding(20).preferredColorScheme(.dark)
    }
}

@MainActor final class NativeDesktopWindow: NSObject, NSWindowDelegate {
    private static var active: [UUID:NativeDesktopWindow] = [:]
    private var canvas = NativeDesktopCanvas()
    private let window = NSWindow(contentRect: NSRect(x:0,y:0,width:1040,height:650),
                                  styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
    private var task: Task<Void,Never>?
    private let id = UUID()
    private let target: DeviceAccount.Destination
    private let library: InternetCollection
    private var channel: NativeDesktop?
    private var notice: NSView?
    private var viewing = false
    private lazy var pauseButton = NSButton(title:"仅观看",target:self,action:#selector(toggleViewing))
    private lazy var pasteButton = NSButton(title:"粘贴本机文字",target:self,action:#selector(pasteLocal))
    private var hostID: UUID { target.publication.id }

    private init(_ target:DeviceAccount.Destination,library:InternetCollection) {
        self.target = target
        self.viewing = target.viewing
        self.library = library
        super.init()
    }
    static func open(_ target: DeviceAccount.Destination, library: InternetCollection) {
        let owner = DeviceAccount.shared
        guard let login = owner.login, login.session.deviceID == target.deviceID, target.relay else { return }
        if let existing = active.values.first(where: { $0.hostID == target.publication.id }) {
            // Bringing a window forward may pause control but must never
            // implicitly grant it again when the user chose view-only.
            if target.viewing && !existing.viewing { existing.setViewing(true) }
            existing.window.makeKeyAndOrderFront(nil)
            return
        }
        let remote = NativeDesktopWindow(target,library:library)
        active[remote.id] = remote
        owner.accountSessions.register(remote.id, host:target.publication.id) { [weak remote] in remote?.window.close() }
        remote.window.isReleasedWhenClosed = false
        remote.window.delegate = remote
        remote.window.acceptsMouseMovedEvents = true
        remote.window.minSize = NSSize(width:550,height:330)
        remote.window.title = target.name
        remote.installControls()
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(remote, selector:#selector(interruptSession(_:)),
                                                              name:name, object:nil)
        }
        remote.window.center()
        remote.start(initial:target.publication)
        remote.window.makeKeyAndOrderFront(nil)
    }

    private func installControls() {
        pauseButton.toolTip = "暂停键盘和鼠标操作，继续接收画面"
        pasteButton.toolTip = "将本机剪贴板中的单行文字输入远端当前光标处"
        let disconnect = NSButton(title:"断开",target:self,action:#selector(disconnect))
        let stack = NSStackView(views:[pauseButton,pasteButton,disconnect])
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top:0,left:8,bottom:0,right:10)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .right
        accessory.view = stack
        stack.setFrameSize(stack.fittingSize)
        window.addTitlebarAccessoryViewController(accessory)
    }
    @objc private func interruptSession(_ notification: Notification) {
        guard task != nil else { return }
        task?.cancel()
        task = nil
        canvas.discardComposition()
        channel?.close()
        channel = nil
        resetCanvas()
        show("桌面已暂停，重新连接后" + (viewing ? "仅观看" : "可继续操作"), failed:true)
        window.subtitle = "已暂停"
    }
    @objc private func disconnect() { window.close() }
    @objc private func toggleViewing() {
        guard canvas.hasFrame else { return }
        setViewing(!viewing)
    }
    private func setViewing(_ value: Bool) {
        viewing = value
        canvas.discardComposition()
        canvas.inputs.setViewing(viewing)
        updateControls()
        window.makeFirstResponder(canvas)
    }
    private func updateControls() {
        pauseButton.title = viewing ? "开始操作" : "仅观看"
        pauseButton.toolTip = viewing ? "允许键盘和鼠标操作" : "暂停键盘和鼠标操作，继续接收画面"
        pauseButton.isEnabled = canvas.hasFrame
        pasteButton.isEnabled = canvas.hasFrame && !viewing
    }
    @objc private func pasteLocal() {
        guard canvas.hasFrame, canvas.inputs.canOperate, window.isKeyWindow else { return }
        do {
            canvas.discardComposition()
            let text = NSPasteboard.general.string(forType:.string) ?? ""
            for packet in try DesktopText.packets(text) { canvas.emit(packet) }
            window.makeFirstResponder(canvas)
        } catch {
            let alert = NSAlert()
            alert.messageText = "无法粘贴文字"
            alert.informativeText = error.localizedDescription
            alert.beginSheetModal(for:window)
        }
    }

    private func resetCanvas() {
        canvas.inputs.finish()
        canvas = NativeDesktopCanvas()
        canvas.inputs.setViewing(viewing)
        window.contentView = canvas
        notice = nil
        library.previews[hostID] = nil
        updateControls()
    }
    private func show(_ message:String, failed:Bool = false) {
        notice?.removeFromSuperview()
        let view = NSHostingView(rootView:DesktopNotice(message:message,
            retry:failed ? { [weak self] in self?.start() } : nil,
            close:{ [weak self] in self?.window.close() }))
        view.translatesAutoresizingMaskIntoConstraints = false
        canvas.addSubview(view)
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo:canvas.centerXAnchor),
            view.centerYAnchor.constraint(equalTo:canvas.centerYAnchor)
        ])
        notice = view
        window.subtitle = failed ? "连接已结束" : message
    }

    private func start(initial:DirectoryClient.Publication? = nil) {
        let owner = DeviceAccount.shared
        guard let login = owner.login, login.session.deviceID == target.deviceID,
              let client = try? DeviceAccount.client(login.server) else { window.close(); return }
        task?.cancel()
        channel?.close()
        resetCanvas()
        show("正在连接 " + target.name + "…")
        task = Task {
            defer { if !Task.isCancelled { task = nil } }
            var previous: DirectoryClient.Publication?
            for attempt in 0...1 {
                do {
                    let publication: DirectoryClient.Publication
                    if attempt == 0, let initial { publication = initial }
                    else { publication = try await client.resolve(hostID,session:login.session) }
                    try Task.checkCancellation()
                    guard owner.login?.session.deviceID == target.deviceID,
                          previous == nil || previous == publication else { throw URLError(.resourceUnavailable) }
                    previous = publication
                    try await run(client,publication:publication,session:login.session)
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    let displayed = canvas.hasFrame
                    resetCanvas()
                    if attempt == 0 && displayed && DesktopRecovery.canRetry(error) {
                        show("网络中断，正在重新连接…")
                        do { try await Task.sleep(for:.seconds(2)) } catch { return }
                        continue
                    }
                    show(DesktopRecovery.reason(error),failed:true)
                    return
                }
            }
        }
    }

    private func run(_ client:DirectoryClient,publication:DirectoryClient.Publication,session:DirectorySession) async throws {
        let quality = library.quality(hostID)
        let connection = try await NativeDesktop.connect(client,host:publication,session:session,quality:quality)
        defer {
            connection.close()
            if channel === connection { channel = nil }
        }
        try Task.checkCancellation()
        channel = connection
        let queue = canvas.inputs
        let sender = Task {
            defer { connection.close() }
            for await item in queue.stream {
                if let input = queue.next(item) { try await connection.send(input) }
            }
        }
        defer { sender.cancel() }
        show("正在接收桌面…")
        let deadline = Task {
            do { try await Task.sleep(for:.seconds(20)) } catch { return }
            connection.close()
        }
        defer { deadline.cancel() }
        var nextPreview = Date.distantPast
        let decoder = DesktopVideoDecoder()
        while !Task.isCancelled {
            let (data,video) = try await connection.nextMedia()
            let refresh = Date.now >= nextPreview
            let first = !canvas.hasFrame
            let preview: CGImage?
            let codec: String
            if video {
                let surface = try await decoder.decode(data)
                try Task.checkCancellation()
                preview = canvas.displayVideo(surface,preview:refresh)
                codec = data.first == 2 ? "HEVC" : "H.264"
            } else {
                let (image, thumb) = try await DesktopImageDecoder.decode(data, quality:quality, preview:refresh)
                try Task.checkCancellation()
                canvas.displayJPEG(image)
                preview = thumb
                codec = "JPEG"
            }
            if first {
                deadline.cancel()
                notice?.removeFromSuperview()
                notice = nil
                queue.activate()
                updateControls()
                window.makeFirstResponder(canvas)
                library.connected(hostID)
            }
            if let preview {
                library.previews[hostID] = preview
                nextPreview = Date.now.addingTimeInterval(2)
            }
            #if SOSO_DESKTOP_LAB
            canvas.lastPayload = data
            Lab.trace("decoded \(codec) \(data.count)")
            if let image = canvas.frameImage { Lab.measureFirstText(canvas, image) }
            #endif
            let route = await connection.usingDirectPath ? "公网直连" : "加密中继"
            try Task.checkCancellation()
            let subtitle = route + " · " + codec + " · " + canvas.resolution
            if window.subtitle != subtitle { window.subtitle = subtitle }
        }
    }
    func windowDidResignKey(_ notification: Notification) {
        canvas.discardComposition()
        canvas.emit(.init(.release))
    }
    func windowWillClose(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        library.previews[hostID] = nil
        task?.cancel()
        channel?.close()
        canvas.inputs.finish()
        DeviceAccount.shared.accountSessions.unregister(id)
        Self.active[id] = nil
    }
}
#endif

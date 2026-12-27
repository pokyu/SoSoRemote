#if os(macOS)
import AppKit
import CoreImage
import Metal
import QuartzCore
import SwiftUI
#if !SOSO_DESKTOP_LAB
import OpenScreensCore

final class NativeHostIndicator: NSObject {
    static let shared = NativeHostIndicator()
    private var item: NSStatusItem?
    func show(_ enabled: Bool) {
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
        guard enabled else { return }
        let indicator = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        indicator.button?.title = "● 远程控制中"
        indicator.button?.toolTip = "点击停止本机远程访问"
        indicator.button?.target = self
        indicator.button?.action = #selector(stop)
        item = indicator
    }
    @objc private func stop() {
        Task { await DeviceAccount.shared.setPublishing(false) }
    }
}

struct NativeAccess: View {
    let account: DeviceAccount
    @State private var screen = CGPreflightScreenCaptureAccess()
    @State private var input = AXIsProcessTrusted()

    var body: some View {
        Section {
            HStack {
                Label("允许远程控制这台 Mac", systemImage: "desktopcomputer")
                Spacer()
                if account.publishing {
                    Button("停止访问", role: .destructive) { Task { await account.setPublishing(false) } }
                } else {
                    Button("启用远程控制") { Task { await account.setPublishing(true) } }
                        .buttonStyle(.borderedProminent).disabled(!screen || !input || account.busy)
                }
            }
            if !screen || !input {
                Text("仅作为控制端时可跳过。若要让其他 Mac 操作本机，请完成以下授权。")
                HStack {
                    Button(screen ? "✓ 屏幕录制" : "授权屏幕录制") {
                        if !CGRequestScreenCaptureAccess() { settings("Privacy_ScreenCapture") }
                    }.disabled(screen)
                    Button(input ? "✓ 辅助功能" : "授权辅助功能") { settings("Privacy_Accessibility") }.disabled(input)
                    Button("重新检查") { check() }
                }
            }
            Toggle("合盖远控（接电并连接外屏时）",isOn:Binding(
                get:{ account.closedDisplay },set:{ account.setClosedDisplay($0) }))
                .disabled(!account.publishing)
            if account.closedDisplay && account.publishing {
                switch account.hostPower.state {
                case .needsPower: Label("已暂停，请连接电源",systemImage:"powerplug")
                case .needsDisplay: Label("已暂停，请连接外接显示器",systemImage:"display")
                case .ready, .connected:
                    Label("已阻止系统空闲休眠",systemImage:"checkmark.circle").foregroundStyle(.green)
                case .off: EmptyView()
                }
                Text("合盖前请接好外接键盘和鼠标，确认合盖后外屏仍能显示桌面。系统睡眠期间无法连接，唤醒后将恢复接收连接。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let id = account.relayController {
                Label("正在接受控制 · " + (account.directory?.devices.first { $0.id == id }?.name ?? "已信任设备"),
                      systemImage: "record.circle.fill").foregroundStyle(.red)
            } else if account.publishing {
                Label("已启用 · 等待同账号设备连接", systemImage: "checkmark.shield.fill").foregroundStyle(.green)
            }
        } footer: {
            Text("启用后，登录同一账号的设备（包括新登录设备）可直接控制本机，无需手动对码。应用重开后会恢复。可在设备菜单中取消信任。")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in check() }
    }
    private func check() {
        screen = CGPreflightScreenCaptureAccess()
        input = AXIsProcessTrusted()
    }
    private func settings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane) {
            NSWorkspace.shared.open(url)
        }
    }
}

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

final class NativeDesktopCanvas: NSView {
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
    let inputs = AsyncStream<DesktopInput>.makeStream(bufferingPolicy: .bufferingOldest(256))
    override var acceptsFirstResponder: Bool { true }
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
    private var pendingMove: DesktopInput?
    private var moveGeneration = 0
    func nextInput(_ event: DesktopInput) -> DesktopInput? {
        guard event.kind == .move else { return event }
        guard event.count == moveGeneration else { return nil }
        defer { pendingMove = nil }
        return pendingMove
    }
    func emit(_ input: DesktopInput) {
        if input.kind == .move {
            if pendingMove != nil { pendingMove = input; return }
            pendingMove = input
            moveGeneration &+= 1
            if case .dropped = inputs.continuation.yield(.init(.move, count:moveGeneration)) { inputs.continuation.finish() }
            return
        } else if pendingMove != nil {
            // Invalidate stale motion before a click or keyboard event.
            pendingMove = nil
        }
        if case .dropped = inputs.continuation.yield(input) { inputs.continuation.finish() }
    }
    private func pointer(_ e: NSEvent, _ kind: DesktopInput.Kind) {
        guard window?.isKeyWindow == true, !area.isEmpty else { return }
        let p = convert(e.locationInWindow, from: nil)
        guard area.contains(p) || kind == .up || kind == .drag else { return }
        emit(.init(kind, x: min(1,max(0,(p.x-area.minX)/area.width)), y: min(1,max(0,(p.y-area.minY)/area.height)),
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
        let scale: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 12
        emit(.init(.scroll, x:e.scrollingDeltaX*scale,y:e.scrollingDeltaY*scale,flags:UInt64(e.modifierFlags.rawValue)))
    }
    override func keyDown(with e: NSEvent) { emit(.init(.keyDown,code:Int(e.keyCode),flags:UInt64(e.modifierFlags.rawValue))) }
    override func keyUp(with e: NSEvent) { emit(.init(.keyUp,code:Int(e.keyCode),flags:UInt64(e.modifierFlags.rawValue))) }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.isKeyWindow == true, event.modifierFlags.contains(.command),
              ![12,13,46,4].contains(event.keyCode) else { return false }
        keyDown(with:event)
        keyUp(with:event)
        return true
    }
}

@MainActor final class NativeDesktopWindow: NSObject, NSWindowDelegate {
    private static var active: [UUID:NativeDesktopWindow] = [:]
    private let canvas = NativeDesktopCanvas()
    private let window = NSWindow(contentRect: NSRect(x:0,y:0,width:1040,height:650),
                                  styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
    private var task: Task<Void,Never>?
    private let id = UUID()
    private var channel: NativeDesktop?
    private var library: InternetCollection?
    private var hostID: UUID?
    static func open(_ target: DeviceAccount.Destination, library: InternetCollection) {
        let owner = DeviceAccount.shared
        guard let login = owner.login, login.session.deviceID == target.deviceID, target.relay,
              let client = try? DeviceAccount.client(login.server) else { return }
        if let existing = active.values.first(where: { $0.hostID == target.publication.id }) {
            existing.window.makeKeyAndOrderFront(nil)
            return
        }
        let remote = NativeDesktopWindow()
        let hostID = target.publication.id
        remote.hostID = hostID
        remote.library = library
        let quality = library.quality(hostID)
        active[remote.id] = remote
        owner.accountSessions.register(remote.id, host: target.publication.id) { [weak remote] in remote?.window.close() }
        remote.window.isReleasedWhenClosed = false
        remote.window.delegate = remote
        remote.window.contentView = remote.canvas
        remote.window.acceptsMouseMovedEvents = true
        remote.window.title = "正在连接 · " + target.name
        remote.window.center()
        remote.window.makeKeyAndOrderFront(nil)
        remote.window.makeFirstResponder(remote.canvas)
        remote.task = Task {
            do {
                let connection = try await NativeDesktop.connect(client,host:target.publication,session:login.session,quality:quality)
                defer { connection.close() }
                try Task.checkCancellation()
                remote.channel = connection
                let queue = remote.canvas.inputs.stream
                let sender = Task {
                    defer { connection.close() }
                    for await event in queue {
                        if let input = remote.canvas.nextInput(event) { try await connection.send(input) }
                    }
                }
                defer { sender.cancel() }
                var nextPreview = Date.distantPast
                let decoder = DesktopVideoDecoder()
                while !Task.isCancelled {
                    let (data,video) = try await connection.nextMedia()
                    let refresh = Date.now >= nextPreview
                    let first = !remote.canvas.hasFrame
                    let preview: CGImage?
                    let codec: String
                    if video {
                        let surface = try await decoder.decode(data)
                        try Task.checkCancellation()
                        preview = remote.canvas.displayVideo(surface,preview:refresh)
                        codec = data.first == 2 ? "HEVC" : "H.264"
                    } else {
                        let (image, thumb) = try await DesktopImageDecoder.decode(data, quality: quality, preview: refresh)
                        try Task.checkCancellation()
                        remote.canvas.displayJPEG(image)
                        preview = thumb
                        codec = "JPEG"
                    }
                    if first { library.connected(hostID) }
                    if let preview {
                        library.previews[hostID] = preview
                        nextPreview = Date.now.addingTimeInterval(2)
                    }
                    #if SOSO_DESKTOP_LAB
                    remote.canvas.lastPayload = data
                    Lab.trace("decoded \(codec) \(data.count)")
                    if let image = remote.canvas.frameImage { Lab.measureFirstText(remote.canvas, image) }
                    #endif
                    let route = await connection.usingDirectPath ? "公网直连" : "加密中继"
                    let title = target.name + " · " + route + " · " + codec + " · " + remote.canvas.resolution
                    if remote.window.title != title { remote.window.title = title }
                }
            } catch {
                if !Task.isCancelled {
                    owner.message = "连接已结束。请确认双方已更新并登录同一账号、被控端已授权远控，且设备未被取消信任。"
                    remote.window.close()
                }
            }
        }
    }
    func windowDidResignKey(_ notification: Notification) { canvas.emit(.init(.release)) }
    func windowWillClose(_ notification: Notification) {
        if let hostID { library?.previews[hostID] = nil }
        task?.cancel()
        channel?.close()
        canvas.inputs.continuation.finish()
        DeviceAccount.shared.accountSessions.unregister(id)
        Self.active[id] = nil
    }
}
#endif

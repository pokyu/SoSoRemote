#if os(iOS)
import UIKit
import GameController
import MetalKit
import CoreImage
import OpenScreensCore

final class TouchDesktop: UIScrollView, UIScrollViewDelegate, UIGestureRecognizerDelegate, UITextViewDelegate, MTKViewDelegate {
    private let screen = MTKView()
    private let keyboard = RemoteKeyboard()
    var hardwareChanged: ((Bool)->Void)?
    private var pointerHeld = false
    private var lastHover = 0.0
    private var image: CIImage?
    private var context: CIContext?
    private var queue: (any MTLCommandQueue)?
    private var input: AsyncStream<DesktopInput>.Continuation?
    private var writer: Task<Void,Never>?
    private var previousSize = CGSize.zero
    private var lastTap = (CGPoint.zero,0.0)
    private var remoteDrag = false

    init() {
        super.init(frame:.zero)
        delegate = self
        maximumZoomScale = 6
        contentInsetAdjustmentBehavior = .never
        screen.device = MTLCreateSystemDefaultDevice()
        if let device = screen.device {
            context = CIContext(mtlDevice:device)
            queue = device.makeCommandQueue()
        }
        screen.framebufferOnly = false
        screen.isPaused = true
        screen.enableSetNeedsDisplay = true
        screen.delegate = self
        addSubview(screen)
        keyboard.emit = { [weak self] in self?.send($0) }
        keyboard.delegate = self
        keyboard.autocorrectionType = .no
        keyboard.autocapitalizationType = .none
        keyboard.smartQuotesType = .no
        keyboard.smartDashesType = .no
        keyboard.text = " "
        keyboard.frame = CGRect(x:0,y:0,width:1,height:1)
        keyboard.alpha = 0.01
        keyboard.isAccessibilityElement = false
        addSubview(keyboard)
        let tap = UITapGestureRecognizer(target:self,action:#selector(click))
        let right = UITapGestureRecognizer(target:self,action:#selector(click))
        right.numberOfTouchesRequired = 2
        let drag = UILongPressGestureRecognizer(target:self,action:#selector(dragMouse))
        drag.minimumPressDuration = 0.35
        let wheel = UIPanGestureRecognizer(target:self,action:#selector(scrollRemote))
        wheel.minimumNumberOfTouches = 2
        wheel.maximumNumberOfTouches = 2
        panGestureRecognizer.maximumNumberOfTouches = 1
        panGestureRecognizer.require(toFail:drag)
        wheel.delegate = self
        let finger = [NSNumber(value:UITouch.TouchType.direct.rawValue)]
        panGestureRecognizer.allowedTouchTypes = finger
        panGestureRecognizer.allowedScrollTypesMask = []
        for gesture in [tap,right,drag,wheel] {
            gesture.allowedTouchTypes = finger
            screen.addGestureRecognizer(gesture)
        }
        let pointer = RemotePointer(target:self,action:#selector(mouse))
        pointer.allowedTouchTypes = [UITouch.TouchType.indirectPointer, .pencil].map { NSNumber(value:$0.rawValue) }
        screen.addGestureRecognizer(pointer)
        screen.addGestureRecognizer(UIHoverGestureRecognizer(target:self,action:#selector(hover)))
        let scroll = UIPanGestureRecognizer(target:self,action:#selector(scrollRemote))
        scroll.allowedTouchTypes = []
        scroll.allowedScrollTypesMask = .all
        screen.addGestureRecognizer(scroll)
        let center = NotificationCenter.default
        for name in [NSNotification.Name.GCKeyboardDidConnect,.GCKeyboardDidDisconnect,.GCMouseDidDisconnect,
                     UIApplication.willResignActiveNotification,UIApplication.didBecomeActiveNotification] {
            center.addObserver(self,selector:#selector(externalChanged(_:)),name:name,object:nil)
        }
    }
    @objc private func externalChanged(_ note:Notification) {
        guard input != nil else { return }
        if note.name == .GCKeyboardDidDisconnect || note.name == .GCMouseDidDisconnect || note.name == UIApplication.willResignActiveNotification {
            keyboard.releaseKeys()
            pointerHeld = false
            remoteDrag = false
        }
        if note.name == .GCKeyboardDidDisconnect {
            keyboard.resignFirstResponder()
            hardwareChanged?(false)
        } else if note.name == .GCKeyboardDidConnect || note.name == UIApplication.didBecomeActiveNotification {
            focusHardware()
        }
    }
    private func focusHardware() {
        let active = GCKeyboard.coalesced != nil
        hardwareChanged?(active)
        if active && !keyboard.isFirstResponder { keyboard.becomeFirstResponder() }
    }
    @objc private func mouse(_ g:RemotePointer) {
        switch g.state {
        case .began:
            focusHardware()
            pointerHeld = true
            pointer(.down,g.point,button:g.button,count:g.clicks)
        case .changed:
            if pointerHeld { pointer(.drag,g.point,button:g.button) }
        default:
            if pointerHeld { pointer(.up,g.point,button:g.button,count:g.clicks) }
            pointerHeld = false
        }
    }
    @objc private func hover(_ g:UIHoverGestureRecognizer) {
        guard !pointerHeld, !remoteDrag, g.state == .changed || g.state == .began else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now-lastHover >= 1.0/60 else { return }
        lastHover = now
        pointer(.move,g.location(in:screen))
    }
    required init?(coder:NSCoder) { nil }
    func start(_ desktop:NativeDesktop) {
        stop()
        let events = AsyncStream<DesktopInput>.makeStream(bufferingPolicy:.bufferingOldest(512))
        input = events.continuation
        focusHardware()
        events.continuation.onTermination = { reason in if case .cancelled = reason { desktop.close() } }
        writer = Task {
            defer { desktop.close() }
            do {
                for await event in events.stream { try await desktop.send(event) }
            } catch { desktop.close() }
        }
    }
    func stop() {
        keyboard.releaseKeys()
        pointerHeld = false
        remoteDrag = false
        input?.finish()
        input = nil
        writer?.cancel()
        writer = nil
        keyboard.resignFirstResponder()
        image = nil
        screen.isHidden = true
    }
    private func send(_ event:DesktopInput) {
        if case .dropped = input?.yield(event) { writer?.cancel(); input?.finish(); input = nil }
    }
    func display(_ frame:CIImage) {
        let resized = image?.extent != frame.extent
        image = frame
        screen.isHidden = false
        #if DEBUG && targetEnvironment(simulator)
        if resized && Bundle.main.bundleIdentifier == "dev.pokyu.sosoremote.mobilelab" {
            Task {
                try? await Task.sleep(for:.seconds(2))
                let p = CGPoint(x:screen.bounds.width*0.4,y:screen.bounds.height*0.4)
                pointer(.down,p)
                pointer(.up,p)
                for c in "remote ready 123" {
                    keyboard.insertText(String(c))
                    try? await Task.sleep(for:.milliseconds(80))
                }
                for (hid,expected) in [(41,53),(58,122),(69,111),(79,124),(80,123),(81,125),(82,126)] {
                    precondition(RemoteKeyboard.macCode(hid,flags:[],composing:false) == expected)
                    precondition(RemoteKeyboard.macCode(hid,flags:[],composing:true) == nil)
                }
                precondition(RemoteKeyboard.macCode(22,flags:[],composing:false) == nil)
                let save = RemoteKeyboard.macCode(22,flags:.command,composing:false)
                precondition(save == 1)
                key(save!,flags:0x100000)
            }
        }
        #endif
        if resized { previousSize = .zero; setNeedsLayout() }
        screen.setNeedsDisplay()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let size = image?.extent.size, size.width > 0, size.height > 0,
              bounds.size != previousSize, bounds.width > 0, bounds.height > 0 else { return }
        previousSize = bounds.size
        zoomScale = 1
        let scale = min(bounds.width/size.width,bounds.height/size.height)
        screen.frame = CGRect(x:0,y:0,width:size.width*scale,height:size.height*scale)
        contentSize = screen.frame.size
        scrollViewDidZoom(self)
    }
    func viewForZooming(in scrollView:UIScrollView) -> UIView? { screen }
    func scrollViewDidZoom(_ scrollView:UIScrollView) {
        contentInset = UIEdgeInsets(top:max(0,(bounds.height-screen.frame.height)/2),
            left:max(0,(bounds.width-screen.frame.width)/2),bottom:0,right:0)
        if let size = image?.extent.size {
            let factor = min(window?.screen.scale ?? 2, size.width/max(1,screen.frame.width))
            screen.drawableSize = CGSize(width:max(1,screen.frame.width*factor),height:max(1,screen.frame.height*factor))
        }
    }
    func mtkView(_ view:MTKView,drawableSizeWillChange size:CGSize) { view.setNeedsDisplay() }
    func draw(in view:MTKView) {
        guard let image, let drawable = view.currentDrawable, let buffer = queue?.makeCommandBuffer(), let context else { return }
        let size = view.drawableSize
        let scaled = image.transformed(by:CGAffineTransform(scaleX:size.width/image.extent.width,y:size.height/image.extent.height))
        context.render(scaled,to:drawable.texture,commandBuffer:buffer,bounds:CGRect(origin:.zero,size:size),colorSpace:CGColorSpaceCreateDeviceRGB())
        buffer.present(drawable)
        buffer.commit()
    }
    private func pointer(_ kind:DesktopInput.Kind,_ point:CGPoint,button:Int = 0,count:Int = 1) {
        send(DesktopInput(kind,x:min(1,max(0,point.x/max(1,screen.bounds.width))),
            y:min(1,max(0,point.y/max(1,screen.bounds.height))),code:button,count:count))
    }
    @objc private func click(_ tap:UITapGestureRecognizer) {
        focusHardware()
        let p = tap.location(in:screen)
        let now = ProcessInfo.processInfo.systemUptime
        let button = tap.numberOfTouchesRequired-1
        let twice = button == 0 && now-lastTap.1 < 0.35 && hypot(p.x-lastTap.0.x,p.y-lastTap.0.y)<16
        lastTap = (p,twice || button != 0 ? 0 : now)
        for action in [DesktopInput.Kind.down,.up] { pointer(action,p,button:button,count:twice ? 2 : 1) }
    }
    @objc private func dragMouse(_ gesture:UILongPressGestureRecognizer) {
        let p = gesture.location(in:screen)
        switch gesture.state {
        case .began: remoteDrag = true; pointer(.down,p)
        case .changed: pointer(.drag,p)
        default: if remoteDrag { pointer(.up,p); remoteDrag = false }
        }
    }
    func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other:UIGestureRecognizer) -> Bool {
        other === pinchGestureRecognizer
    }
    @objc private func scrollRemote(_ gesture:UIPanGestureRecognizer) {
        guard !isZooming else { gesture.setTranslation(.zero,in:self); return }
        let delta = gesture.translation(in:self)
        gesture.setTranslation(.zero,in:self)
        if gesture.allowedScrollTypesMask != [] { pointer(.move,gesture.location(in:screen)) }
        send(DesktopInput(.scroll,x:delta.x*2,y:delta.y*2))
    }
    func toggleKeyboard() {
        if keyboard.isFirstResponder { keyboard.resignFirstResponder() }
        else { keyboard.becomeFirstResponder() }
    }
    func key(_ code:Int,flags:UInt64 = 0) {
        send(DesktopInput(.keyDown,code:code,flags:flags))
        send(DesktopInput(.keyUp,code:code,flags:flags))
    }
    func textViewDidChange(_ view:UITextView) {
        guard view.markedTextRange == nil else { return }
        let text = view.text ?? ""
        view.text = " "
        view.selectedRange = NSRange(location:1,length:0)
        if text.isEmpty { key(51); return }
        type(String(text.dropFirst(text.hasPrefix(" ") ? 1 : 0)))
    }
    private func type(_ text:String) {
        let letters = Array("asdfhgzxcv bqweryt123465=97-80]ou[ip\nlj'k;\\,/nm.\t `")
        for c in text {
            if c != " ",let index = letters.firstIndex(of:c) { key(index) }
            else if c == " " { key(49) }
            else if c.utf16.count <= 20 {
                var event = DesktopInput(.keyDown,code:255)
                event.characters = String(c)
                send(event)
            }
        }
    }
}
#endif

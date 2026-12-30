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
    private var input: DesktopInputQueue?
    private var writer: Task<Void,Never>?
    private var previousSize = CGSize.zero
    private var lastTap = (CGPoint.zero,0.0)
    private var remoteDrag = false
    private var viewing = false
    private var trackpad = false
    private var cursor = CGPoint(x:0.5,y:0.5)
    private var lastDrag = CGPoint.zero
    private let marker = UIView()
    private lazy var motion = UIPanGestureRecognizer(target:self,action:#selector(moveCursor))
    private var relative: Bool { trackpad && !viewing }

    func setViewing(_ value:Bool) {
        guard viewing != value else { return }
        viewing = value
        input?.setViewing(value)
        resetFingers()
        if value { resetKeyboard() }
        else { focusHardware() }
        updateMode()
    }
    func setTrackpad(_ enabled:Bool) {
        guard enabled != trackpad else { return }
        resetFingers()
        send(.init(.release))
        trackpad = enabled
        updateMode()
    }
    private func resetFingers() {
        pointerHeld = false
        remoteDrag = false
        lastTap = (.zero,0)
    }
    private func resetKeyboard() {
        keyboard.releaseKeys()
        keyboard.resignFirstResponder()
        keyboard.text = " "
        keyboard.selectedRange = NSRange(location:1,length:0)
    }
    private func updateMode() {
        motion.isEnabled = relative
        panGestureRecognizer.isEnabled = !relative
        marker.isHidden = !relative
        placeMarker()
    }
    private var cursorPoint: CGPoint {
        CGPoint(x:cursor.x * screen.bounds.width,y:cursor.y * screen.bounds.height)
    }
    private func placeMarker() {
        marker.center = cursorPoint
        marker.transform = CGAffineTransform(scaleX:1/max(1,zoomScale),y:1/max(1,zoomScale))
    }
    private func translateCursor(_ delta:CGPoint) {
        let width = max(1,screen.frame.width), height = max(1,screen.frame.height)
        cursor.x = min(1,max(0,cursor.x + delta.x / width))
        cursor.y = min(1,max(0,cursor.y + delta.y / height))
        placeMarker()
        if zoomScale > 1 {
            let location = screen.convert(cursorPoint,to:self)
            scrollRectToVisible(CGRect(x:location.x-18,y:location.y-18,width:36,height:36),animated:false)
        }
    }
    @objc private func moveCursor(_ gesture:UIPanGestureRecognizer) {
        let delta = gesture.translation(in:self)
        gesture.setTranslation(.zero,in:self)
        guard relative, !isZooming, gesture.state == .changed || gesture.state == .began else { return }
        translateCursor(delta)
        pointer(.move,cursorPoint)
    }

    func toggleZoom() {
        guard image != nil else { return }
        if zoomScale > 1.01 {
            setZoomScale(1,animated:true)
        } else {
            let center = relative ? cursorPoint : CGPoint(x:screen.bounds.midX,y:screen.bounds.midY)
            let size = CGSize(width:bounds.width/2.5,height:bounds.height/2.5)
            zoom(to:CGRect(x:center.x-size.width/2,y:center.y-size.height/2,width:size.width,height:size.height),animated:true)
        }
    }
    func paste(_ text:String) throws {
        guard input?.canOperate == true else { return }
        for packet in try DesktopText.packets(text) { send(packet) }
    }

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
        marker.frame = CGRect(x:0,y:0,width:16,height:16)
        marker.layer.cornerRadius = 8
        marker.layer.borderWidth = 2
        marker.layer.borderColor = UIColor.white.cgColor
        marker.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.55)
        marker.isUserInteractionEnabled = false
        marker.isHidden = true
        screen.addSubview(marker)
        keyboard.emit = { [weak self] in self?.send($0) }
        keyboard.delegate = self
        keyboard.autocorrectionType = .no
        keyboard.textDragInteraction?.isEnabled = false
        keyboard.textDropDelegate = nil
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
        motion.maximumNumberOfTouches = 1
        motion.require(toFail:drag)
        motion.isEnabled = false
        for gesture in [tap,right,drag,wheel,motion] {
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
            resetFingers()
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
        if active && !viewing && image != nil && !keyboard.isFirstResponder { keyboard.becomeFirstResponder() }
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
        let events = DesktopInputQueue()
        input = events
        events.setViewing(viewing)
        updateMode()
        writer = Task {
            defer { desktop.close() }
            do {
                for await item in events.stream {
                    if let event = events.next(item) { try await desktop.send(event) }
                }
            } catch { desktop.close() }
        }
    }
    func stop() {
        resetFingers()
        input?.finish()
        input = nil
        writer?.cancel()
        writer = nil
        image = nil
        screen.isHidden = true
        resetKeyboard()
    }
    private func send(_ event:DesktopInput) {
        input?.emit(event)
    }
    func display(_ frame:CIImage) {
        let first = image == nil
        let resized = image?.extent != frame.extent
        image = frame
        screen.isHidden = false
        if first {
            input?.activate()
            focusHardware()
        }
        #if DEBUG && targetEnvironment(simulator)
        if resized && Bundle.main.bundleIdentifier == "dev.pokyu.sosoremote.mobilelab" {
            Task {
                try? await Task.sleep(for:.seconds(2))
                guard !Task.isCancelled, input != nil else { return }
                setViewing(true)
                key(15)
                setViewing(false)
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
        let oldZoom = previousSize == .zero ? 1 : zoomScale
        previousSize = bounds.size
        zoomScale = 1
        let scale = min(bounds.width/size.width,bounds.height/size.height)
        screen.frame = CGRect(x:0,y:0,width:size.width*scale,height:size.height*scale)
        contentSize = screen.frame.size
        if oldZoom > 1 { zoomScale = oldZoom }
        scrollViewDidZoom(self)
        if relative { placeMarker() }
    }
    func viewForZooming(in scrollView:UIScrollView) -> UIView? { screen }
    func scrollViewDidZoom(_ scrollView:UIScrollView) {
        if relative { placeMarker() }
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
        let p = relative ? cursorPoint : tap.location(in:screen)
        let now = ProcessInfo.processInfo.systemUptime
        let button = tap.numberOfTouchesRequired-1
        let twice = button == 0 && now-lastTap.1 < 0.35 && hypot(p.x-lastTap.0.x,p.y-lastTap.0.y)<16
        lastTap = (p,twice || button != 0 ? 0 : now)
        for action in [DesktopInput.Kind.down,.up] { pointer(action,p,button:button,count:twice ? 2 : 1) }
    }
    @objc private func dragMouse(_ gesture:UILongPressGestureRecognizer) {
        let finger = gesture.location(in:self)
        if relative && remoteDrag && gesture.state == .changed {
            translateCursor(CGPoint(x:finger.x-lastDrag.x,y:finger.y-lastDrag.y))
        }
        lastDrag = finger
        let p = relative ? cursorPoint : gesture.location(in:screen)
        switch gesture.state {
        case .began: remoteDrag = !viewing; pointer(.down,p)
        case .changed: if remoteDrag { pointer(.drag,p) }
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
        if gesture.allowedScrollTypesMask != [] || !relative { pointer(.move,gesture.location(in:screen)) }
        else { pointer(.move,cursorPoint) }
        send(DesktopInput(.scroll,x:delta.x*2,y:delta.y*2))
    }
    func toggleKeyboard() {
        guard !viewing, image != nil else { return }
        if keyboard.isFirstResponder { keyboard.releaseKeys(); keyboard.resignFirstResponder() }
        else { keyboard.becomeFirstResponder() }
    }
    func key(_ code:Int,flags:UInt64 = 0) {
        for event in DesktopInput.tap(code,flags:flags) { send(event) }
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
        for event in DesktopText.committed(text) { send(event) }
    }
}
#endif

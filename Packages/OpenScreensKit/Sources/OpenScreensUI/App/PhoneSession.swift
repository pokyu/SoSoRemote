#if os(iOS)
import MobileAssist
import ReplayKit
import SwiftUI
import UIKit

struct PhoneSession: View {
    let assistance: PhoneAssistance
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if let peer = assistance.peer {
                if assistance.stage == .viewing { viewer(peer) }
                else { confirmation(peer) }
            }
        }
        .interactiveDismissDisabled()
        .presentationBackground(assistance.stage == .viewing ? .black : Color(uiColor:.systemGroupedBackground))
    }
    private func confirmation(_ peer:AssistPeer) -> some View {
        ScrollView {
            VStack(spacing:18) {
                PhoneSymbol(android:peer.isAndroid,symbol:peer.isAndroid ? "rectangle.portrait" :
                              peer.isMac ? "desktopcomputer" : peer.platform == "iPad" ? "ipad" : "iphone",size:78)
                VStack(spacing:6) {
                    Text(peer.displayName).font(.title2.bold()).lineLimit(3).truncationMode(.middle)
                    Text(peer.label+" · "+peer.code).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                }
                VStack(spacing:16) {
                    switch assistance.stage {
                    case .requesting:
                        ProgressView().controlSize(.large)
                        Text("等待对方确认").font(.headline)
                        Text(assistance.operates ? "已请求点按和滑动。对方也可以只允许查看画面。" :
                             "对方确认并开始共享后，你就能看到屏幕。")
                            .foregroundStyle(.secondary)
                    case .incoming:
                        Text("对方想查看你的屏幕").font(.headline)
                        Text("共享期间，对方能看到屏幕和出现的通知。请先关闭敏感页面。对方无法操作这台设备。")
                            .foregroundStyle(.secondary)
                        Button { assistance.prepare() } label: {
                            Text("继续共享").frame(maxWidth:.infinity,minHeight:36)
                        }.buttonStyle(.borderedProminent).accessibilityIdentifier("phone.share")
                    case .preparing:
                        ProgressView("正在准备本次共享")
                    case .picker:
                        Text("开始屏幕直播").font(.headline)
                        Text("点下方直播按钮，在系统面板中选择 SoSoRemote 并开始直播。请在一分钟内完成确认。")
                            .foregroundStyle(.secondary)
                        SystemBroadcastButton().frame(width:58,height:58).background(Color.white,in:Circle())
                            .accessibilityLabel("打开系统屏幕直播")
                    case .sharing:
                        Image(systemName:"record.circle").font(.largeTitle).foregroundStyle(.red)
                        Text("正在共享屏幕 · 仅观看").font(.headline)
                        Text("切换应用后仍会共享。可在这里或系统的直播指示器中随时停止。").foregroundStyle(.secondary)
                    case .idle,.viewing: EmptyView()
                    }
                }.padding(22).frame(maxWidth:.infinity)
                    .background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:24))
                Button(role:.destructive) { assistance.end() } label: {
                    Text(cancelTitle).frame(maxWidth:.infinity,minHeight:38)
                }.buttonStyle(.bordered).accessibilityIdentifier("phone.end")
                Text("本次协助最长 15 分钟。公网直连时，双方可见彼此的公网地址。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center).buttonBorderShape(.roundedRectangle(radius:16))
            .frame(maxWidth:430).padding(.horizontal,22).padding(.vertical,42)
            .frame(maxWidth:.infinity)
        }.scrollBounceBehavior(.basedOnSize)
    }
    private var cancelTitle:String {
        switch assistance.stage {
        case .incoming: "拒绝"
        case .requesting: "取消请求"
        case .sharing: "停止共享"
        default: "取消共享"
        }
    }
    private func viewer(_ peer:AssistPeer) -> some View {
        VStack(spacing:0) {
            HStack(spacing:10) {
                VStack(alignment:.leading,spacing:3) {
                    Text(peer.displayName).font(.headline).lineLimit(1).truncationMode(.middle)
                    TimelineView(.periodic(from:.now,by:0.35)) { _ in
                        let ready = assistance.image?.allowsInput == true && assistance.fresh
                        let mode = !assistance.operates ? "仅观看" : assistance.image == nil ? "等待画面" :
                            ready ? "可操作" : assistance.fresh ? "操作暂停 · 仅观看" : "操作暂停 · 正在刷新"
                        Text(mode + (assistance.direct ? " · 公网直连" : " · 加密中继"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(!assistance.operates ? Color.cyan : ready ? Color.mint : Color.orange)
                            .accessibilityIdentifier("phone.mode")
                    }
                }
                Spacer(minLength:0)
                Button(role:.destructive) { assistance.end() } label: {
                    Text("结束").fontWeight(.semibold).frame(minWidth:44,minHeight:32)
                }.buttonStyle(.bordered).accessibilityIdentifier("phone.end")
            }.padding(.horizontal,16).padding(.vertical,5)
            GeometryReader { geometry in
                ZStack {
                    Color.black
                    if phase == .active {
                        if let image = assistance.image {
                            let size = geometry.size
                            let w = CGFloat(image.pixels.width), h = CGFloat(image.pixels.height)
                            let scale = min(size.width/w,size.height/h)
                            PhoneCanvas(assistance:assistance,image:image)
                                .frame(width:w*scale,height:h*scale)
                                .accessibilityIdentifier("phone.screen")
                        } else {
                            ProgressView("正在接收画面…").tint(.white)
                        }
                    }
                }.frame(width:geometry.size.width,height:geometry.size.height)
            }
            if !assistance.operates {
                Text("由对方在设备上操作").font(.footnote).foregroundStyle(.secondary).padding(12)
            } else if assistance.image?.allowsInput == false {
                Text("请对方打开可操作的全屏应用").font(.footnote).foregroundStyle(.secondary).padding(12)
            }
        }.foregroundStyle(.white).background(Color(red:0.035,green:0.05,blue:0.08))
            .preferredColorScheme(.dark)
    }
}

private struct SystemBroadcastButton: UIViewRepresentable {
    func makeUIView(context:Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame:CGRect(x:0,y:0,width:58,height:58))
        picker.preferredExtension = Bundle.main.bundleIdentifier.map { $0 + ".broadcast" }
        picker.showsMicrophoneButton = false
        picker.overrideUserInterfaceStyle = .light
        return picker
    }
    func updateUIView(_ uiView:RPSystemBroadcastPickerView,context:Context) {}
}

private struct PhoneCanvas: UIViewRepresentable {
    let assistance: PhoneAssistance
    let image: AssistImage
    func makeUIView(context:Context) -> Surface { Surface() }
    func updateUIView(_ view:Surface,context:Context) { view.show(image,assistance:assistance) }

    /// Only the exact aspect-fitted image handles one-finger input. UIKit
    /// cancels active touches on app switches and system interruptions.
    final class Surface: UIView {
        private weak var session: PhoneAssistance?
        private weak var finger: UITouch?
        private var origin = CGPoint.zero
        private var start: TimeInterval = 0
        private var revision: UInt32 = 0
        // SwiftUI can deliver the next frame before the screen is redrawn.
        // Publish the input stamp together with the bitmap in the layer's
        // display callback. A pending window never receives a touch early.
        private nonisolated final class PictureLayer: CALayer {
            var pending: (pixels: CGImage, stamp: PhoneInputFrame)?
            private(set) var displayed: PhoneInputFrame?
            override func display() {
                contents = pending?.pixels
                displayed = pending?.stamp
            }
        }
        override class var layerClass: AnyClass { PictureLayer.self }
        private var picture: PictureLayer { layer as! PictureLayer }
        private var pressed: PhoneInputFrame?
        private let mark = CALayer()
        override var bounds: CGRect { didSet { if oldValue != bounds { cancel() } } }
        override init(frame:CGRect) {
            super.init(frame:frame)
            isMultipleTouchEnabled = true
            isAccessibilityElement = true
            accessibilityTraits = .image
            accessibilityIdentifier = "phone.screen"
            clipsToBounds = true
            layer.contentsGravity = .resize
            mark.bounds = CGRect(x:0,y:0,width:24,height:24)
            mark.cornerRadius = 12
            mark.backgroundColor = UIColor.systemCyan.withAlphaComponent(0.65).cgColor
            mark.opacity = 0
            layer.addSublayer(mark)
        }
        required init?(coder:NSCoder) { nil }

        func show(_ image:AssistImage,assistance:PhoneAssistance) {
            if revision != image.revision || session !== assistance { cancel() }
            session = assistance
            revision = image.revision
            guard let stamp = assistance.inputFrame, stamp.sequence == image.sequence else { return }
            accessibilityLabel = assistance.operates && image.allowsInput ? "对方屏幕，可点按或滑动" : "对方屏幕，仅观看"
            picture.pending = (image.pixels,stamp)
            picture.setNeedsDisplay()
        }
        private func paint(_ point:CGPoint) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            mark.position = point
            mark.opacity = 1
            CATransaction.commit()
        }
        private func cancel() { finger = nil; pressed = nil; mark.opacity = 0 }
        override func touchesBegan(_ touches:Set<UITouch>,with event:UIEvent?) {
            guard finger == nil, let touch = touches.first, event?.allTouches?.count == 1,
                  let displayed = picture.displayed, session?.mayOperate(displayed) == true,
                  bounds.contains(touch.location(in:self)) else { cancel(); return }
            finger = touch
            pressed = displayed
            start = touch.timestamp
            origin = touch.location(in:self)
            paint(origin)
        }
        override func touchesMoved(_ touches:Set<UITouch>,with event:UIEvent?) {
            guard let touch = finger, touches.contains(touch), event?.allTouches?.count == 1,
                  bounds.contains(touch.location(in:self)) else { cancel(); return }
            paint(touch.location(in:self))
        }
        override func touchesCancelled(_ touches:Set<UITouch>,with event:UIEvent?) { cancel() }
        override func touchesEnded(_ touches:Set<UITouch>,with event:UIEvent?) {
            defer { cancel() }
            guard let touch = finger, touches.contains(touch), let session,
                  bounds.width > 0, bounds.height > 0, let pressed, session.mayOperate(pressed) else { return }
            let duration = touch.timestamp-start
            var end = touch.location(in:self)
            guard duration >= 0, duration <= 1.2, bounds.contains(end) else { return }
            let tap = hypot(end.x-origin.x,end.y-origin.y) < 7
            if tap { end = origin }
            session.gesture(.init(x:origin.x/bounds.width,y:origin.y/bounds.height,
                                  toX:end.x/bounds.width,toY:end.y/bounds.height,
                                  ms:tap ? 65 : Int(min(700,max(100,duration*1000))),
                                  revision:pressed.revision,frame:pressed.sequence),on:pressed)
        }
    }
}
#endif

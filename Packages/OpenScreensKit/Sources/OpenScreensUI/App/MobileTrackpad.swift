#if os(iOS)
import SwiftUI
import UIKit

/// This separate pad occupies unused space below a wide screen in portrait.
/// Touching it never sends absolute desktop coordinates.
struct MobileTrackpad: View {
    let canvas: TouchDesktop
    var body: some View {
        VStack(spacing:0) {
            ZStack {
                Canvas { context,size in
                    var path = Path()
                    for y in stride(from:CGFloat(12),to:size.height-5,by:13) {
                        for x in stride(from:CGFloat(12),to:size.width-5,by:13) {
                            path.addEllipse(in:CGRect(x:x,y:y,width:1.5,height:1.5))
                        }
                    }
                    context.fill(path,with:.color(.white.opacity(0.11)))
                }.accessibilityHidden(true)
                VStack(spacing:7) {
                    Image(systemName:"hand.draw").font(.title2)
                    Text("滑动移动指针 · 双指滚动").font(.footnote.weight(.medium))
                        .multilineTextAlignment(.center).lineLimit(2)
                }.foregroundStyle(.white.opacity(0.62)).padding(8).accessibilityHidden(true)
                PadSurface(canvas:canvas)
            }
            Divider().overlay(.white.opacity(0.10))
            HStack(spacing:0) {
                padButton("左键",button:0)
                Divider().overlay(.white.opacity(0.10))
                padButton("右键",button:1)
            }.frame(height:48)
        }
        .frame(maxWidth:740)
        .background(LinearGradient(colors:[Color(white:0.155),Color(white:0.115)],startPoint:.top,endPoint:.bottom))
        .clipShape(RoundedRectangle(cornerRadius:22,style:.continuous))
        .overlay { RoundedRectangle(cornerRadius:22).strokeBorder(.white.opacity(0.12)).allowsHitTesting(false) }
        .padding(.horizontal,14).padding(.vertical,5)
    }

    private func padButton(_ title: String, button: Int) -> some View {
        Button { canvas.padClick(button:button) } label: {
            Text(title).font(.subheadline.weight(.medium))
                .frame(maxWidth:.infinity,maxHeight:.infinity).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(.white.opacity(0.85))
            .accessibilityIdentifier(button == 0 ? "internet.leftClick" : "internet.rightClick")
    }
}

private struct PadSurface: UIViewRepresentable {
    let canvas: TouchDesktop
    func makeUIView(context: Context) -> PadInput { PadInput(target:canvas) }
    func updateUIView(_ view: PadInput, context: Context) { view.target = canvas }
    static func dismantleUIView(_ view: PadInput, coordinator: Void) {
        view.cancelDrag()
        view.target = nil
    }
}

private final class PadInput: UIView {
    weak var target: TouchDesktop?
    private var dragging = false
    private var last = CGPoint.zero
    init(target: TouchDesktop) {
        self.target = target
        super.init(frame:.zero)
        isMultipleTouchEnabled = true
        isAccessibilityElement = true
        accessibilityLabel = "触控板"
        accessibilityIdentifier = "internet.touchpad"
        accessibilityHint = "滑动移动指针，轻点单击，双指轻点右键，双指滑动滚动，长按拖动。"
        accessibilityTraits = .allowsDirectInteraction
        let tap = UITapGestureRecognizer(target:self,action:#selector(click))
        let right = UITapGestureRecognizer(target:self,action:#selector(click))
        right.numberOfTouchesRequired = 2
        let move = UIPanGestureRecognizer(target:self,action:#selector(pan))
        move.maximumNumberOfTouches = 1
        let wheel = UIPanGestureRecognizer(target:self,action:#selector(pan))
        wheel.minimumNumberOfTouches = 2
        wheel.maximumNumberOfTouches = 2
        let drag = UILongPressGestureRecognizer(target:self,action:#selector(longPress))
        drag.minimumPressDuration = 0.35
        move.require(toFail:drag)
        for gesture in [tap,right,move,wheel,drag] {
            gesture.allowedTouchTypes = [NSNumber(value:UITouch.TouchType.direct.rawValue)]
            addGestureRecognizer(gesture)
        }
    }
    required init?(coder:NSCoder) { nil }

    @objc private func click(_ tap: UITapGestureRecognizer) {
        guard !dragging else { return }
        target?.padClick(button:tap.numberOfTouchesRequired - 1)
    }
    @objc private func pan(_ sender: UIPanGestureRecognizer) {
        guard !dragging, sender.state == .began || sender.state == .changed else { return }
        let delta = sender.translation(in:self)
        sender.setTranslation(.zero,in:self)
        if sender.minimumNumberOfTouches == 2 { target?.padScroll(delta) }
        else { target?.padMove(delta) }
    }
    @objc private func longPress(_ recognizer: UILongPressGestureRecognizer) {
        let finger = recognizer.location(in:self)
        switch recognizer.state {
        case .began: dragging = target?.beginPadDrag() == true
        case .changed:
            if dragging { target?.movePadDrag(.init(x:finger.x-last.x,y:finger.y-last.y)) }
        default: cancelDrag()
        }
        last = finger
    }
    func cancelDrag() {
        if dragging { target?.endPadDrag() }
        dragging = false
    }
}
#endif

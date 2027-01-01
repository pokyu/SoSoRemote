import CoreGraphics
import Foundation

@main struct PhonePointerCheck {
    static func main() {
        let box = CGRect(x:0,y:0,width:800,height:600)
        let portrait = PhonePointer.fit(width:720,height:1440,in:box)
        let landscape = PhonePointer.fit(width:1440,height:720,in:box)
        precondition(portrait == CGRect(x:250,y:0,width:300,height:600))
        precondition(landscape == CGRect(x:0,y:100,width:800,height:400))
        precondition(PhonePointer.fit(width:0,height:1,in:box).isEmpty)
        let point = CGPoint(x:325,y:120)
        func press(_ p:CGPoint = point, area:CGRect = portrait) -> PhonePointer? {
            PhonePointer(at:p,area:area,revision:1,time:10)
        }
        precondition(press(.zero) == nil)
        precondition(press(CGPoint(x:400,y:30),area:landscape) == nil)
        precondition(press(CGPoint(x:550,y:20)) == nil)
        precondition(press(CGPoint(x:CGFloat.nan,y:50)) == nil)
        precondition(press(area:.zero) == nil)
        let tap = press()!.finish(at:CGPoint(x:327,y:120),area:portrait,revision:1,time:10.08)!
        precondition(tap.from == CGPoint(x:0.25,y:0.2) && tap.to == tap.from && tap.ms == 65)
        let swipe = press()!.finish(at:CGPoint(x:475,y:510),area:portrait,revision:1,time:10.5)!
        precondition(swipe.from == tap.from && swipe.to == CGPoint(x:0.75,y:0.85) && swipe.ms == 500)
        let drag = press(CGPoint(x:600,y:400),area:landscape)!
        precondition(drag.finish(at:CGPoint(x:200,y:200),area:landscape,revision:1,time:11)?.to == CGPoint(x:0.25,y:0.25))
        precondition(press()!.finish(at:point,area:portrait,revision:2,time:10.4) == nil)
        precondition(press()!.finish(at:point,area:landscape,revision:1,time:10.4) == nil)
        precondition(press()!.finish(at:point,area:portrait.insetBy(dx:5,dy:5),revision:1,time:10.4) == nil)
        precondition(press()!.finish(at:point,area:portrait,revision:1,time:12) == nil)
        precondition(press()!.finish(at:point,area:portrait,revision:1,time:9.5) == nil)
        precondition(press()!.finish(at:.zero,area:portrait,revision:1,time:10.1) == nil)
        precondition(PhonePointer(at:point,area:portrait,revision:1 << 30,time:10) == nil)
        // The encoder may round to a different width without rotating.
        let first = PhonePointer.fit(width:296,height:640,in:box)
        let next = PhonePointer.fit(width:351,height:760,in:box)
        let holding = PhonePointer(at:point,area:first,viewport:box,revision:7,time:1)!
        let end = CGPoint(x:next.midX,y:next.midY)
        let midpoint = holding.finish(at:end,area:next,viewport:box,revision:7,time:1.5)!.to
        precondition(hypot(midpoint.x-0.5,midpoint.y-0.5) < 0.000001)
        precondition(holding.finish(at:end,area:next,viewport:box.offsetBy(dx:1,dy:0),revision:7,time:1.5) == nil)
        precondition(holding.finish(at:end,area:landscape,viewport:box,revision:7,time:1.5) == nil)

        let link = UUID()
        let t = ContinuousClock.now
        let drawn = PhoneInputFrame(session:link,revision:7,sequence:5,received:t)
        func latest(_ revision:UInt32 = 7, _ sequence:UInt64 = 6, _ id:UUID? = nil) -> PhoneInputFrame {
            .init(session:id ?? link,revision:revision,sequence:sequence,received:t + .milliseconds(90))
        }
        let near = t + .milliseconds(100)
        precondition(drawn.usable(with:latest(),at:near))
        precondition(drawn.usable(with:drawn,at:near))
        precondition(!drawn.usable(with:latest(8),at:near))
        precondition(!drawn.usable(with:latest(7,6,UUID()),at:near))
        precondition(!drawn.usable(with:latest(7,4),at:near))
        precondition(!drawn.usable(with:latest(7 | (1 << 30)),at:near))
        precondition(!drawn.usable(with:latest(),at:t + .milliseconds(1800)))
        precondition(!drawn.usable(with:latest(),at:t - .milliseconds(15)))
        // A new decode during a long drag cannot extend the age of the
        // picture the user actually pressed on, even with the same revision.
        let released = PhoneInputFrame(session:link,revision:7,sequence:14,received:t + .milliseconds(1920))
        precondition(released.usable(with:released,at:t + .seconds(2)))
        precondition(!drawn.usable(with:released,at:t + .seconds(2)))
        let paused = latest(7 | (1 << 30))
        precondition(!paused.usable(with:paused,at:near))
        print("PASS: Mac phone clicks, drags, scaling, letterboxing, resize and orientation")
        print("PASS: rendered frame during repaint, session, revocation, stale and view-only boundaries")
    }
}

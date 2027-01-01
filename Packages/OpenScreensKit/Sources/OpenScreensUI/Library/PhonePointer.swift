#if os(macOS)
import CoreGraphics
import Foundation

/// Top-left coordinates, measured in the actual image in a flipped NSView.
/// One mouse drag becomes one approved phone gesture, never a stream of taps.
struct PhonePointer {
    struct Stroke {
        let from, to: CGPoint
        let ms: Int
    }
    private let start: CGPoint
    private let area: CGRect
    private let viewport: CGRect
    private let revision: UInt32
    private let time: TimeInterval

    static func fit(width:Int, height:Int, in bounds:CGRect) -> CGRect {
        guard width > 0, height > 0, !bounds.isEmpty else { return .zero }
        let scale = min(bounds.width/CGFloat(width),bounds.height/CGFloat(height))
        let w = CGFloat(width)*scale, h = CGFloat(height)*scale
        return CGRect(x:bounds.midX-w/2,y:bounds.midY-h/2,width:w,height:h)
    }

    init?(at point:CGPoint, area:CGRect, viewport:CGRect? = nil, revision:UInt32, time:TimeInterval) {
        guard !area.isEmpty, area.contains(point), revision > 0, revision & (1 << 30) == 0 else { return nil }
        start = point
        self.area = area
        self.viewport = viewport ?? area
        self.revision = revision
        self.time = time
    }

    func finish(at point:CGPoint, area:CGRect, viewport:CGRect? = nil, revision:UInt32, time:TimeInterval) -> Stroke? {
        let duration = time-self.time
        // Rounding the encoder's short edge can move the fitted image by
        // a fraction of a point. Actual window changes still cancel the drag.
        let tolerance = max(self.viewport.width,self.viewport.height) / 200
        guard revision == self.revision, (viewport ?? area) == self.viewport,
              abs(area.width-self.area.width) <= tolerance, abs(area.height-self.area.height) <= tolerance,
              area.contains(point), (0...1.2).contains(duration) else { return nil }
        func unit(_ p: CGPoint, in rect:CGRect) -> CGPoint {
            CGPoint(x:(p.x-rect.minX)/rect.width,y:(p.y-rect.minY)/rect.height)
        }
        let click = hypot(point.x-start.x,point.y-start.y) < 4
        let from = unit(start,in:self.area)
        return Stroke(from:from,to:click ? from : unit(point,in:area),
                      ms:click ? 65 : Int(min(700,max(100,duration*1000))))
    }
}
#endif

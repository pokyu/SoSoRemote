#if os(iOS) || SOSO_MOBILE_CHECK
import Foundation
import CoreGraphics

/// All coordinates here are in points. The wire cursor is normalized against the
/// visible image itself. A touch in the unused margins must never click a corner.
enum MobileViewport {
    static func fit(_ source: CGSize, inside view: CGSize) -> CGSize {
        guard source.width > 0, source.height > 0, view.width > 0, view.height > 0 else { return .zero }
        let scale = min(view.width/source.width, view.height/source.height)
        return CGSize(width:source.width*scale, height:source.height*scale)
    }

    static func center(offset: CGPoint, content: CGSize, view: CGSize) -> CGPoint {
        CGPoint(x:normalizedCenter(offset.x,content.width,view.width),
                y:normalizedCenter(offset.y,content.height,view.height))
    }
    private static func normalizedCenter(_ offset: CGFloat, _ content: CGFloat, _ visible: CGFloat) -> CGFloat {
        guard content > visible, visible > 0 else { return 0.5 }
        return min(1,max(0,(offset+visible/2)/content))
    }

    static func offset(center: CGPoint, content: CGSize, view: CGSize) -> CGPoint {
        CGPoint(x:origin(center.x,content.width,view.width), y:origin(center.y,content.height,view.height))
    }
    private static func origin(_ center: CGFloat, _ content: CGFloat, _ visible: CGFloat) -> CGFloat {
        if content <= visible { return (content-visible)/2 }
        return min(content-visible,max(0,center*content-visible/2))
    }

    static func normalized(_ point: CGPoint, in size: CGSize) -> CGPoint? {
        guard size.width > 0, size.height > 0, point.x >= 0, point.x <= size.width,
              point.y >= 0, point.y <= size.height else { return nil }
        return CGPoint(x:point.x/size.width,y:point.y/size.height)
    }

    /// Reserve only room that would have been letterboxed. Never make the
    /// fitted desktop smaller to accommodate a trackpad.
    static func padHeight(in available: CGSize, aspect: CGFloat) -> CGFloat {
        guard aspect > 0, available.width > 0, available.height > 0 else { return 0 }
        let extra = available.height - available.width / aspect - 16
        return extra >= 168 ? min(330,floor(extra)) : 0
    }
}
#endif

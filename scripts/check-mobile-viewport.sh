#!/bin/bash
# Table and boundary tests for viewport fitting and changes in the deck height.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat > "$work/Tests.swift" <<'SWIFT'
import Foundation
import CoreGraphics

@main enum GeometryTests {
    static func main() {
        let landscape = CGSize(width:1920,height:1080)
        let phone = CGSize(width:390,height:740)
        let pad = CGSize(width:820,height:1070)
        let anchor = CGPoint(x:0.61,y:0.45)
        for frame in [landscape, CGSize(width:1040,height:650), CGSize(width:900,height:1440)] {
            for view in [phone,pad,CGSize(width:765,height:360),CGSize(width:412,height:270),CGSize(width:1160,height:760)] {
                let size = MobileViewport.fit(frame, inside:view)
                precondition(size.width <= view.width + 0.001 && size.height <= view.height + 0.001)
                precondition(abs(size.width/size.height - frame.width/frame.height) < 0.0001)
                for factor:CGFloat in [1,1.3,2.5,6] {
                    let content = CGSize(width:size.width*factor,height:size.height*factor)
                    for location in [anchor,CGPoint.zero,CGPoint(x:1,y:1)] {
                        let offset = MobileViewport.offset(center:location, content:content, view:view)
                        let center = MobileViewport.center(offset:offset,content:content,view:view)
                        precondition((0...1).contains(center.x) && (0...1).contains(center.y))
                        if content.width < view.width { precondition(abs(center.x-0.5) < 0.001) }
                        if content.height < view.height { precondition(abs(center.y-0.5) < 0.001) }
                        if content.width >= view.width*1.5 && location == anchor { precondition(abs(center.x-anchor.x) < 0.001) }
                        if content.height >= view.height*1.5 && location == anchor { precondition(abs(center.y-anchor.y) < 0.001) }
                    }
                }
            }
        }
        precondition(MobileViewport.padHeight(in:phone, aspect:1.6) > 200)
        precondition(MobileViewport.padHeight(in:pad,aspect:1.6) > 160)
        precondition(MobileViewport.padHeight(in:.init(width:744,height:325),aspect:1.6) == 0)
        precondition(MobileViewport.padHeight(in:phone,aspect:0.55) == 0)
        precondition(MobileViewport.padHeight(in:.zero,aspect:0) == 0)
        precondition(MobileViewport.fit(.zero, inside:phone) == .zero)
        precondition(MobileViewport.normalized(.init(x:-2,y:100),in:phone) == nil)
        precondition(MobileViewport.normalized(.init(x:195,y:370),in:phone) == CGPoint(x:0.5,y:0.5))
        precondition(MobileViewport.normalized(.zero,in:.zero) == nil)
        print("PASS: 180 fit, anchor and boundary combinations; trackpad space and direct touch margins")
    }
}
SWIFT
xcrun swiftc -swift-version 6 -D SOSO_MOBILE_CHECK Packages/OpenScreensKit/Sources/OpenScreensUI/App/MobileViewport.swift "$work/Tests.swift" -o "$work/check"
"$work/check"

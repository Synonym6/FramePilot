import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main
struct MonitorGeometryTests {
    static func main() {
        var tests = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) {
            tests += 1
            if !value() { fatalError("geometry check failed: \(message)") }
        }
        func close(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.00001 }

        // Includes iPhone 13 logical portrait and landscape, plus shorter
        // safe-area-style viewports; these are geometry checks, not rendered UI.
        let sizes = [CGSize(width:393,height:852), CGSize(width:852,height:393),
                     CGSize(width:390,height:844), CGSize(width:844,height:390),
                     CGSize(width:390,height:763), CGSize(width:750,height:369),
                     CGSize(width:320,height:568), CGSize(width:1024,height:768)]
        let inputs = [CGSize(width:1024,height:576), CGSize(width:576,height:1024), CGSize(width:640,height:480)]
        for viewport in sizes {
            for source in inputs {
                for squeeze in [1.0,1.33,1.5,2.0] {
                    for zoom in [CGFloat(1),CGFloat(1.5),CGFloat(2),CGFloat(4)] {
                        let map = MonitorGeometry(source: source, viewport: viewport, desqueeze: squeeze, zoom: zoom)
                        check(map.fitSize.width <= viewport.width + 0.00001, "width inside safe viewport")
                        check(map.fitSize.height <= viewport.height + 0.00001, "height inside safe viewport")
                        check(close(map.fitSize.width/map.fitSize.height, source.width/source.height*squeeze), "aspect/desqueeze")
                        guard let center = map.normalizedPoint(CGPoint(x:viewport.width/2,y:viewport.height/2)) else {fatalError("center")}
                        check(close(center.x,0.5) && close(center.y,0.5), "pinch centered mapping")
                        check(map.normalizedPoint(CGPoint(x: -1,y:0)) == nil, "outside viewport")
                    }
                }
            }
        }
        let portrait = MonitorGeometry(source: CGSize(width:1024,height:576), viewport:CGSize(width:393,height:852))
        check(portrait.normalizedPoint(CGPoint(x:196.5,y:10)) == nil, "letterbox rejects focus")
        let land = MonitorGeometry(source:CGSize(width:640,height:480),viewport:CGSize(width:852,height:393))
        check(land.normalizedPoint(CGPoint(x:10,y:196)) == nil, "pillarbox rejects focus")
        let bad = MonitorGeometry(source: CGSize(width:0,height:0),viewport: CGSize(width:CGFloat.nan,height:-1),desqueeze:Double.nan,zoom:CGFloat.infinity)
        check(bad.fitSize.width.isFinite && bad.fitSize.height.isFinite && bad.fitSize.width > 0 && bad.fitSize.height > 0, "malformed geometry handled")
        check(bad.normalizedPoint(CGPoint(x:CGFloat.nan,y:0)) == nil, "malformed touch rejected")
        print("PASS: \(tests) viewport geometry assertions")
    }
}

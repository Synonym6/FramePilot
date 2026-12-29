import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Shared viewport math for true aspect-fit, anamorphic presentation,
/// pinch zoom and reverse mapping of tap coordinates to camera space.
/// Foundation geometry is intentionally independent of SwiftUI/UIKit so
/// the layout contract can be tested on a non-iOS build host.
struct MonitorGeometry {
    let viewport: CGSize
    let fitSize: CGSize
    let zoom: CGFloat
    let imageRect: CGRect

    init(source: CGSize, viewport: CGSize, desqueeze: Double = 1, zoom: CGFloat = 1) {
        func sane(_ value: CGFloat) -> CGFloat { value.isFinite && value > 0 ? value : 1 }
        let v = CGSize(width: sane(viewport.width), height: sane(viewport.height))
        let factor = desqueeze.isFinite ? CGFloat(min(2, max(1, desqueeze))) : 1
        let ratio = min(10_000, max(0.0001, sane(source.width) / sane(source.height) * factor))
        let z = zoom.isFinite ? min(4, max(1, zoom)) : 1
        let w = min(v.width, v.height * ratio)
        let h = w / ratio
        let zw = w * z
        let zh = h * z

        self.viewport = v
        self.fitSize = CGSize(width: w, height: h)
        self.zoom = z
        let x: CGFloat = (v.width - zw) / 2
        let y: CGFloat = (v.height - zh) / 2
        self.imageRect = CGRect(x: x, y: y, width: zw, height: zh)
    }

    /// Top-left origin, normalized [0,1] coordinates; black bars and points
    /// outside the visible viewport are not camera positions.
    func normalizedPoint(_ point: CGPoint) -> CGPoint? {
        guard point.x.isFinite, point.y.isFinite,
              point.x >= 0, point.x <= viewport.width,
              point.y >= 0, point.y <= viewport.height else { return nil }
        let x = (point.x - imageRect.minX) / imageRect.width
        let y = (point.y - imageRect.minY) / imageRect.height
        guard x >= 0, x <= 1, y >= 0, y <= 1 else { return nil }
        return CGPoint(x: x, y: y)
    }
}

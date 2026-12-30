import Foundation
import CoreGraphics

/// The shared sRGB rasterization step used by both the direct source and
/// Core Image sample paths. The original preview is not resized here.
enum MonitorSampleRaster {
    static func rgba(_ image: CGImage, width: Int, height: Int,
                     colorSpace: CGColorSpace, resampling: Bool) throws -> RGBFrame {
        guard width > 0, height > 0, width <= 8192, height <= 8192,
              width * height <= 16_777_216 else {
            throw MonitorMathError.malformed("Некорректный размер RGB-буфера.")
        }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let success = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                    CGBitmapInfo.byteOrder32Big.rawValue
            ) else { return false }
            if resampling { context.interpolationQuality = .medium }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard success else { throw MonitorMathError.malformed("Ошибка RGB-буфера.") }
        return try RGBFrame(width: width, height: height, rgba: pixels)
    }
}

import Foundation
import CoreGraphics
import CoreImage

@main
struct MonitorSampleRasterTests {
    static func main() throws {
        let color = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CIContext(options: [
            .workingColorSpace: color, .outputColorSpace: color,
            .useSoftwareRenderer: true
        ])
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ why: String) {
            precondition(condition(), why); checks += 1
        }
        func fixture(width: Int, height: Int, pixel: (Int, Int) -> [UInt8]) -> CGImage {
            var bytes = [UInt8]()
            for y in 0..<height { for x in 0..<width { bytes += pixel(x,y) } }
            let provider = CGDataProvider(data: Data(bytes) as CFData)!
            return CGImage(width: width, height: height, bitsPerComponent: 8,
                           bitsPerPixel: 32, bytesPerRow: width * 4, space: color,
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue |
                                                   CGBitmapInfo.byteOrder32Big.rawValue),
                           provider: provider, decode: nil, shouldInterpolate: true,
                           intent: .defaultIntent)!
        }
        func reference(_ input: CGImage, width: Int, height: Int) throws -> RGBFrame {
            let ci = CIImage(cgImage: input).transformed(by: CGAffineTransform(
                scaleX: CGFloat(width)/CGFloat(input.width), y: CGFloat(height)/CGFloat(input.height)
            ))
            guard let converted = context.createCGImage(ci, from: CGRect(x:0,y:0,width:width,height:height),
                                                         format: .RGBA8, colorSpace: color) else {
                throw MonitorMathError.malformed("CI reference could not render.")
            }
            return try MonitorSampleRaster.rgba(converted, width:width,height:height,colorSpace:color,resampling:false)
        }
        let swatches: [[UInt8]] = [[255,0,0,255],[0,255,0,255],[0,0,255,255],[128,64,32,255],[128,0,0,128],[0,0,0,0]]
        for pixel in swatches {
            let source = fixture(width: 8,height:4) { _,_ in pixel }
            let direct = try MonitorSampleRaster.rgba(source,width:4,height:2,colorSpace:color,resampling:true)
            let ci = try reference(source,width:4,height:2)
            check(direct.width==4 && direct.height==2, "sample dimensions")
            check(zip(direct.rgba,ci.rgba).allSatisfy{abs(Int($0.0)-Int($0.1))<=3}, "uniform direct/CI sRGB parity")
            check(zip(direct.rgba,Array(repeating: pixel,count:8).flatMap{$0}).allSatisfy{abs(Int($0.0)-Int($0.1))<=2}, "uniform premultiplied RGBA")
        }
        let quadrant = fixture(width:8,height:8) { x,y in
            if y<4 {return x<4 ? [255,0,0,255] : [0,255,0,255]}
            return x<4 ? [0,0,255,255] : [255,255,255,255]
        }
        let direct = try MonitorSampleRaster.rgba(quadrant,width:8,height:8,colorSpace:color,resampling:true)
        let ci = try reference(quadrant,width:8,height:8)
        check(zip(direct.rgba,ci.rgba).allSatisfy{abs(Int($0.0)-Int($0.1))<=3}, "orientation and channels unchanged from prior CI path")
        print("PASS \(checks) native sample raster sRGB/alpha/orientation assertions")
    }
}

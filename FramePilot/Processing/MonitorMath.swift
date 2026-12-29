import Foundation

enum ScopeKind: String, CaseIterable, Identifiable, Codable {
    case off, histogram, waveform, rgbParade, vectorscope
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: return "Выкл."
        case .histogram: return "Histogram"
        case .waveform: return "Waveform"
        case .rgbParade: return "RGB Parade"
        case .vectorscope: return "Vectorscope"
        }
    }
}

struct MonitorSettings: Equatable, Codable {
    var zebra = false
    var zebraLow: Double = 90
    var zebraHigh: Double = 100
    var falseColor = false
    var peaking = false
    var peakingThreshold: Double = 0.075
    var scope: ScopeKind = .off
    var lutEnabled = false
    var lutIntensity: Double = 1
    var scopesPostLUT = false
    var chromaKey = false
    var chromaThreshold: Double = 0.20
}

// Foundation-only validation, shared with the portable clip-persistence tests.
// Saved preference names are never interpreted as an arbitrary filesystem path.
enum MonitorClipPersistence {
    static func resolve(_ filename:String,in directory:URL)->URL? {
        guard directory.isFileURL,filename.utf8.count<=128,
              filename.hasPrefix("FramePilot-"),filename.hasSuffix(".mp4"),
              filename==(filename as NSString).lastPathComponent,
              !filename.contains("/"),!filename.contains("\\"),
              !filename.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains)
        else{return nil}
        let url=directory.appendingPathComponent(filename,isDirectory:false)
        guard let values=try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]),
              values.isRegularFile==true,values.isSymbolicLink != true
        else{return nil}
        return url
    }
}

enum MonitorMathError: LocalizedError {
    case malformed(String)
    var errorDescription: String? {
        switch self { case .malformed(let s): return s }
    }
}

struct CubeLUT: Equatable {
    let title: String
    let size: Int
    let domainMin: [Float]
    let domainMax: [Float]
    // Standard .cube order: R changes fastest, then G, then B.
    let rgba: [Float]

    static func parse(_ text: String, name: String = "LUT") throws -> CubeLUT {
        guard text.utf8.count <= 20_000_000 else { throw MonitorMathError.malformed("Файл LUT слишком большой.") }
        var title = name, size: Int? = nil
        var domainMin: [Float] = [0,0,0], domainMax: [Float] = [1,1,1]
        var values: [Float] = []
        var sawMin = false, sawMax = false, sawRange=false
        let whitespace = CharacterSet.whitespacesAndNewlines
        func triple(_ parts: ArraySlice<Substring>) throws -> [Float] {
            let v = parts.compactMap { Float($0) }
            guard v.count == 3, parts.count == 3, v.allSatisfy({ $0.isFinite }) else {
                throw MonitorMathError.malformed("Некорректное RGB-значение в LUT.")
            }
            return v
        }
        for (lineIndex, raw) in text.split(whereSeparator: \.isNewline).enumerated() {
            let line = String(raw).trimmingCharacters(in: whitespace.union(CharacterSet(charactersIn:"\u{FEFF}")))
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("TITLE") {
                guard values.isEmpty else { throw MonitorMathError.malformed("TITLE после таблицы LUT.") }
                let rest = String(line.dropFirst(5)).trimmingCharacters(in: whitespace)
                if !rest.isEmpty { title = rest.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
                continue
            }
            let content = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: true).first ?? ""
            let p = content.split(whereSeparator: \.isWhitespace)
            guard let first = p.first else { continue }
            switch first {
            case "LUT_3D_SIZE":
                guard size == nil, values.isEmpty, p.count == 2, let n = Int(p[1]), (2...65).contains(n) else {
                    throw MonitorMathError.malformed("Поддерживаются 3D LUT от 2 до 65 точек.")
                }
                size = n
            case "LUT_1D_SIZE", "LUT_1D_INPUT_RANGE":
                throw MonitorMathError.malformed("Используй обычный 3D .cube, без 1D shaper.")
            case "LUT_3D_INPUT_RANGE":
                guard !sawRange,!sawMin,!sawMax,values.isEmpty,p.count==3,let lo=Float(p[1]),let hi=Float(p[2]),lo.isFinite,hi.isFinite else{throw MonitorMathError.malformed("Неверный LUT_3D_INPUT_RANGE.")}
                domainMin=[lo,lo,lo];domainMax=[hi,hi,hi];sawRange=true
            case "DOMAIN_MIN":
                guard !sawRange,!sawMin, values.isEmpty else { throw MonitorMathError.malformed("Повтор DOMAIN_MIN.") }
                domainMin = try triple(p.dropFirst()); sawMin = true
            case "DOMAIN_MAX":
                guard !sawRange,!sawMax, values.isEmpty else { throw MonitorMathError.malformed("Повтор DOMAIN_MAX.") }
                domainMax = try triple(p.dropFirst()); sawMax = true
            default:
                guard let n = size, values.count < n*n*n*4 else {
                    throw MonitorMathError.malformed("Строка \(lineIndex+1): отсутствует LUT_3D_SIZE или лишние цвета.")
                }
                let v = try triple(p[...])
                guard v.allSatisfy({ abs($0) <= 16 }) else { throw MonitorMathError.malformed("Слишком большие значения LUT.") }
                values.append(contentsOf: v); values.append(1)
            }
        }
        guard let n = size, values.count == n*n*n*4 else {
            throw MonitorMathError.malformed("Размер таблицы не совпадает с LUT_3D_SIZE.")
        }
        guard zip(domainMin, domainMax).allSatisfy({ pair in
            let span = pair.1 - pair.0
            return span.isFinite && span > 0.000001 && abs(pair.0) <= 16 && abs(pair.1) <= 16
        }) else { throw MonitorMathError.malformed("Неверный DOMAIN_MIN/MAX.") }
        return CubeLUT(title: String(title.prefix(100)), size: n, domainMin: domainMin, domainMax: domainMax, rgba: values)
    }
    func resampled(size target: Int) -> CubeLUT {
        guard target>=2,target<size else{return self}
        let n=size
        func sample(_ r:Float,_ g:Float,_ b:Float,_ ch:Int)->Float{
            let x=r*Float(n-1),y=g*Float(n-1),z=b*Float(n-1)
            let x0=Int(x),y0=Int(y),z0=Int(z)
            let x1=min(n-1,x0+1),y1=min(n-1,y0+1),z1=min(n-1,z0+1)
            let fx=x-Float(x0),fy=y-Float(y0),fz=z-Float(z0)
            func value(_ a:Int,_ b:Int,_ c:Int)->Float{rgba[((c*n+b)*n+a)*4+ch]}
            func blend(_ a:Float,_ b:Float,_ t:Float)->Float{a+(b-a)*t}
            let a=blend(value(x0,y0,z0),value(x1,y0,z0),fx)
            let b=blend(value(x0,y1,z0),value(x1,y1,z0),fx)
            let c=blend(value(x0,y0,z1),value(x1,y0,z1),fx)
            let d=blend(value(x0,y1,z1),value(x1,y1,z1),fx)
            return blend(blend(a,b,fy),blend(c,d,fy),fz)
        }
        var values=[Float]();values.reserveCapacity(target*target*target*4)
        for b in 0..<target{for g in 0..<target{for r in 0..<target{
            for ch in 0..<4{values.append(sample(Float(r)/Float(target-1),Float(g)/Float(target-1),Float(b)/Float(target-1),ch))}
        }}}
        return CubeLUT(title:title,size:target,domainMin:domainMin,domainMax:domainMax,rgba:values)
    }

}

struct RGBFrame {
    let width: Int
    let height: Int
    let rgba: [UInt8]
    init(width: Int, height: Int, rgba: [UInt8]) throws {
        guard width > 0, height > 0, width <= 8192, height <= 8192,
              rgba.count == width * height * 4 else {
            throw MonitorMathError.malformed("Повреждённый RGB-кадр.")
        }
        self.width = width; self.height = height; self.rgba = rgba
    }
    func luma(_ index: Int) -> Float {
        let o = index * 4
        return (0.2126 * Float(rgba[o]) + 0.7152 * Float(rgba[o+1]) + 0.0722 * Float(rgba[o+2])) / 255
    }
}

enum MonitorMath {
    static func finiteClamp(_ value: Double, _ lo: Double, _ hi: Double, fallback: Double = 0) -> Double {
        value.isFinite ? min(hi, max(lo, value)) : min(hi, max(lo, fallback))
    }
    // Values are remapped from the decoded preview, not sensor/RAW IRE.
    static func falseColor(_ luma: Float) -> (UInt8,UInt8,UInt8) {
        switch luma {
        case ..<0.03: return (131, 76, 195) // crushed shadows
        case ..<0.10: return (50, 80, 204)
        case ..<0.40: return (75, 96, 116)
        case ..<0.48: return (40, 190, 94) // middle grey
        case ..<0.58: return (126, 128, 132)
        case ..<0.72: return (241, 130, 170) // bright skin guide, not a skin detector
        case ..<0.90: return (179, 183, 184)
        case ..<0.97: return (255, 216, 55)
        default: return (242, 51, 42)
        }
    }
    static func overlay(_ frame: RGBFrame, settings: MonitorSettings) throws -> RGBFrame? {
        guard settings.zebra || settings.falseColor || settings.peaking else { return nil }
        let w = frame.width, h = frame.height
        let y = (0..<(w*h)).map { frame.luma($0) }
        let lo = Float(finiteClamp(settings.zebraLow, 0, 100, fallback: 90)/100)
        let hi = Float(finiteClamp(settings.zebraHigh, Double(lo*100), 100, fallback: 100)/100)
        let peak = Float(finiteClamp(settings.peakingThreshold, 0.015, 0.6, fallback: 0.075))
        var bytes = [UInt8](repeating: 0, count: w*h*4)
        for row in 0..<h {
            for col in 0..<w {
                let i = row*w+col, j = i*4, l = y[i]
                if settings.falseColor {
                    let c = falseColor(l); bytes[j] = c.0; bytes[j+1] = c.1; bytes[j+2] = c.2; bytes[j+3] = 255
                }
                if settings.zebra && l >= lo && l <= hi && ((col+row)/4)%2 == 0 {
                    bytes[j] = 255; bytes[j+1] = 255; bytes[j+2] = 255; bytes[j+3] = 210
                }
                if settings.peaking && col > 0 && col < w-1 && row > 0 && row < h-1 {
                    let gx = -y[i-w-1] + y[i-w+1] - 2*y[i-1] + 2*y[i+1] - y[i+w-1] + y[i+w+1]
                    let gy = -y[i-w-1] - 2*y[i-w] - y[i-w+1] + y[i+w-1] + 2*y[i+w] + y[i+w+1]
                    if (abs(gx)+abs(gy))/4 >= peak {
                        bytes[j] = 90; bytes[j+1] = 255; bytes[j+2] = 130; bytes[j+3] = 240
                    }
                }
            }
        }
        return try RGBFrame(width:w,height:h,rgba:bytes)
    }

    // 3D keying cube, premultiplied RGBA. Soft threshold prevents harsh edges.
    static func chromaCube(size: Int = 32, threshold: Double) -> [Float] {
        let n = min(64,max(2,size))
        let limit = Float(finiteClamp(threshold,0.02,0.8,fallback:0.2))
        let feather:Float = 0.12
        var data = [Float]();data.reserveCapacity(n*n*n*4)
        for blue in 0..<n {for green in 0..<n {for red in 0..<n {
            let r=Float(red)/Float(n-1),g=Float(green)/Float(n-1),b=Float(blue)/Float(n-1)
            let dominance=g-max(r,b)
            let a=1-min(1,max(0,(dominance-limit)/feather))
            data.append(contentsOf:[r*a,g*a,b*a,a])
        }}}
        return data
    }

    static func histogram(_ frame: RGBFrame) -> [[Int]] {
        var channels = Array(repeating: Array(repeating: 0, count: 256), count: 4)
        for i in 0..<(frame.width*frame.height) {
            let o=i*4
            channels[0][Int(frame.rgba[o])] += 1
            channels[1][Int(frame.rgba[o+1])] += 1
            channels[2][Int(frame.rgba[o+2])] += 1
            channels[3][min(255,max(0,Int((frame.luma(i)*255).rounded())))] += 1
        }
        return channels
    }
    static func scope(_ frame: RGBFrame, kind: ScopeKind, width: Int = 480, height: Int = 240) throws -> RGBFrame? {
        guard kind != .off else { return nil }
        guard width >= 32, height >= 32, width <= 1024, height <= 1024 else { throw MonitorMathError.malformed("Некорректный размер скопа.") }
        var out = [UInt8](repeating: 0,count: width*height*4)
        for i in 0..<(width*height) {
            out[i*4] = 9; out[i*4+1] = 11; out[i*4+2] = 14; out[i*4+3] = 255
        }
        func pixel(_ x:Int,_ y:Int,_ r:UInt8,_ g:UInt8,_ b:UInt8) {
            guard x>=0,x<width,y>=0,y<height else { return }
            let i=(y*width+x)*4
            out[i]=max(out[i],r);out[i+1]=max(out[i+1],g);out[i+2]=max(out[i+2],b)
        }
        if kind == .vectorscope {
            let cx=width/2, cy=height/2, radius=Double(min(width,height)-12)/2
            for deg in 0..<360 {
                let a=Double(deg)*Double.pi/180
                pixel(cx+Int(cos(a)*radius),cy+Int(sin(a)*radius),57,64,76)
            }
            for x in 0..<width { pixel(x,cy,34,41,50) }
            for y in 0..<height { pixel(cx,y,34,41,50) }
            for i in 0..<(frame.width*frame.height) {
                let o=i*4, y=Double(frame.luma(i))
                let cb=(Double(frame.rgba[o+2])/255-y)/1.8556
                let cr=(Double(frame.rgba[o])/255-y)/1.5748
                let x=cx+Int(cb*radius*2), yy=cy-Int(cr*radius*2)
                pixel(x,yy,max(80,frame.rgba[o]),max(100,frame.rgba[o+1]),max(80,frame.rgba[o+2]))
            }
        } else {
            for p in 0...4 {
                let y=(height-1)*p/4
                for x in 0..<width { pixel(x,y,33,40,50) }
            }
            if kind == .histogram {
                let hist=histogram(frame)
                let ceiling=Double(max(1,hist.flatMap{$0}.max() ?? 1))
                let colors: [(UInt8,UInt8,UInt8)] = [(235,80,85),(68,220,110),(75,126,244),(200,209,221)]
                for ch in 0..<4 {
                    let c=colors[ch]
                    for x in 0..<width {
                        let bin=min(255,x*256/width)
                        let bar=Int(Double(hist[ch][bin])/ceiling*Double(height-4))
                        for y in max(0,height-1-bar)..<height { pixel(x,y,c.0,c.1,c.2) }
                    }
                }
            } else {
                let parade=kind == .rgbParade
                let segments=parade ? 3 : 1
                let sw=max(1,width/segments)
                var density=[UInt16](repeating:0,count:width*height)
                func hit(_ x:Int,_ y:Int) {
                    if x>=0 && x<width && y>=0 && y<height {
                        let index=y*width+x
                        if density[index] < 65535 { density[index] += 1 }
                    }
                }
                for row in 0..<frame.height {
                    for col in 0..<frame.width {
                        let i=row*frame.width+col
                        let x=min(sw-1,col*sw/frame.width)
                        if parade {
                            for ch in 0..<3 {
                                let yy=height-1-Int(frame.rgba[i*4+ch])*(height-1)/255
                                hit(ch*sw+x,yy)
                            }
                        } else {
                            let yy=height-1-Int(frame.luma(i)*Float(height-1))
                            hit(x,yy)
                        }
                    }
                }
                for yy in 0..<height { for x in 0..<width where density[yy*width+x]>0 {
                    let strength=UInt8(min(255,60+Int(sqrt(Double(density[yy*width+x]))*30)))
                    if !parade { pixel(x,yy,strength/2,strength,UInt8(Int(strength)*3/4)) }
                    else { switch min(2,x/sw) {
                    case 0: pixel(x,yy,strength,strength/5,strength/5)
                    case 1: pixel(x,yy,strength/5,strength,strength/5)
                    default: pixel(x,yy,strength/4,strength/2,strength)
                    }}
                }}
                if parade { for ch in 1...2 { for yy in 0..<height { pixel(ch*sw,yy,90,90,100) } } }
            }
        }
        return try RGBFrame(width:width,height:height,rgba:out)
    }
}

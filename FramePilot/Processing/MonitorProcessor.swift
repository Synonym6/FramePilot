import Foundation
import UIKit
import CoreImage
import Metal
import AVFoundation
import ImageIO
import Combine
import QuartzCore
#if DEBUG
import os
#endif

private func readBoundedFile(_ url:URL, maximum:Int)throws->Data {
    let h=try FileHandle(forReadingFrom:url)
    defer {try? h.close()}
    var result=Data()
    while result.count<=maximum {
        let n=min(65536,maximum+1-result.count)
        guard n>0 else{break}
        guard let part=try h.read(upToCount:n),!part.isEmpty else{break}
        result.append(part)
    }
    guard result.count<=maximum else{throw MonitorMathError.malformed("Файл слишком большой.")}
    return result
}

private struct RenderedMonitorFrame {
    var preview: UIImage
    var overlay: UIImage?
    var scope: UIImage?
    var resolution: String
}

private final class RenderPipeline {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    lazy var context: CIContext = {
        let options: [CIContextOption: Any] = [.workingColorSpace: colorSpace, .outputColorSpace: colorSpace, .cacheIntermediates: false]
        if let device = MTLCreateSystemDefaultDevice() { return CIContext(mtlDevice: device, options: options) }
        return CIContext(options: options)
    }()
    private var cachedLUTVersion = -1
    private var cachedLUTData: Data?
    private var cachedLUTSize = 0
    private func transform(_ image: CIImage, lut: CubeLUT, intensity: Double, version:Int) throws -> CIImage {
        let strength = MonitorMath.finiteClamp(intensity, 0, 1, fallback:1)
        if strength <= 0 { return image }
        guard let matrix = CIFilter(name:"CIColorMatrix"),
              let cube = CIFilter(name:"CIColorCubeWithColorSpace") else {
            throw MonitorMathError.malformed("Core Image LUT недоступен.")
        }
        let m=lut.domainMin, x=lut.domainMax
        let scale=(0..<3).map{ CGFloat(1 / (x[$0]-m[$0])) }
        matrix.setValue(image, forKey:kCIInputImageKey)
        matrix.setValue(CIVector(x:scale[0],y:0,z:0,w:0),forKey:"inputRVector")
        matrix.setValue(CIVector(x:0,y:scale[1],z:0,w:0),forKey:"inputGVector")
        matrix.setValue(CIVector(x:0,y:0,z:scale[2],w:0),forKey:"inputBVector")
        matrix.setValue(CIVector(x:0,y:0,z:0,w:1),forKey:"inputAVector")
        matrix.setValue(CIVector(x:-CGFloat(m[0])*scale[0],y:-CGFloat(m[1])*scale[1],z:-CGFloat(m[2])*scale[2],w:0),forKey:"inputBiasVector")
        guard let mapped=matrix.outputImage else { throw MonitorMathError.malformed("Ошибка преобразования пространства LUT.") }
        let clamped=mapped.applyingFilter("CIColorClamp",parameters:["inputMinComponents":CIVector(x:0,y:0,z:0,w:0),"inputMaxComponents":CIVector(x:1,y:1,z:1,w:1)])
        if cachedLUTVersion != version || cachedLUTData==nil {
            let maximum=(cube.attributes["inputCubeDimension"] as? [String:Any])?[kCIAttributeMax] as? NSNumber
            let safeMaximum=max(2,min(65,maximum?.intValue ?? 64))
            let sampled=lut.resampled(size:safeMaximum)
            cachedLUTSize=sampled.size
            cachedLUTData=sampled.rgba.withUnsafeBufferPointer{Data(buffer:$0)}
            cachedLUTVersion=version
        }
        cube.setValue(clamped,forKey:kCIInputImageKey)
        cube.setValue(cachedLUTSize,forKey:"inputCubeDimension")
        cube.setValue(cachedLUTData,forKey:"inputCubeData")
        cube.setValue(colorSpace,forKey:"inputColorSpace")
        guard let graded=cube.outputImage else { throw MonitorMathError.malformed("Не удалось применить LUT.") }
        if strength >= 0.999 { return graded.cropped(to:image.extent) }
        let mask=CIImage(color:CIColor(red:CGFloat(strength),green:CGFloat(strength),blue:CGFloat(strength),alpha:1)).cropped(to:image.extent)
        return graded.applyingFilter("CIBlendWithMask",parameters:[kCIInputBackgroundImageKey:image,kCIInputMaskImageKey:mask]).cropped(to:image.extent)
    }
    private var chromaThreshold: Double = -1
    private var chromaData: Data?
    private func keyed(_ input: CIImage, threshold: Double) -> CIImage {
        let t=MonitorMath.finiteClamp(threshold,0.02,0.8,fallback:0.20)
        if chromaData == nil || abs(chromaThreshold-t)>0.001 {
            let cube=MonitorMath.chromaCube(threshold:t)
            chromaData=cube.withUnsafeBufferPointer{Data(buffer:$0)}
            chromaThreshold=t
        }
        guard let data=chromaData,let filter=CIFilter(name:"CIColorCube") else{return input}
        filter.setValue(input,forKey:kCIInputImageKey)
        filter.setValue(32,forKey:"inputCubeDimension")
        filter.setValue(data,forKey:"inputCubeData")
        return filter.outputImage?.cropped(to:input.extent) ?? input
    }
    private func makeSample(_ input: CIImage,direct:CGImage?=nil) throws -> RGBFrame {
        let e=input.extent.integral
        guard e.width>0,e.height>0,e.width.isFinite,e.height.isFinite else { throw MonitorMathError.malformed("Некорректный кадр.") }
        let limit:CGFloat
        switch ProcessInfo.processInfo.thermalState {
        case .serious: limit=360
        case .critical: limit=240
        default: limit=480
        }
        let ratio=min(1,limit/max(e.width,e.height))
        let w=max(1,Int((e.width*ratio).rounded())),h=max(1,Int((e.height*ratio).rounded()))
        let cg:CGImage
        let useDirect=direct.map{$0.width==Int(e.width) && $0.height==Int(e.height)} ?? false
        if useDirect,let direct {cg=direct}
        else {
            let scaled=input.transformed(by:CGAffineTransform(translationX:-e.minX,y:-e.minY))
                .transformed(by:CGAffineTransform(scaleX:CGFloat(w)/e.width,y:CGFloat(h)/e.height))
            let tiny=CGRect(x:0,y:0,width:w,height:h)
            guard let rendered=context.createCGImage(scaled,from:tiny,format:.RGBA8,colorSpace:colorSpace) else { throw MonitorMathError.malformed("Ошибка декодирования скопов.") }
            cg=rendered
        }
        return try MonitorSampleRaster.rgba(cg,width:w,height:h,colorSpace:colorSpace,resampling:useDirect)
    }
    static func imageFromFrame(_ data: RGBFrame, alpha: Bool) -> UIImage? {
        var pixels=data.rgba
        // Premultiplied RGBA for Quartz. Overlay math uses straight alpha.
        if alpha {
            for i in stride(from:0,to:pixels.count,by:4) {
                let a=Int(pixels[i+3])
                for ch in 0..<3 { pixels[i+ch]=UInt8(Int(pixels[i+ch])*a/255) }
            }
        }
        let space=CGColorSpace(name:CGColorSpace.sRGB)!
        guard let p=CGDataProvider(data:Data(pixels) as CFData),
              let cg=CGImage(width:data.width,height:data.height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:data.width*4,
                 space:space,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                 provider:p,decode:nil,shouldInterpolate:true,intent:.defaultIntent) else { return nil }
        return UIImage(cgImage:cg)
    }
    func render(_ source: UIImage, settings: MonitorSettings, lut: CubeLUT?, lutVersion:Int) throws -> RenderedMonitorFrame {
        guard let input=CIImage(image:source) else { throw MonitorMathError.malformed("Не удалось открыть кадр.") }
        let e=input.extent.integral
        guard e.width>0,e.height>0,e.width<=8192,e.height<=8192 else { throw MonitorMathError.malformed("Недопустимый размер кадра.") }
        let needsLUT=settings.lutEnabled && lut != nil && settings.lutIntensity>0
        if !needsLUT && !settings.chromaKey && !settings.zebra && !settings.falseColor && !settings.peaking && settings.scope == .off {
            return RenderedMonitorFrame(preview:source.preparingForDisplay() ?? source,overlay:nil,scope:nil,resolution:"\(Int(e.width)) × \(Int(e.height))")
        }
        let normalized=input.transformed(by:CGAffineTransform(translationX:-e.minX,y:-e.minY))
        let result=try needsLUT ? transform(normalized,lut:lut!,intensity:settings.lutIntensity,version:lutVersion):normalized
        let displayed=settings.chromaKey ? keyed(result,threshold:settings.chromaThreshold):result
        let preview:UIImage
        if !needsLUT && !settings.chromaKey {preview=source.preparingForDisplay() ?? source}
        else {
            guard let cg=context.createCGImage(displayed,from:normalized.extent,format:.RGBA8,colorSpace:colorSpace) else {
                throw MonitorMathError.malformed("Ошибка обработки live view.")
            }
            preview=UIImage(cgImage:cg)
        }
        // Analyze one common sample where possible. Scope source is selectable; exposure overlays are pre-LUT.
        // A normally oriented CG-backed source needs only one small sRGB
        // Quartz draw. Avoid an unnecessary full CI GPU readback for analysis.
        let rawCG:CGImage? = source.imageOrientation == .up ? source.cgImage : nil
        var pre: RGBFrame?=nil,post: RGBFrame?=nil
        if settings.zebra || settings.falseColor || settings.peaking || (!settings.scopesPostLUT && settings.scope != .off) {
            pre=try makeSample(normalized,direct:rawCG)
        }
        if settings.scopesPostLUT && settings.scope != .off {
            // Without a LUT both exposure and scope sources are identical.
            if !needsLUT, let pre=pre {post=pre}
            else {post=try makeSample(result,direct:needsLUT ? nil : rawCG)}
        }
        let overlay=try pre.flatMap{ try MonitorMath.overlay($0,settings:settings) }.flatMap { Self.imageFromFrame($0,alpha:true) }
        let scope=try (settings.scopesPostLUT ? post:pre).flatMap { try MonitorMath.scope($0,kind:settings.scope) }.flatMap { Self.imageFromFrame($0,alpha:false) }
        return RenderedMonitorFrame(preview:preview,overlay:overlay,scope:scope,resolution:"\(Int(e.width)) × \(Int(e.height))")
    }
}

struct SavedLUT: Identifiable, Codable, Equatable {
    let id:UUID
    let name:String
    let dimension:Int
}

// Latest-frame-only processing: one job in flight and one latest pending image.
@MainActor final class MonitorProcessor: ObservableObject {
    @Published private(set) var preview: UIImage?
    @Published private(set) var overlay: UIImage?
    @Published private(set) var scope: UIImage?
    @Published private(set) var resolution = "—"
    @Published private(set) var lutName: String?
    @Published private(set) var savedLUTs:[SavedLUT]=[]
    @Published private(set) var activeLUTID:UUID?
    @Published private(set) var lutLoading=false
    @Published private(set) var error: String?
    @Published private(set) var monitorRecording = false
    @Published var monitorMicEnabled = false
    @Published private(set) var monitorPreparing = false
    @Published private(set) var monitorFinalizing = false
    @Published private(set) var lastClip: URL?
    @Published private(set) var overlayReference: UIImage?
    @Published var referenceOpacity: Double=0.5
    @Published var settings = MonitorSettings() {
        didSet { if oldValue != settings { if persistsMonitorSettings,let encoded=try? JSONEncoder().encode(settings){UserDefaults.standard.set(encoded,forKey:"framepilot.monitorSettings")};reprocess() } }
    }
    private var persistsMonitorSettings:Bool {
        #if DEBUG
        return !ProcessInfo.processInfo.arguments.contains("--ui-isolated-settings")
        #else
        return true
        #endif
    }
    private let queue=DispatchQueue(label:"framepilot.processing",qos:.userInitiated)
    // Slow document-provider reads and LUT parsing must not block live rendering.
    private let fileQueue=DispatchQueue(label:"framepilot.monitor-files",qos:.utility)
    private let pipeline=RenderPipeline()
    private var lut: CubeLUT?
    private var lastSource: UIImage?
    private var pending: UIImage?
    private var rendering=false
    private var generation=0
    private var sourceSequence=0
    private var lastSourceAt:Date?
    private var lastPreviewAt:Date?
    private var lastPreviewGeneration:Int?
    private var lastPreviewSequence=0
    private var lastRecordedSequence=0
    private var lastClipWriter: MonitorClipWriter?
    private var audioRecorder: AVAudioRecorder?
    private var pendingMicURL: URL?
    private var pendingMicStart: CFTimeInterval?
    private var micPermissionGeneration=0
    private var lutRevision=0
    private var lutContentVersion=0
    private var referenceRevision=0
    private var processingError: String?
    private var audioSessionActive=false
    private var clipGeneration=0
    private var lutDirectory:URL? {
        FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask).first?.appendingPathComponent("FramePilot/LUTs",isDirectory:true)
    }
    private var clipsDirectory:URL? {
        FileManager.default.urls(for:.documentDirectory,in:.userDomainMask).first?.appendingPathComponent("MonitorClips",isDirectory:true)
    }
    private func restoreLastClip() {
        let defaults=UserDefaults.standard
        guard let filename=defaults.string(forKey:"framepilot.lastClip") else{return}
        guard let directory=clipsDirectory,
              let url=MonitorClipPersistence.resolve(filename,in:directory) else {
            defaults.removeObject(forKey:"framepilot.lastClip");return
        }
        lastClip=url
    }
    @discardableResult private func rememberCompletedClip(_ url:URL)->Bool {
        guard let directory=clipsDirectory,
              let existing=MonitorClipPersistence.resolve(url.lastPathComponent,in:directory),
              existing.standardizedFileURL==url.standardizedFileURL else{return false}
        lastClip=existing
        UserDefaults.standard.set(existing.lastPathComponent,forKey:"framepilot.lastClip")
        return true
    }
    private func persistLUTIndex(){
        if let data=try? JSONEncoder().encode(savedLUTs){UserDefaults.standard.set(data,forKey:"framepilot.lutLibrary")}
        UserDefaults.standard.set(activeLUTID?.uuidString,forKey:"framepilot.selectedLUT")
    }
    init() {
        restoreLastClip()
        if persistsMonitorSettings,let data=UserDefaults.standard.data(forKey:"framepilot.monitorSettings"),let stored=try? JSONDecoder().decode(MonitorSettings.self,from:data){settings=stored}
        if let data=UserDefaults.standard.data(forKey:"framepilot.lutLibrary"),let list=try? JSONDecoder().decode([SavedLUT].self,from:data){savedLUTs=Array(list.prefix(16))}
        let selected=UserDefaults.standard.string(forKey:"framepilot.selectedLUT").flatMap{UUID(uuidString:$0)}
        if let item=savedLUTs.first(where:{$0.id==selected}) {
            selectLUT(item.id,enable:settings.lutEnabled)
        }else{settings.lutEnabled=false}
    }

    func submit(_ image: UIImage) {
        sourceSequence += 1;lastSourceAt=Date();lastSource=image;pending=image;pump()
    }
    func clear() {
        generation += 1
        pending=nil;lastSource=nil;lastSourceAt=nil;lastPreviewAt=nil;lastPreviewGeneration=nil;preview=nil;overlay=nil;scope=nil;resolution="—"
        stopMonitorRecording()
    }
    private func reprocess() {
        generation += 1
        if let f=lastSource { pending=f;pump() }
    }
    private func pump() {
        guard !rendering, let f=pending else { return }
        rendering=true;pending=nil
        let current=generation,s=settings,cube=lut,worker=pipeline,cubeVersion=lutContentVersion,sequence=sourceSequence,frameAt=lastSourceAt ?? Date.distantPast
        queue.async { [weak self] in
            #if DEBUG
            let renderStart=CFAbsoluteTimeGetCurrent()
            #endif
            let result=autoreleasepool { Result { try worker.render(f,settings:s,lut:cube,lutVersion:cubeVersion) } }
            #if DEBUG
            let duration=Int((CFAbsoluteTimeGetCurrent()-renderStart)*1000)
            let logger=Logger(subsystem:"FramePilot",category:"MonitorRender")
            if case .failure = result {
                logger.error("Render failed; duration ms: \(duration,privacy:.public)")
            }else if sequence % 20 == 0 || (duration>1000 && sequence % 5 == 0) {
                logger.info("Render duration ms: \(duration,privacy:.public)")
            }
            #endif
            Task { @MainActor [weak self] in
                guard let self=self else {return}
                self.rendering=false
                if current==self.generation {
                    switch result {
                    case .success(let r):
                        // Metadata and generation belong to this completed frame;
                        // publish preview last so observers see its matching state.
                        self.lastPreviewAt=frameAt;self.lastPreviewSequence=sequence;self.lastPreviewGeneration=current
                        self.overlay=r.overlay;self.scope=r.scope
                        if self.resolution != r.resolution {self.resolution=r.resolution}
                        self.preview=r.preview
                        if self.error == self.processingError {self.error=nil};self.processingError=nil
                        if self.monitorRecording && sequence>self.lastRecordedSequence && Date().timeIntervalSince(frameAt)<1.5 {self.lastRecordedSequence=sequence;self.lastClipWriter?.append(r.preview)}
                    case .failure(let e): self.processingError=e.localizedDescription; self.error=e.localizedDescription
                    }
                }
                self.pump()
            }
        }
    }
    func importLUT(url: URL) {
        guard !lutLoading else{return}
        guard savedLUTs.count<16 else{error="В библиотеке 16 LUT. Удали ненужный импортированный LUT, чтобы добавить новый.";return}
        guard let directory=lutDirectory else{error="Локальное хранилище LUT недоступно.";return}
        lutLoading=true;lutRevision += 1; let revision=lutRevision
        let id=UUID(),destination=directory.appendingPathComponent(id.uuidString+".cube")
        fileQueue.async { [weak self] in
            let outcome=Result { () throws -> CubeLUT in
                let managed=url.startAccessingSecurityScopedResource()
                defer { if managed {url.stopAccessingSecurityScopedResource()} }
                let data=try readBoundedFile(url,maximum:20_000_000)
                guard let text=String(data:data,encoding:.utf8) else {throw MonitorMathError.malformed("Нужен текстовый 3D .cube в UTF-8.")}
                let cube=try CubeLUT.parse(text,name:url.deletingPathExtension().lastPathComponent)
                try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
                try data.write(to:destination,options:.atomic)
                return cube
            }
            Task { @MainActor [weak self] in
                guard let self=self,self.lutRevision==revision else{return}
                self.lutLoading=false
                switch outcome {
                case .success(let cube):
                    self.savedLUTs.append(SavedLUT(id:id,name:cube.title,dimension:cube.size))
                    self.applyLUT(cube,id:id,enable:true)
                case .failure(let e):self.error=e.localizedDescription
                }
            }
        }
    }
    func selectLUT(_ id:UUID,enable:Bool=true){
        guard !lutLoading,let entry=savedLUTs.first(where:{$0.id==id}),let directory=lutDirectory else{return}
        lutLoading=true;lutRevision += 1;let revision=lutRevision
        let source=directory.appendingPathComponent(id.uuidString+".cube")
        fileQueue.async { [weak self] in
            let result=Result{()throws->CubeLUT in
                let data=try readBoundedFile(source,maximum:20_000_000)
                guard let text=String(data:data,encoding:.utf8) else{throw MonitorMathError.malformed("Сохранённый LUT повреждён.")}
                return try CubeLUT.parse(text,name:entry.name)
            }
            Task { @MainActor [weak self] in
                guard let self=self,self.lutRevision==revision else{return}
                self.lutLoading=false
                switch result {
                case .success(let cube):self.applyLUT(cube,id:id,enable:enable)
                case .failure(let e):
                    // A missing/corrupt startup LUT is not actually active.
                    // Preserve a previously working LUT when switching fails.
                    if self.lut == nil {
                        self.activeLUTID=nil
                        self.lutName=nil
                        self.settings.lutEnabled=false
                        self.persistLUTIndex()
                        self.reprocess()
                    }
                    self.error=e.localizedDescription
                }
            }
        }
    }
    private func applyLUT(_ cube:CubeLUT,id:UUID,enable:Bool) {
        lutContentVersion += 1;lut=cube;lutName=cube.title;activeLUTID=id
        error=nil;persistLUTIndex();settings.lutEnabled=enable;reprocess()
    }
    func importReference(url:URL) {
        referenceRevision += 1; let revision=referenceRevision
        fileQueue.async { [weak self] in
            let result=Result { () throws -> UIImage in
                let managed=url.startAccessingSecurityScopedResource()
                defer {if managed {url.stopAccessingSecurityScopedResource()}}
                let data=try readBoundedFile(url,maximum:30_000_000)
                guard let source=CGImageSourceCreateWithData(data as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),
                      let props=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
                      let w=props[kCGImagePropertyPixelWidth] as? Int,let h=props[kCGImagePropertyPixelHeight] as? Int,
                      w>0,h>0,w<=8192,h<=8192,
                      let cg=CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:2048,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceShouldCacheImmediately:true] as CFDictionary)
                else{throw MonitorMathError.malformed("Некорректное изображение.")}
                return UIImage(cgImage:cg)
            }
            Task { @MainActor [weak self] in
                guard let self=self,self.referenceRevision==revision else{return}
                switch result {
                case .success(let image):self.overlayReference=image
                case .failure(let e):self.error=e.localizedDescription
                }
            }
        }
    }
    func clearReference(){referenceRevision += 1;overlayReference=nil}
    func sample(x:Double,y:Double)->String? {
        guard let cg=preview?.cgImage,x.isFinite,y.isFinite else{return nil}
        let px=min(cg.width-1,max(0,Int(MonitorMath.finiteClamp(x,0,1)*Double(cg.width))))
        let py=min(cg.height-1,max(0,Int(MonitorMath.finiteClamp(y,0,1)*Double(cg.height))))
        guard let tile=cg.cropping(to:CGRect(x:px,y:py,width:1,height:1)) else{return nil}
        var bytes=[UInt8](repeating:0,count:4)
        let ok=bytes.withUnsafeMutableBytes{raw -> Bool in
            guard let c=CGContext(data:raw.baseAddress,width:1,height:1,bitsPerComponent:8,bytesPerRow:4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGBitmapInfo.byteOrder32Big.rawValue|CGImageAlphaInfo.premultipliedLast.rawValue) else{return false}
            c.draw(tile,in:CGRect(x:0,y:0,width:1,height:1));return true
        }
        guard ok else{return nil}
        let r: Double = 0.2126 * Double(bytes[0])
        let g: Double = 0.7152 * Double(bytes[1])
        let b: Double = 0.0722 * Double(bytes[2])
        let luma = Int((r + g + b) * (100.0 / 255.0))
        return String(format:"#%02X%02X%02X · %d IRE",bytes[0],bytes[1],bytes[2],luma)
    }
    func clearLUT() {
        guard let selected=activeLUTID else{return}
        removeLUT(selected)
    }
    // Remove an explicit library copy, including an inactive or unreadable LUT.
    // The calling UI must confirm the deletion; the original imported file is untouched.
    func removeLUT(_ id:UUID) {
        guard !lutLoading,savedLUTs.contains(where:{$0.id==id}) else{return}
        lutRevision += 1
        let wasActive=activeLUTID==id
        if wasActive {
            lutContentVersion += 1;lut=nil;lutName=nil;activeLUTID=nil
            settings.lutEnabled=false
        }
        savedLUTs.removeAll{$0.id==id};persistLUTIndex()
        if let url=lutDirectory?.appendingPathComponent(id.uuidString+".cube"){
            fileQueue.async{try? FileManager.default.removeItem(at:url)}
        }
        if wasActive{reprocess()}
    }
    var previewMatchesSettings:Bool {lastPreviewGeneration==generation}
    var previewFresh:Bool { guard let at=lastPreviewAt else{return false};let age=Date().timeIntervalSince(at);return age>=0 && age<1.5 }
    func startMonitorRecording() {
        guard !monitorRecording,!monitorPreparing,!monitorFinalizing,previewFresh,previewMatchesSettings,preview != nil else {return}
        if monitorMicEnabled {
            monitorPreparing=true;micPermissionGeneration += 1
            let revision=micPermissionGeneration
            AVAudioApplication.requestRecordPermission { [weak self] allowed in
                Task { @MainActor [weak self] in
                    guard let self=self,self.micPermissionGeneration==revision,self.monitorPreparing else{return}
                    self.monitorPreparing=false
                    guard allowed else{self.error="Нет доступа к микрофону. Выключи запись звука или разреши её в настройках iOS.";return}
                    self.beginClip(withAudio:true)
                }
            }
        }else{beginClip(withAudio:false)}
    }
    private func beginClip(withAudio:Bool) {
        guard !monitorRecording,!monitorFinalizing,previewFresh,previewMatchesSettings,let image=preview,let cg=image.cgImage else{return}
        var preparedWriter:MonitorClipWriter?
        do {
            let writer=try MonitorClipWriter(width:cg.width,height:cg.height);preparedWriter=writer
            if withAudio {
                let audioURL=writer.url.deletingPathExtension().appendingPathExtension("m4a")
                let session=AVAudioSession.sharedInstance()
                try session.setCategory(.playAndRecord,mode:.default,options:[.defaultToSpeaker])
                try session.setActive(true);audioSessionActive=true
                if let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                    try? session.setPreferredInput(builtIn)
                }
                pendingMicURL=audioURL
                let recorder=try AVAudioRecorder(url:audioURL,settings:[
                    AVFormatIDKey:kAudioFormatMPEG4AAC,AVSampleRateKey:48000,AVNumberOfChannelsKey:1,AVEncoderAudioQualityKey:AVAudioQuality.high.rawValue
                ])
                guard recorder.prepareToRecord() else {throw MonitorMathError.malformed("Не удалось подготовить микрофон.")}
                audioRecorder=recorder
                let micStart=CACurrentMediaTime()
                guard recorder.record() else {throw MonitorMathError.malformed("Не удалось запустить микрофон.")}
                pendingMicStart=micStart
            }
            clipGeneration += 1
            let clipID=clipGeneration
            writer.onFailure = { [weak self] failure in
                Task { @MainActor [weak self] in
                    guard let self, self.clipGeneration==clipID, self.monitorRecording else{return}
                    self.error=failure.localizedDescription
                    self.stopMonitorRecording()
                }
            }
            lastRecordedSequence=lastPreviewSequence;lastClipWriter=writer;monitorRecording=true;writer.append(image)
        }catch {
            preparedWriter?.cancel();audioRecorder?.stop();audioRecorder=nil
            if let url=pendingMicURL {try? FileManager.default.removeItem(at:url)}
            pendingMicURL=nil;pendingMicStart=nil
            deactivateAudio();self.error=error.localizedDescription
        }
    }
    private func deactivateAudio() {
        if audioSessionActive {
            try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation)
            audioSessionActive=false
        }
    }
    func stopMonitorRecording() {
        micPermissionGeneration += 1;monitorPreparing=false
        guard monitorRecording else{return}
        monitorRecording=false;monitorFinalizing=true
        let clipID=clipGeneration
        audioRecorder?.stop();audioRecorder=nil
        let micURL=pendingMicURL, micStart=pendingMicStart;pendingMicURL=nil;pendingMicStart=nil;deactivateAudio()
        let writer=lastClipWriter;lastClipWriter=nil
        var task:UIBackgroundTaskIdentifier = .invalid
        @MainActor func endTask(){if task != .invalid{UIApplication.shared.endBackgroundTask(task);task = .invalid}}
        task=UIApplication.shared.beginBackgroundTask(withName:"FramePilot finalize monitor clip"){Task{@MainActor in endTask()}}
        guard let writer=writer else{monitorFinalizing=false;endTask();return}
        writer.finish { [weak self] result in
            Task { @MainActor [weak self] in
                defer{endTask()}
                guard let self=self,self.clipGeneration==clipID else{return}
                defer {self.monitorFinalizing=false}
                switch result {
                case .success(let clip):
                    guard self.rememberCompletedClip(clip.url) else {
                        self.error="Сохранённый клип недоступен.";return
                    }
                    if let micURL=micURL,let micStart=micStart{
                        do {
                            let merged=try await Self.mergeAudio(video:clip.url,audio:micURL,offset:micStart-clip.videoStart)
                            guard self.rememberCompletedClip(merged) else {
                                throw MonitorMathError.malformed("Объединённый клип недоступен.")
                            }
                            try? FileManager.default.removeItem(at:clip.url)
                            try? FileManager.default.removeItem(at:micURL)
                        }catch {self.error="Клип без звука сохранён; объединение аудио не удалось: "+error.localizedDescription}
                    }
                case .failure(let error):self.error=error.localizedDescription
                }
            }
        }
    }
    private static func mergeAudio(video:URL,audio:URL,offset:CFTimeInterval) async throws->URL {
        let v=AVURLAsset(url:video),a=AVURLAsset(url:audio)
        let videoTracks=try await v.loadTracks(withMediaType:.video)
        let audioTracks=try await a.loadTracks(withMediaType:.audio)
        guard let vt=videoTracks.first,let at=audioTracks.first else{throw MonitorMathError.malformed("Видео или аудио дорожка отсутствует.")}
        let duration=try await v.load(.duration), audioDuration=try await a.load(.duration)
        let composition=AVMutableComposition()
        guard let cv=composition.addMutableTrack(withMediaType:.video,preferredTrackID:kCMPersistentTrackID_Invalid),
              let ca=composition.addMutableTrack(withMediaType:.audio,preferredTrackID:kCMPersistentTrackID_Invalid) else{throw MonitorMathError.malformed("Не удалось создать дорожки.")}
        try cv.insertTimeRange(CMTimeRange(start:.zero,duration:duration),of:vt,at:.zero)
        cv.preferredTransform=try await vt.load(.preferredTransform)
        guard offset.isFinite else {throw MonitorMathError.malformed("Не удалось синхронизировать звук.")}
        let delay=CMTime(seconds:max(0,offset),preferredTimescale:48000)
        let trim=CMTime(seconds:max(0,-offset),preferredTimescale:48000)
        let soundDuration=CMTimeMinimum(CMTimeSubtract(duration,delay),CMTimeSubtract(audioDuration,trim))
        guard CMTimeCompare(soundDuration,.zero)>0 else {throw MonitorMathError.malformed("Нет перекрытия аудио и видео.")}
        try ca.insertTimeRange(CMTimeRange(start:trim,duration:soundDuration),of:at,at:delay)
        guard let exporter=AVAssetExportSession(asset:composition,presetName:AVAssetExportPresetPassthrough) else{throw MonitorMathError.malformed("Экспорт недоступен.")}
        let target=video.deletingPathExtension().appendingPathExtension("audio.mp4")
        guard !FileManager.default.fileExists(atPath:target.path) else {throw MonitorMathError.malformed("Файл экспорта уже существует.")}
        exporter.outputURL=target;exporter.outputFileType = .mp4
        do {
            try await withCheckedThrowingContinuation { (continuation:CheckedContinuation<Void,Error>) in
                exporter.exportAsynchronously {
                    if exporter.status == .completed {continuation.resume()}
                    else{continuation.resume(throwing:exporter.error ?? MonitorMathError.malformed("Ошибка экспорта звука."))}
                }
            }
            return target
        }catch {
            try? FileManager.default.removeItem(at:target)
            throw error
        }
    }

}

// Local recording of the decoded, optionally graded monitoring feed only (no audio).
private final class MonitorClipWriter {
    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    let adaptor: AVAssetWriterInputPixelBufferAdaptor
    let width: Int, height: Int
    let url: URL
    private var firstFrameAt: CFTimeInterval?
    var onFailure: ((Error)->Void)?
    private var reportedFailure=false
    let queue=DispatchQueue(label:"framepilot.clipwriter")
    var lastTime=CMTime.invalid
    private let gate=NSLock()
    private var inFlight=false
    private var finishing=false
    init(width:Int,height:Int) throws {
        self.width=max(2,width & ~1);self.height=max(2,height & ~1)
        let folder=FileManager.default.urls(for:.documentDirectory,in:.userDomainMask).first!.appendingPathComponent("MonitorClips")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        url=folder.appendingPathComponent("FramePilot-\(UUID().uuidString.prefix(8)).mp4")
        writer=try AVAssetWriter(outputURL:url,fileType:.mp4)
        input=AVAssetWriterInput(mediaType:.video,outputSettings:[AVVideoCodecKey:AVVideoCodecType.h264,AVVideoWidthKey:self.width,AVVideoHeightKey:self.height])
        input.expectsMediaDataInRealTime=true
        adaptor=AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:[
            kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String:self.width,kCVPixelBufferHeightKey as String:self.height,
            kCVPixelBufferIOSurfacePropertiesKey as String:[:]
        ])
        guard writer.canAdd(input) else {throw MonitorMathError.malformed("Видеоэнкодер недоступен.")}
        writer.add(input)
        guard writer.startWriting() else {throw writer.error ?? MonitorMathError.malformed("Не удалось начать запись.")}
        writer.startSession(atSourceTime:.zero)
    }
    private func reportFailure(_ error:Error){
        guard !reportedFailure else{return};reportedFailure=true;onFailure?(error)
    }
    func append(_ image:UIImage) {
        guard let cg=image.cgImage else{return}
        let capturedAt=CACurrentMediaTime()
        gate.lock()
        if inFlight || finishing {gate.unlock();return}
        inFlight=true;gate.unlock()
        queue.async {
            defer {self.gate.lock();self.inFlight=false;self.gate.unlock()}
            if self.writer.status != .writing {
                self.reportFailure(self.writer.error ?? MonitorMathError.malformed("Видеоэнкодер остановился."));return
            }
            let time=CMTime(seconds:max(0,capturedAt-(self.firstFrameAt ?? capturedAt)),preferredTimescale:600)
            guard self.input.isReadyForMoreMediaData,
                  (!self.lastTime.isValid || time > self.lastTime),
                  let pool=self.adaptor.pixelBufferPool else{return}
            var pixel:CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault,pool,&pixel)==kCVReturnSuccess,let p=pixel else{return}
            CVPixelBufferLockBaseAddress(p,[])
            defer{CVPixelBufferUnlockBaseAddress(p,[])}
            guard let ctx=CGContext(data:CVPixelBufferGetBaseAddress(p),width:self.width,height:self.height,bitsPerComponent:8,bytesPerRow:CVPixelBufferGetBytesPerRow(p),space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedFirst.rawValue|CGBitmapInfo.byteOrder32Little.rawValue) else{return}
            ctx.draw(cg,in:CGRect(x:0,y:0,width:self.width,height:self.height))
            if self.adaptor.append(p,withPresentationTime:time) {
                if self.firstFrameAt == nil { self.firstFrameAt=capturedAt }
                self.lastTime=time
            } else if let failure=self.writer.error {
                self.reportFailure(failure)
            }
        }
    }
    func cancel() {
        gate.lock();finishing=true;gate.unlock()
        queue.async {
            self.writer.cancelWriting()
            try? FileManager.default.removeItem(at:self.url)
        }
    }
    func finish(_ completion:@escaping(Result<(url:URL,videoStart:CFTimeInterval),Error>)->Void) {
        gate.lock();finishing=true;gate.unlock()
        queue.async {
            guard self.writer.status == .writing,let origin=self.firstFrameAt else {
                let error=self.writer.error ?? MonitorMathError.malformed("В клип не попали кадры.")
                if self.writer.status == .writing || self.writer.status == .unknown {self.writer.cancelWriting()}
                if self.firstFrameAt == nil {try? FileManager.default.removeItem(at:self.url)}
                completion(.failure(error));return
            }
            self.input.markAsFinished()
            self.writer.finishWriting {
                if self.writer.status == .completed {completion(.success((url:self.url,videoStart:origin)))}
                else {completion(.failure(self.writer.error ?? MonitorMathError.malformed("Не удалось сохранить клип.")))}
            }
        }
    }
}

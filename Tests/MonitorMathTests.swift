import Foundation

@main struct MonitorMathTests {
    static func main() throws {
        var count=0
        func check(_ condition: @autoclosure ()->Bool,_ name:String) {
            guard condition() else { fatalError("FAIL: \(name)") }
            count += 1
        }
        let base="""
        TITLE "Identity"
        LUT_3D_SIZE 2
        DOMAIN_MIN 0 0 0
        DOMAIN_MAX 1 1 1
        0 0 0
        1 0 0
        0 1 0
        1 1 0
        0 0 1
        1 0 1
        0 1 1
        1 1 1
        """
        // Clip preference restoration: only existing app-created regular files
        // inside the dedicated directory may be returned. No media decoding required.
        let fm=FileManager.default
        let clips=fm.temporaryDirectory.appendingPathComponent("FramePilot-persistence-tests-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:clips,withIntermediateDirectories:true)
        defer {try? fm.removeItem(at:clips)}
        let clipName="FramePilot-1234ABCD.mp4",audioName="FramePilot-1234ABCD.audio.mp4"
        let clip=clips.appendingPathComponent(clipName),audio=clips.appendingPathComponent(audioName)
        try Data([1]).write(to:clip);try Data([2]).write(to:audio)
        check(MonitorClipPersistence.resolve(clipName,in:clips)?.standardizedFileURL==clip.standardizedFileURL,"restore silent clip filename")
        check(MonitorClipPersistence.resolve(audioName,in:clips)?.standardizedFileURL==audio.standardizedFileURL,"restore muxed clip filename")
        for invalid in ["", "other.mp4","FramePilot-1234ABCD.m4a","../"+clipName,
                        "FramePilot-folder/../"+clipName,"FramePilot-parent\\\\child.mp4",
                        "FramePilot-control\u{000A}.mp4","FramePilot-missing.mp4",
                        "FramePilot-"+String(repeating:"A",count:129)+".mp4"] {
            check(MonitorClipPersistence.resolve(invalid,in:clips)==nil,"reject invalid or missing clip preference")
        }
        let directoryName="FramePilot-folder.mp4"
        try fm.createDirectory(at:clips.appendingPathComponent(directoryName),withIntermediateDirectories:true)
        check(MonitorClipPersistence.resolve(directoryName,in:clips)==nil,"reject directory posing as clip")
        let symlinkName="FramePilot-symlink.mp4"
        try fm.createSymbolicLink(at:clips.appendingPathComponent(symlinkName),withDestinationURL:clip)
        check(MonitorClipPersistence.resolve(symlinkName,in:clips)==nil,"reject symlink posing as clip")
        try fm.removeItem(at:clip)
        check(MonitorClipPersistence.resolve(clipName,in:clips)==nil,"removed clip no longer restored")
        check(MonitorClipPersistence.resolve(audioName,in:clips) != nil,"other saved clip remains untouched")

        let cube=try CubeLUT.parse(base)
        check(cube.size==2 && cube.rgba.count==32,"identity size and RGBA")
        check(cube.title=="Identity" && cube.rgba[4]==1 && cube.rgba[8]==0 && cube.rgba[9]==1,"red fastest order")
        for (i,bad) in [base.replacingOccurrences(of:"LUT_3D_SIZE 2",with:"LUT_3D_SIZE 1"),base.replacingOccurrences(of:"1 1 1\n",with:""), base+"\n0 0 0",base.replacingOccurrences(of:"DOMAIN_MAX 1 1 1",with:"DOMAIN_MAX 0 1 1"),base.replacingOccurrences(of:"1 0 0",with:"nan 0 0"),base.replacingOccurrences(of:"1 0 0",with:"inf 0 0"),"LUT_1D_SIZE 2\n0 0 0\n1 1 1",base.replacingOccurrences(of:"LUT_3D_SIZE 2",with:"LUT_3D_SIZE 66"),base.replacingOccurrences(of:"1 0 0",with:"900 0 0"),base+"\nDOMAIN_MIN 0 0 0"].enumerated() {
            do { _=try CubeLUT.parse(bad);fatalError("malformed accepted \(i)") } catch {count += 1}
        }
        let inputRange=base.replacingOccurrences(of:"DOMAIN_MIN 0 0 0\nDOMAIN_MAX 1 1 1",with:"LUT_3D_INPUT_RANGE -0.5 1.5")
        let ranged=try CubeLUT.parse(inputRange);check(ranged.domainMin==[-0.5,-0.5,-0.5] && ranged.domainMax==[1.5,1.5,1.5],"Resolve input range")
        let bom=try CubeLUT.parse("\u{FEFF}"+base);check(bom.size==2,"UTF8 BOM")
        let chroma=MonitorMath.chromaCube(size:2,threshold:0.2)
        check(chroma.count==32,"chroma cube size")
        check(chroma[3]==1 && chroma[11]==0 && chroma[7]==1,"chroma color key alpha")
        let n=65
        var big=[Float]();big.reserveCapacity(n*n*n*4)
        for b in 0..<n {for g in 0..<n {for r in 0..<n {big += [Float(r)/64,Float(g)/64,Float(b)/64,1]}}}
        let hi=CubeLUT(title:"Identity 65",size:65,domainMin:[0,0,0],domainMax:[1,1,1],rgba:big)
        let reduced=hi.resampled(size:33);check(reduced.size==33 && reduced.rgba.count==33*33*33*4,"65 point resample")
        for (r,g,b) in [(0,0,0),(32,32,32),(13,8,31),(1,24,17)]{
            let i=((b*33+g)*33+r)*4
            check(abs(reduced.rgba[i]-Float(r)/32)<0.00001 && abs(reduced.rgba[i+1]-Float(g)/32)<0.00001 && abs(reduced.rgba[i+2]-Float(b)/32)<0.00001,"trilinear identity")
        }
        let black=try RGBFrame(width:8,height:8,rgba:Array(repeating:[UInt8(0),0,0,255],count:64).flatMap{$0})
        let white=try RGBFrame(width:8,height:8,rgba:Array(repeating:UInt8(255),count:256))
        check(black.luma(0)==0 && white.luma(0)>0.999,"luma endpoints")
        check(MonitorMath.histogram(black).allSatisfy{$0[0]==64},"black histogram")
        check(MonitorMath.histogram(white).allSatisfy{$0[255]==64},"white histogram")
        var s=MonitorSettings()
        let noOverlay=try MonitorMath.overlay(black,settings:s);check(noOverlay==nil,"disabled overlay")
        s.zebra=true;s.zebraLow=90;s.zebraHigh=100
        let z=try MonitorMath.overlay(white,settings:s)!
        let nz=try MonitorMath.overlay(black,settings:s)!
        check(z.rgba.enumerated().filter{$0.offset%4==3 && $0.element>0}.count==32,"zebra white 50% hatch")
        check(nz.rgba.enumerated().filter{$0.offset%4==3 && $0.element>0}.isEmpty,"zebra no shadow false positive")
        s.zebra=false;s.falseColor=true
        let fc=try MonitorMath.overlay(black,settings:s)!
        check(fc.rgba[0]==131 && fc.rgba[3]==255,"false color shadow")
        s.falseColor=false;s.peaking=true
        let p=try MonitorMath.overlay(white,settings:s)!
        check(p.rgba.allSatisfy{$0==0},"flat image no peaking")
        var edge=[UInt8]();for _ in 0..<8 {for x in 0..<8 {let n:UInt8=x<4 ? 0:255;edge += [n,n,n,255]}}
        let ef=try RGBFrame(width:8,height:8,rgba:edge)
        let pe=try MonitorMath.overlay(ef,settings:s)!
        check(pe.rgba.enumerated().contains{$0.offset%4==3 && $0.element>0},"edge peaking")
        for kind in ScopeKind.allCases {
            let output=try MonitorMath.scope(ef,kind:kind,width:64,height:64)
            check(kind == .off ? output==nil : output?.rgba.count == 64*64*4,"scope size: \(kind)")
        }
        var state:UInt64=0x5EED
        func random(_ bound:Int)->Int {state=state &* 6364136223846793005 &+ 1;return Int((state>>32)%UInt64(bound))}
        for _ in 0..<180 {
            let w=random(40)+1,h=random(32)+1
            var rgb=[UInt8]();for _ in 0..<w*h {rgb += [UInt8(random(256)),UInt8(random(256)),UInt8(random(256)),255]}
            let f=try RGBFrame(width:w,height:h,rgba:rgb)
            check(MonitorMath.histogram(f).allSatisfy{$0.reduce(0,+)==w*h},"histogram conservation")
            s.zebra=random(2)==0;s.falseColor=random(2)==0;s.peaking=random(2)==0
            s.zebraLow=Double(random(200))-50;s.zebraHigh=Double(random(200))-50
            s.peakingThreshold=random(3)==0 ? Double.nan:Double(random(100))/100
            let o=try MonitorMath.overlay(f,settings:s)
            check(o==nil || o!.rgba.count==rgb.count,"overlay dimensions")
            let mode=ScopeKind.allCases[random(ScopeKind.allCases.count)]
            let scope=try MonitorMath.scope(f,kind:mode,width:64,height:48)
            check(scope==nil || scope!.rgba.count==64*48*4,"scope fuzz")
        }
        let w=480,h=270;var raw=[UInt8]();raw.reserveCapacity(w*h*4)
        for y in 0..<h {for x in 0..<w {raw += [UInt8(x%256),UInt8(y%256),UInt8((x+y)%256),255]}}
        let frame=try RGBFrame(width:w,height:h,rgba:raw)
        s=MonitorSettings();s.zebra=true;s.peaking=true;s.falseColor=true
        let begin=Date()
        for _ in 0..<10 { _=try MonitorMath.overlay(frame,settings:s);_=try MonitorMath.scope(frame,kind:.rgbParade) }
        let ms=Date().timeIntervalSince(begin)*100
        print("PASS \(count) assertions; 180 deterministic fuzz cases. Linux CPU sample overlay + RGB parade average \(String(format:"%.2f",ms)) ms at 480x270. Not iPhone GPU/FPS.")
    }
}

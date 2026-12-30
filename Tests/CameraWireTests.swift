import Foundation
@main struct CameraWireTests{
    static var checks=0
    static func equal<T:Equatable>(_ a:T,_ b:T,_ name:String){precondition(a==b,name);checks+=1}
    static func fails(_ name:String,_ block:()throws->Void){do{try block();fatalError(name)}catch{checks+=1}}
    static func main()throws{
        // Original Sony Smartphone Connection PTP/IP sequence: identity
        // before opening a session, OpenSession tx0, then fresh command IDs.
        var mobileClock=CameraIPWire.TransactionClock()
        let mobileOps:[UInt16]=[0x1001,0x1002,0x9201,0x9201,0x9202,0x9201,0x9209]
        let sequence=mobileOps.map{mobileClock.next(operation:$0,smartphone:true)}
        equal(sequence,[1,0,1,2,3,4,5],"smartphone OpenSession resets PTP/IP transaction")
        let sessionRequest=try CameraIPWire.request(0x1002,tx:sequence[1],params:[1],outbound:false)
        equal(sessionRequest.fpUInt(12,bytes:2),UInt64(0x1002),"OpenSession opcode")
        equal(sessionRequest.fpUInt(14,bytes:4),UInt64(0),"OpenSession transaction zero")
        equal(sessionRequest.fpUInt(18,bytes:4),UInt64(1),"OpenSession session ID")
        var desktopClock=CameraIPWire.TransactionClock()
        equal(desktopClock.next(operation:0x1002,smartphone:false),1,"preserve PC Remote transaction numbering")
        equal(desktopClock.next(operation:0x1001,smartphone:false),2,"preserve PC Remote sequence")
        let secret="http://192.168.122.1/liveviewstream?token=SECRET"
        let networkError=NSError(domain:NSURLErrorDomain,code:-1001,userInfo:[NSLocalizedDescriptionKey:secret])
        let unknown=NSError(domain:secret,code:1,userInfo:[NSLocalizedDescriptionKey:secret])
        equal(CameraMobileDiagnostic.report(stage:.identity,error:CameraWireError.rejected(0x2005)).contains("PTP-0x2005"),true,"PTP error code retained")
        equal(CameraMobileDiagnostic.report(stage:.commandTCP,error:CameraMobileDiagnostic.Failure.localNetworkDenied).contains("LOCAL-DENIED"),true,"local permission distinguished")
        equal(CameraMobileDiagnostic.report(stage:.http,error:networkError).contains(secret),false,"URLSession description redacted")
        equal(CameraMobileDiagnostic.report(stage:.http,error:unknown).contains(secret),false,"unknown domain redacted")
        equal(CameraMobileDiagnostic.report(stage:.http,error:CameraMobileDiagnostic.Failure.frameEnvelope).hasPrefix("[W15]"),true,"frame parsing stage")
        equal(CameraMobileDiagnostic.report(stage:.stream,error:CameraMobileDiagnostic.Failure.httpStatus(401)).contains("HTTP-401"),true,"HTTP status retained")
        let cmd=CameraWire.command(0x1009,params:[0xFFFFC002])
        equal(Array(cmd),[16,0,0,0,1,0,9,16,0,0,0,0,2,192,255,255],"liveview command framing")
        let response=Data([12,0,0,0,3,0,1,32,1,0,0,0])
        equal(try CameraWire.responseCode(response),0x2001,"PTP response")
        fails("truncated response"){_ = try CameraWire.responseCode(response.prefix(9))}
        var info=Data();info.fpAppendLE(UInt16(300));info.fpAppendLE(UInt32(1));info.fpAppendLE(UInt16(0xD221));info.fpAppendLE(UInt32(3))
        [UInt16(0xD2C1),0xD2C2,0xD2E4].forEach{info.fpAppendLE($0)}
        equal(try CameraWire.controlCodes(info),Set([0xD2C1,0xD2C2,0xD2E4]),"advertised controls")
        fails("bad controls length"){_ = try CameraWire.controlCodes(info.dropLast(1))}
        var props=Data();props.fpAppendLE(UInt32(2));props.fpAppendLE(UInt32(0))
        // v3 ISO property: UINT32, writable and enabled; default/current, factory enum/current enum.
        props.fpAppendLE(UInt16(0xD21E));props.fpAppendLE(UInt16(6));props.append(contentsOf:[1,1])
        props.fpAppendLE(UInt32(100));props.fpAppendLE(UInt32(800));props.append(2)
        props.fpAppendLE(UInt16(3));[UInt32(100),400,800].forEach{props.fpAppendLE($0)}
        props.fpAppendLE(UInt16(2));[UInt32(400),800].forEach{props.fpAppendLE($0)}
        // read-only battery
        props.fpAppendLE(UInt16(0xD218));props.fpAppendLE(UInt16(2));props.append(contentsOf:[0,2,100,81,0])
        let parsed=try CameraWire.properties(props)
        equal(parsed.count,2,"property count");equal(parsed[0].value,800,"ISO")
        equal(parsed[0].options,[400,800],"current enum");equal(parsed[0].writable,true,"ISO permission")
        equal(parsed[1].displayValue,"81%","battery display");equal(parsed[1].writable,false,"read-only battery")
        fails("truncated descriptor"){_ = try CameraWire.properties(props.dropLast())}
        fails("invalid integer width"){_ = try CameraWire.bytes(4,65536)}
        equal(try CameraWire.touchPosition(0.25,0.25),UInt32(160<<16|120),"touch position")
        fails("out-of-bounds touch"){_ = try CameraWire.touchPosition(-1,0.3)}
        fails("NaN touch"){_ = try CameraWire.touchPosition(.nan,0)}
        equal(Array(try CameraWire.focusNudge(-3)),[0xfd,0xff],"signed focus steps")
        fails("unsupported MF step"){_ = try CameraWire.focusNudge(5)}
        let jpeg=Data([0xff,0xd8,0xff,0xe0,0,1,2,3,0xff,0xd9])
        var object=Data();object.fpAppendLE(UInt32(16));object.fpAppendLE(UInt32(jpeg.count));object.append(Data(repeating:0,count:8));object.append(jpeg);object.append(Data(repeating:0,count:4))
        equal(CameraWire.jpeg(object),jpeg,"wrapped Sony JPEG")
        equal(CameraWire.jpeg(jpeg),jpeg,"raw JPEG")
        equal(CameraWire.jpeg(Data([0xff,0xd8,0xff,0xe0,0,1])),nil,"incomplete JPEG")
        func ptpString(_ s:String)->Data{
            var d=Data([UInt8(s.utf16.count+1)]);s.utf16.forEach{d.fpAppendLE($0)};d.fpAppendLE(UInt16(0));return d
        }
        // Original ZV-E10 smartphone D278 HTTP stream envelope.
        let cameraURL=try CameraSmartphoneWire.url("http://localhost:60152/liveviewstream?token=abc",cameraHost:"192.168.122.1")
        equal(cameraURL.absoluteString,"http://192.168.122.1:60152/liveviewstream?token=abc","D278 localhost rebinding")
        equal(try CameraSmartphoneWire.url("http://192.168.122.1:60152/liveviewstream",cameraHost:"192.168.122.1").host,"192.168.122.1","D278 exact camera address")
        for raw in ["https://localhost:60152/liveviewstream","http://example.com:60152/liveviewstream","http://localhost/liveviewstream","http://user@localhost:60152/liveviewstream","http://localhost:60152/other","http://localhost:60152/liveviewstream#x"] {
            fails("D278 rejects mismatched endpoint"){_ = try CameraSmartphoneWire.url(raw,cameraHost:"192.168.122.1")}
        }
        var packet=Data();[UInt32(16),UInt32(jpeg.count),UInt32(16+jpeg.count),UInt32(4)].forEach{packet.fpAppendLE($0)}
        packet.append(jpeg);packet.append(contentsOf:[1,2,3,4])
        var decoder=CameraSmartphoneWire.Decoder()
        equal(try decoder.append(packet.prefix(11)),nil,"D278 partial header")
        equal(try decoder.append(packet.dropFirst(11).prefix(9)),nil,"D278 partial payload")
        equal(try decoder.append(packet.dropFirst(20)),jpeg,"D278 complete image and trailing metadata")
        equal(try decoder.append(packet+packet),jpeg,"D278 keeps latest frame")
        // A coalesced network chunk can carry a large number of complete frames.
        // Confirm only the newest is returned and a fragmented tail remains intact.
        var lastJPEG=jpeg;lastJPEG[lastJPEG.startIndex+5]=0x42
        var lastPacket=Data()
        [UInt32(16),UInt32(lastJPEG.count),UInt32(0),UInt32(0)].forEach{lastPacket.fpAppendLE($0)}
        lastPacket.append(lastJPEG)
        var coalesced=Data();coalesced.reserveCapacity(packet.count*32768+lastPacket.count+11)
        for _ in 0..<32768{coalesced.append(packet)}
        coalesced.append(lastPacket);coalesced.append(packet.prefix(11))
        var bulkDecoder=CameraSmartphoneWire.Decoder()
        equal(try bulkDecoder.append(coalesced),lastJPEG,"D278 large coalesced chunk newest complete image")
        equal(try bulkDecoder.append(packet.dropFirst(11)),jpeg,"D278 incomplete tail preserved after compaction")
        // A Sony frame's announced image slice may include trailing bytes.
        // Consume those bytes but preserve the exact JPEG and frame boundary.
        let padded=jpeg+Data(repeating:0,count:31)
        var paddedPacket=Data();[UInt32(16),UInt32(padded.count),UInt32.max,0].forEach{paddedPacket.fpAppendLE($0)}
        paddedPacket.append(padded)
        var paddedDecoder=CameraSmartphoneWire.Decoder()
        equal(try paddedDecoder.append(paddedPacket.prefix(21)),nil,"D278 padded partial frame")
        equal(paddedDecoder.hasPartialFrame,true,"D278 partial frame indication")
        equal(try paddedDecoder.append(paddedPacket.dropFirst(21)),jpeg,"D278 trailing image padding trimmed")
        equal(paddedDecoder.hasPartialFrame,false,"D278 complete frame indication")
        equal(try paddedDecoder.append(paddedPacket+packet),jpeg,"D278 padded frame and next envelope")
        // A valid envelope may have an arbitrary meta offset with zero meta length.
        // The metadata must not be used to find EOI of a truncated image.
        let truncated=Data(jpeg.dropLast(2))
        var invalidEnd=Data();[UInt32(16),UInt32(truncated.count),UInt32(16+truncated.count),UInt32(2)].forEach{invalidEnd.fpAppendLE($0)}
        invalidEnd.append(truncated);invalidEnd.append(contentsOf:[0xff,0xd9])
        do{
            var d=CameraSmartphoneWire.Decoder();_ = try d.append(invalidEnd)
            fatalError("must not scan EOI in metadata")
        }catch CameraSmartphoneWire.FrameFailure.eoi{checks+=1}
        var wrongSOI=Data();[UInt32(16),UInt32(4),0,0].forEach{wrongSOI.fpAppendLE($0)}
        wrongSOI.append(contentsOf:[0,0,0xff,0xd9])
        do{
            var d=CameraSmartphoneWire.Decoder();_ = try d.append(wrongSOI)
            fatalError("must reject bad SOI")
        }catch CameraSmartphoneWire.FrameFailure.soi{checks+=1}
        equal(CameraMobileDiagnostic.report(stage:.http,error:CameraMobileDiagnostic.Failure.frameDetail(.eoi)).contains("FRAME-JPEG-EOI"),true,"D278 safe detail")
        var overlap=Data();[UInt32(16),UInt32(jpeg.count),UInt32(17),UInt32(4)].forEach{overlap.fpAppendLE($0)}
        fails("D278 overlapping metadata"){var d=CameraSmartphoneWire.Decoder();_ = try d.append(overlap)}
        var huge=Data();[UInt32(16),UInt32.max,0,0].forEach{huge.fpAppendLE($0)}
        fails("D278 oversized announced frame"){var d=CameraSmartphoneWire.Decoder();_ = try d.append(huge)}
        var d278=Data();d278.fpAppendLE(UInt32(1));d278.fpAppendLE(UInt32(0));d278.fpAppendLE(UInt16(0xD278));d278.fpAppendLE(UInt16(0xFFFF))
        d278.append(contentsOf:[0,1]);d278.append(ptpString(""));d278.append(ptpString("http://localhost:60152/liveviewstream"));d278.append(0)
        equal(try CameraWire.properties(d278,version:200).first?.textValue,"http://localhost:60152/liveviewstream","D278 string descriptor")
        var device=Data();device.fpAppendLE(UInt16(100));device.fpAppendLE(UInt32(0x11));device.fpAppendLE(UInt16(100));device.append(ptpString("Sony PTP Extensions"));device.fpAppendLE(UInt16(0))
        device.fpAppendLE(UInt32(1));device.fpAppendLE(UInt16(0x1001))
        for _ in 0..<4{device.fpAppendLE(UInt32(0))}
        let identityPrefix=device
        device.append(ptpString("Sony Corporation"));let deviceBase=device;device.append(ptpString("ZV-E10"))
        equal(try CameraWire.deviceInfo(device).model,"ZV-E10","identity gates operations")
        for model in ["ZV-E10M2","ZV-E10 II","SONY ZV-E10M2","ILCE-6400","ZV-E1","ZV-1"]{
            var wrong=deviceBase;wrong.append(ptpString(model));let rejected=wrong
            fails("do not control other Sony model: "+model){_ = try CameraWire.deviceInfo(rejected)}
        }
        for model in ["ZV E10","ZVE10","  sony ZV-E10  "]{
            var accepted=deviceBase;accepted.append(ptpString(model))
            equal(try CameraWire.deviceInfo(accepted).model,model,"first-generation spelling")
        }
        var nonSony=identityPrefix;nonSony.append(ptpString("Other Sony-compatible"));nonSony.append(ptpString("ZV-E10"))
        fails("reject non-Sony manufacturer"){_ = try CameraWire.deviceInfo(nonSony)}
        let req=try CameraIPWire.request(0x1009,tx:8,params:[0xFFFFC002],outbound:false)
        equal(try CameraIPWire.header(req).type,6,"network command header");equal(req.fpUInt(14,bytes:4),8,"network transaction")
        fails("invalid packet len"){_ = try CameraIPWire.header(Data([7,0,0,0,6,0,0,0]))}
        var st=Data();st.fpAppendLE(UInt32(8));st.fpAppendLE(UInt64(4))
        var d1=Data();d1.fpAppendLE(UInt32(8));d1.append(contentsOf:[0xff,0xd8])
        var d2=Data();d2.fpAppendLE(UInt32(8));d2.append(contentsOf:[0xff,0xd9])
        var resp=Data();resp.fpAppendLE(UInt16(0x2001));resp.fpAppendLE(UInt32(8))
        var tx=CameraIPWire.Accumulator(tx:8)
        equal(try tx.consume(type:9,body:st),nil,"start data")
        equal(try tx.consume(type:10,body:d1),nil,"data segment")
        equal(try tx.consume(type:12,body:d2),nil,"end data")
        equal(try tx.consume(type:7,body:resp),0x2001,"validated network response")
        equal(Array(tx.data),[0xff,0xd8,0xff,0xd9],"network fragments joined")
        fails("duplicate response"){_ = try tx.consume(type:7,body:resp)}
        fails("wrong transaction"){var x=CameraIPWire.Accumulator(tx:9);_ = try x.consume(type:9,body:st)}
        fails("premature success"){var x=CameraIPWire.Accumulator(tx:8);_ = try x.consume(type:9,body:st);_ = try x.consume(type:7,body:resp)}
        // Original ZV-E10, firmware 2.00, physical capture in gphoto2 issue #477.
        // Fixture contains only SDIO ExtInfo/Properties payload, never image/serial bytes.
        func hexFixture(_ name:String)throws->Data{
            let path=URL(fileURLWithPath:#filePath).deletingLastPathComponent().appendingPathComponent("Fixtures").appendingPathComponent(name)
            let hex=try String(contentsOf:path,encoding:.utf8).trimmingCharacters(in:.whitespacesAndNewlines)
            var bytes=[UInt8](),i=hex.startIndex
            while i<hex.endIndex{let end=hex.index(i,offsetBy:2);guard let b=UInt8(hex[i..<end],radix:16) else{throw CameraWireError.malformed};bytes.append(b);i=end}
            return Data(bytes)
        }
        let realInfo=try hexFixture("zve10-v200-ext-info.hex")
        let realControls=try CameraWire.controlCodes(realInfo)
        equal(realControls.count,16,"real ZV-E10 advertised controls")
        equal(realControls.contains(0xD2C1),true,"real camera half-press")
        equal(realControls.contains(0xD2E4),false,"camera does not advertise remote touch in v200")
        let realProps=try CameraWire.properties(hexFixture("zve10-v200-properties.hex"),version:200)
        let actual=Dictionary(realProps.map{($0.code,$0)},uniquingKeysWith:{_,new in new})
        equal(actual[0x5007]?.value,560,"real camera aperture")
        equal(actual[0xD218]?.value,49,"real camera battery")
        equal(actual[0xD20D]?.value,0x000100FA,"real camera shutter")
        equal(actual[0x5005]?.writable,false,"legacy protocol writes conservatively disabled")
        var embedded=Data([0x99,0x88]);var announced=Data();announced.fpAppendLE(UInt32(8));announced.fpAppendLE(UInt32(jpeg.count));announced.append(jpeg);embedded.append(announced)
        equal(CameraWire.jpeg(embedded.dropFirst(2)),jpeg,"JPEG announced bounds work for nonzero Data indices")
        // Truncate the actual capture at every offset; parsers must fail closed or return a bounded result.
        let actualPayload=try hexFixture("zve10-v200-properties.hex")
        var safeTruncated=0
        for n in 0..<actualPayload.count {
            do{let result=try CameraWire.properties(actualPayload.prefix(n),version:200);precondition(result.count<=4096)}catch{}
            safeTruncated+=1
        }
        var state:UInt64=0x5EED
        func random(_ max:Int)->Int{state=state &* 6364136223846793005 &+ 1;return Int((state>>32)%UInt64(max))}
        var fuzz=0
        for _ in 0..<5000 {
            let bytes=Data((0..<random(256)).map{_ in UInt8(random(256))})
            do{_ = try CameraWire.properties(bytes)}catch{}
            do{_ = try CameraWire.controlCodes(bytes)}catch{}
            do{_ = try CameraWire.responseCode(bytes)}catch{}
            do{_ = try CameraIPWire.header(bytes)}catch{}
            do{_ = try CameraWire.deviceInfo(bytes)}catch{}
            _=CameraWire.jpeg(bytes);fuzz+=1
        }
        print("PASS: \(safeTruncated) truncated real descriptor payloads + \(fuzz) malformed deterministic packets without process crash")
        print("Physical ZV-E10 capture replay: 172-byte capabilities, 1,866-byte properties, \(realProps.count) monitor descriptors.")
        print("PASS: \(checks) real Swift protocol/validation fixtures")
    }
}

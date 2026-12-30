import Foundation

// Sony PTP protocol structure independently implemented from public protocol observations.
// References: CrCmd.DPCC.ios (Apache-2.0), https://github.com/sohtamei/CrCmd.DPCC.ios
// ZV-E10 USB protocol observations: https://github.com/peiyuanix/zv-e10-monitor-control-patcher/blob/master/docs/en/01-how-it-works.md
enum CameraWireError: LocalizedError {
    case malformed, disconnected, timeout, unsupported, rejected(UInt16), busy
    var errorDescription: String? {
        switch self {
        case .malformed: return "Некорректный ответ камеры"
        case .disconnected: return "Камера отключена"
        case .timeout: return "Камера не ответила вовремя"
        case .unsupported: return "Камера не поддерживает эту команду в текущем режиме"
        case .rejected(let code): return String(format:"Камера отклонила команду (0x%04X)",code)
        case .busy: return "Камера занята"
        }
    }
}

struct CameraProperty: Identifiable, Equatable {
    let code: UInt16
    let name: String
    let value: UInt64
    let options: [UInt64]
    let writable: Bool
    let dataType: UInt16
    var textValue: String? = nil
    var id: UInt16 { code }
    var displayValue: String { label(for: value) }
    func label(for v: UInt64) -> String {
        switch code {
        case 0xD21E:
            let base = v & 0x00FF_FFFF
            return base == 0xFF_FFFF || base == 0 ? "AUTO" : String(base)
        case 0x5007:
            if v == 0xffff || v == 0 { return "—" }
            return String(format: "f/%.1f", Double(v)/100)
        case 0xD20D:
            let n = (v >> 16) & 0xffff
            let d = v & 0xffff
            if n == 0 && d == 0 { return "BULB" }
            if d == 0 { return "—" }
            return n == 1 && d > 1 ? "1/\(d)" : String(format: "%.2g″",Double(n)/Double(d))
        case 0x5010:
            return String(format:"%+.1f EV",Double(Int16(bitPattern:UInt16(truncatingIfNeeded:v)))/1000)
        case 0xD218, 0xD204: return v <= 100 ? "\(v)%" : "—"
        case 0xD20F: return "\(v) K"
        case 0x5005:
            let labels:[UInt64:String]=[2:"Авто",4:"Солнце",5:"Лампы",6:"Люминесцентный",7:"Вспышка",0x8010:"Облачно",0x8011:"Тень",0x8012:"Температура"];return labels[v] ?? String(format:"0x%04llX",v)
        case 0x500A:
            let labels:[UInt64:String]=[1:"MF",2:"AF-S",0x8004:"AF-C",0x8005:"DMF",0x8006:"AF-A"];return labels[v] ?? String(format:"0x%04llX",v)
        default: return String(v)
        }
    }
}

extension Data {
    mutating func fpAppendLE<T: FixedWidthInteger>(_ x: T) {
        var le = x.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
    func fpUInt(_ offset: Int, bytes: Int) -> UInt64? {
        guard bytes >= 1, bytes <= 8, offset >= 0, offset <= count, bytes <= count-offset else { return nil }
        return (0..<bytes).reduce(UInt64(0)) { $0 | (UInt64(self[self.startIndex+offset+$1]) << (8*$1)) }
    }
}

struct CameraCursor {
    let data: Data
    var offset = 0
    mutating func u(_ width: Int) throws -> UInt64 {
        guard let value = data.fpUInt(offset,bytes:width) else { throw CameraWireError.malformed }
        offset += width
        return value
    }
    mutating func skip(_ n: Int) throws {
        guard n >= 0, offset <= data.count, n <= data.count-offset else { throw CameraWireError.malformed }
        offset += n
    }
    mutating func ptpString(terminated:Bool=true)throws->String{
        let n=Int(try u(1));if n==0{return ""}
        var units=[UInt16]();for _ in 0..<n{units.append(UInt16(try u(2)))}
        if units.last==0{units.removeLast()}
        else if terminated{throw CameraWireError.malformed}
        return String(decoding:units,as:UTF16.self)
    }
    mutating func ptpArray16()throws->[UInt16]{
        let n=Int(try u(4));guard n<=65536,n*2<=data.count-offset else{throw CameraWireError.malformed}
        return try (0..<n).map{_ in UInt16(try u(2))}
    }
    mutating func typed(_ type: UInt16) throws -> UInt64? {
        if let n = CameraWire.width(type) { return try u(n) }
        if type == 0xFFFF {
            let count = Int(try u(1)); try skip(count*2); return nil
        }
        if type == 9 || type == 10 { try skip(16); return nil }
        if (type & 0x4000) != 0 {
            let count = Int(try u(4)), base = type & ~0x4000
            guard count <= 100_000 else { throw CameraWireError.malformed }
            if let n = CameraWire.width(base) { try skip(count*n); return nil }
            if base == 9 || base == 10 { try skip(count*16); return nil }
        }
        throw CameraWireError.malformed
    }
}

enum CameraWire {
    static let names: [UInt16:String] = [0x5005:"Баланс белого",0x5007:"Диафрагма",0x500A:"Фокус",0x5010:"Экспокоррекция",0xD20D:"Выдержка",0xD21E:"ISO",0xD218:"Батарея",0xD204:"Батарея",0xD20F:"Температура WB",0xD21D:"Запись",0xD221:"Live View",0xD215:"Файл",0xD213:"Индикация фокуса",0xD25A:"Управление",0xD222:"Сохранение фото",0xD284:"Touch AF",0xD278:"HTTP Live View"]
    static let userCodes: Set<UInt16> = [0x5005,0x5007,0x500A,0x5010,0xD20D,0xD21E,0xD20F]
    static func width(_ t: UInt16) -> Int? {
        switch t { case 1,2:return 1;case 3,4:return 2;case 5,6:return 4;case 7,8:return 8;default:return nil }
    }
    static func command(_ op:UInt16, params:[UInt32], transaction:UInt32=0) -> Data {
        precondition(params.count <= 5)
        var d=Data();d.fpAppendLE(UInt32(12+4*params.count));d.fpAppendLE(UInt16(1));d.fpAppendLE(op);d.fpAppendLE(transaction)
        params.forEach { d.fpAppendLE($0) };return d
    }
    static func responseCode(_ data:Data) throws -> UInt16 {
        guard let n=data.fpUInt(0,bytes:4),n >= 12,n <= data.count,
              data.fpUInt(4,bytes:2)==3,let c=data.fpUInt(6,bytes:2) else { throw CameraWireError.malformed }
        return UInt16(c)
    }
    static func bytes(_ type:UInt16,_ value:UInt64) throws -> Data {
        guard let n=width(type),n == 8 || value < (UInt64(1) << (n*8)) else { throw CameraWireError.unsupported }
        return Data((0..<n).map { UInt8(truncatingIfNeeded:value >> (8*$0)) })
    }
    static func controlCodes(_ data:Data) throws -> Set<UInt16> {
        var r=CameraCursor(data:data);_ = try r.u(2)
        let props=Int(try r.u(4));guard props<=4096 else {throw CameraWireError.malformed}
        try r.skip(props*2)
        let count=Int(try r.u(4));guard count<=4096 else {throw CameraWireError.malformed}
        var result=Set<UInt16>()
        for _ in 0..<count { result.insert(UInt16(try r.u(2))) }
        return result
    }
    // SDIO v3 descriptor: count/reserved, code/type/getset/enabled/default/current,
    // then form 0 (none), 1 (min/max/step), 2 (factory enum + current enum).
    static func properties(_ data:Data, version:UInt16=300) throws -> [CameraProperty] {
        var r=CameraCursor(data:data)
        let count=Int(try r.u(4));_ = try r.u(4)
        guard count<=4096 else {throw CameraWireError.malformed}
        var result=[CameraProperty]()
        for _ in 0..<count {
            let code=UInt16(try r.u(2)),type=UInt16(try r.u(2))
            let getset=try r.u(1),enabled=try r.u(1)
            let textValue:String?
            let value:UInt64?
            if type==0xFFFF {
                _ = try r.ptpString(terminated:false);textValue=try r.ptpString(terminated:false);value=nil
            } else {
                _ = try r.typed(type);value=try r.typed(type);textValue=nil
            }
            let form=try r.u(1);var opts=[UInt64]()
            if form==1 {
                let mn=try r.typed(type),mx=try r.typed(type),step=try r.typed(type)
                if let mn,mn <= UInt64.max-1,let mx,let step, step>0,mx >= mn, (mx-mn)/step<=500 {
                    var v=mn;while v<=mx {opts.append(v);if mx-v<step {break};v+=step}
                }
            } else if form==2 {
                if version>=300 {
                    let defaults=Int(try r.u(2));guard defaults<=4096 else{throw CameraWireError.malformed}
                    for _ in 0..<defaults {_ = try r.typed(type)}
                }
                let current=Int(try r.u(2));guard current<=4096 else{throw CameraWireError.malformed}
                for _ in 0..<current {if let v=try r.typed(type){opts.append(v)}}
            } else if form != 0 {throw CameraWireError.malformed}
            if code==0xD278,let textValue {
                result.append(.init(code:code,name:"HTTP Live View",value:0,options:[],writable:false,dataType:type,textValue:textValue))
            } else if let value,let name=names[code] {
                result.append(.init(code:code,name:name,value:value,options:opts,writable:version>=300 && getset==1 && enabled==1 && !opts.isEmpty,dataType:type))
            }
        }
        return result
    }
    static func deviceInfo(_ d:Data)throws->(model:String, operations:Set<UInt16>){
        var r=CameraCursor(data:d);_ = try r.u(2);_ = try r.u(4);_ = try r.u(2);_ = try r.ptpString()
        _ = try r.u(2)
        let ops=Set(try r.ptpArray16())
        for _ in 0..<4{_ = try r.ptpArray16()}
        let manufacturer=try r.ptpString(),model=try r.ptpString()
        // A USB vendor ID is only discovery. Validate standard PTP identity before Sony SDIO.
        // Tolerate ordinary spacing and an explicit Sony prefix, but never a suffix (M2, II, etc.).
        let maker=manufacturer.split(whereSeparator:{$0.isWhitespace}).joined(separator:" ").uppercased()
        let camera=model.split(whereSeparator:{$0.isWhitespace}).joined(separator:" ").uppercased()
        guard ["SONY","SONY CORPORATION","SONY CORP","SONY CORP."].contains(maker),
              ["ZV-E10","ZV E10","ZVE10","SONY ZV-E10","SONY ZV E10","SONY ZVE10"].contains(camera)
        else{throw CameraWireError.unsupported}
        return (model,ops)
    }
    static func touchPosition(_ x:Double,_ y:Double) throws -> UInt32 {
        guard x.isFinite,y.isFinite,(0...1).contains(x),(0...1).contains(y) else{throw CameraWireError.unsupported}
        return (UInt32((x*639).rounded())<<16)|UInt32((y*479).rounded())
    }
    static func focusNudge(_ step:Int) throws -> Data {
        guard [-7,-3,-1,1,3,7].contains(step) else{throw CameraWireError.unsupported}
        return try bytes(3,UInt64(UInt16(bitPattern:Int16(step))))
    }
    static func jpeg(_ data:Data) -> Data? {
        guard data.count>=4,data.count<=32*1024*1024 else{return nil}
        // PTP3 Sony object: 32-bit offset, length, optional property metadata. Prefer announced bounds.
        if let o=data.fpUInt(0,bytes:4),let n=data.fpUInt(4,bytes:4),o>=8,n>=4,
           o<=data.count,n<=UInt64(data.count)-o,
           data.fpUInt(Int(o),bytes:2)==0xD8FF,
           data.fpUInt(Int(o+n-2),bytes:2)==0xD9FF {
            return Data(data[(data.startIndex+Int(o))..<(data.startIndex+Int(o+n))])
        }
        // Some firmwares encapsulate the JPEG differently. Scan only validated marker pair.
        guard let start=data.range(of:Data([0xFF,0xD8,0xFF]))?.lowerBound,
              let finish=data.range(of:Data([0xFF,0xD9]),options:.backwards)?.upperBound,
              finish>start+3 else {return nil}
        return Data(data[start..<finish])
    }
}

// Pure PTP/IP framing/transaction decoder; used by the real TCP client and portable regression tests.
enum CameraIPWire {
    static let maxPacket=32*1024*1024
    /// RawLab's independently tested ZV-E10 Smartphone Connection profile
    /// reads identity before OpenSession; OpenSession uses transaction zero
    /// and resets the transaction counter. PC Remote keeps its existing numbering.
    /// https://github.com/dancancer/RawLab/blob/development/RawLabAndroid/app/src/main/java/com/rawlab/android/camera/protocol/SonyTetherSession.java
    struct TransactionClock {
        private var value:UInt32=0
        mutating func next(operation:UInt16,smartphone:Bool)->UInt32{
            if smartphone && operation==0x1002{value=0;return 0}
            value &+= 1
            return value
        }
    }
    static func packet(_ type:UInt32,_ body:Data=Data())->Data{
        var d=Data();d.fpAppendLE(UInt32(8+body.count));d.fpAppendLE(type);d.append(body);return d
    }
    static func header(_ data:Data)throws->(type:UInt32,bodyLength:Int){
        guard data.count>=8,let len=data.fpUInt(0,bytes:4),len>=8,len<=maxPacket,let type=data.fpUInt(4,bytes:4) else{throw CameraWireError.malformed}
        return (UInt32(type),Int(len)-8)
    }
    static func request(_ op:UInt16,tx:UInt32,params:[UInt32],outbound:Bool)throws->Data{
        guard params.count<=5 else{throw CameraWireError.malformed}
        var b=Data();b.fpAppendLE(UInt32(outbound ? 2:1));b.fpAppendLE(op);b.fpAppendLE(tx);params.forEach{b.fpAppendLE($0)}
        return packet(6,b)
    }
    struct Accumulator {
        let tx:UInt32
        var data=Data()
        private var expected:Int?
        private var ended=false
        private var completed=false
        init(tx:UInt32){self.tx=tx}
        // Returns response code only when a validated complete transaction has arrived.
        mutating func consume(type:UInt32,body:Data)throws->UInt16?{
            guard !completed else{throw CameraWireError.malformed}
            switch type{
            case 7:
                guard body.count>=6, body.count<=26,(body.count-6)%4==0,
                      body.fpUInt(2,bytes:4)==UInt64(tx),let code=body.fpUInt(0,bytes:2) else{throw CameraWireError.malformed}
                if code==0x2001,let expected,(!ended || data.count != expected){throw CameraWireError.malformed}
                completed=true;return UInt16(code)
            case 9:
                guard body.count==12,expected==nil,body.fpUInt(0,bytes:4)==UInt64(tx),let n=body.fpUInt(4,bytes:8),n<=CameraIPWire.maxPacket else{throw CameraWireError.malformed}
                expected=Int(n)
            case 10,12:
                guard let expected,!ended,body.fpUInt(0,bytes:4)==UInt64(tx),body.count>=4,body.count-4<=expected-data.count else{throw CameraWireError.malformed}
                data.append(body.dropFirst(4));if type==12{ended=true}
            default:throw CameraWireError.malformed
            }
            return nil
        }
    }
}

// Independent implementation of the Sony Smartphone Connection D278 frame envelope.
// Protocol observations: https://github.com/dancancer/RawLab/blob/development/docs/design/camera-transfer/wireless-tethering.md
enum CameraSmartphoneWire {
    static let maxFrame=8*1024*1024
    static func url(_ raw:String,cameraHost:String)throws->URL{
        // Never allow a camera-supplied URL to leave the known local camera endpoint.
        guard raw.count<=2048,var parts=URLComponents(string:raw),
              parts.scheme=="http",parts.host=="localhost" || parts.host==cameraHost,
              parts.user==nil,parts.password==nil,parts.fragment==nil,
              parts.percentEncodedPath=="/liveviewstream",
              let port=parts.port,(1...65535).contains(port) else{throw CameraWireError.malformed}
        parts.host=cameraHost
        guard let url=parts.url else{throw CameraWireError.malformed}
        return url
    }
    enum FrameFailure:String,Error {
        case buffer="BUFFER-LIMIT", header="HEADER", bounds="BOUNDS", soi="JPEG-SOI", eoi="JPEG-EOI", incomplete="TRUNCATED"
    }
    struct Decoder {
        private var pending=Data()
        var hasPartialFrame:Bool{!pending.isEmpty}
        // Consume network chunks, retaining no more than one bounded incomplete frame.
        // Return only the newest complete JPEG when the chunk holds multiple frames.
        mutating func append(_ bytes:Data)throws->Data?{
            guard bytes.count<=maxFrame,pending.count<=maxFrame else{throw FrameFailure.buffer}
            pending.append(bytes)
            // Walk one buffer with a cursor. Copy only the newest frame and
            // compact the incomplete tail once, avoiding quadratic suffix copies.
            var cursor=0
            var newestRange:Range<Int>?
            while pending.count-cursor>=16{
                guard let image=pending.fpUInt(cursor,bytes:4),let length=pending.fpUInt(cursor+4,bytes:4),
                      let meta=pending.fpUInt(cursor+8,bytes:4),let metaLength=pending.fpUInt(cursor+12,bytes:4),
                      image>=16,length>=4 else{throw FrameFailure.header}
                let imageEnd=image+length,metaEnd=meta+metaLength
                let total=max(imageEnd,metaLength==0 ? 16:metaEnd)
                guard total<=UInt64(maxFrame),metaLength==0 || (meta>=16 && !(image<metaEnd && meta<imageEnd)) else{throw FrameFailure.bounds}
                if pending.count-cursor<Int(total){break}
                let start=cursor+Int(image),end=cursor+Int(imageEnd)
                guard pending.fpUInt(start,bytes:2)==0xD8FF else{throw FrameFailure.soi}
                // RawLab's physically verified ZV-E10 D278 reader checks SOI,
                // then decodes the announced image slice, irrespective of its
                // exact final bytes. Permit trailing bytes within that slice,
                // but extract only through the last EOI marker. Never search
                // the following metadata or the next frame.
                if pending.fpUInt(end-2,bytes:2)==0xD9FF{
                    newestRange=start..<end
                }else{
                    let search=(pending.startIndex+start+2)..<(pending.startIndex+end)
                    guard let eoi=pending.range(of:Data([0xFF,0xD9]),options:.backwards,in:search) else{throw FrameFailure.eoi}
                    newestRange=start..<(eoi.upperBound-pending.startIndex)
                }
                // Consume the complete announced envelope including padding
                // and metadata. The next frame always begins at its boundary.
                cursor+=Int(total)
            }
            let newest=newestRange.map{range in
                Data(pending[(pending.startIndex+range.lowerBound)..<(pending.startIndex+range.upperBound)])
            }
            if cursor>0{pending=Data(pending.dropFirst(cursor))}
            guard pending.count<=maxFrame else{throw FrameFailure.buffer}
            return newest
        }
    }
}

// A safe, stage-specific report. Never include a raw URL, network name,
// QR payload, error domain or NSError userInfo/localizedDescription.
enum CameraMobileDiagnostic {
    enum Stage: String {
        case route="W00",commandTCP="W01",commandInit="W02",eventTCP="W03",eventInit="W04"
        case identity="W05",openSession="W06",phase1="W07",phase2="W08",capabilities="W09"
        case phase3="W10",properties="W11",liveAddress="W12",http="W13",jpeg="W14",stream="W15",propertyPolling="W16"
        var title:String {
            switch self{
            case .route:return "Адрес Wi-Fi камеры"
            case .commandTCP:return "TCP-соединение с камерой"
            case .commandInit:return "Инициализация канала команд"
            case .eventTCP:return "TCP-канал событий камеры"
            case .eventInit:return "Инициализация канала событий"
            case .identity:return "Проверка модели камеры"
            case .openSession:return "Открытие PTP-сеанса"
            case .phase1:return "Sony SDIO: фаза 1"
            case .phase2:return "Sony SDIO: фаза 2"
            case .capabilities:return "Чтение возможностей камеры"
            case .phase3:return "Sony SDIO: фаза 3"
            case .properties:return "Чтение настроек камеры"
            case .liveAddress:return "Адрес видеопотока D278"
            case .http:return "HTTP-видеопоток / первый кадр"
            case .jpeg:return "Декодирование JPEG"
            case .stream:return "Получение кадров"
            case .propertyPolling:return "Обновление настроек камеры"
            }
        }
        var progress:String{"[\(rawValue)] \(title)…"}
    }
    enum Failure:Error{
        case localNetworkDenied,httpStatus(Int),httpNetwork(Int),invalidHTTP,redirect,frameEnvelope,frameDetail(CameraSmartphoneWire.FrameFailure),streamEnded
    }
    static func report(stage:Stage,error:Error)->String{
        var finalStage=stage
        let cause:String
        if let failure=error as? Failure {
            switch failure{
            case .localNetworkDenied:cause="LOCAL-DENIED · разрешите «Локальная сеть» в iOS"
            case .httpStatus(let code):finalStage = .http;cause="HTTP-\(code)"
            case .httpNetwork(let code):finalStage = .http;cause="NET-\(code)"
            case .invalidHTTP:finalStage = .http;cause="HTTP-FORMAT"
            case .redirect:finalStage = .http;cause="HTTP-REDIRECT"
            case .frameEnvelope:finalStage = .stream;cause="FRAME-FORMAT"
            case .frameDetail(let detail):finalStage = .stream;cause="FRAME-\(detail.rawValue)"
            case .streamEnded:cause="STREAM-END"
            }
        }else if let wire=error as? CameraWireError{
            switch wire{
            case .malformed:cause="FORMAT · неверный ответ"
            case .disconnected:cause="CLOSED · соединение закрыто"
            case .timeout:cause="TIMEOUT · нет ответа"
            case .unsupported:cause="UNSUPPORTED · режим или функция недоступны"
            case .rejected(let code):cause=String(format:"PTP-0x%04X",code)
            case .busy:cause="BUSY · камера занята"
            }
        }else{
            let e=error as NSError
            if e.domain==NSURLErrorDomain{cause="NET-\(e.code)"}
            else if e.domain==NSPOSIXErrorDomain{cause="SOCKET-\(e.code)"}
            else{cause="ERROR · сбой соединения"}
        }
        return "[\(finalStage.rawValue)] \(finalStage.title): \(cause)"
    }
}

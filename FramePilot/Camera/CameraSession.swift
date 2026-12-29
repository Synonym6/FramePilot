import Foundation
import Combine
import UIKit
import ImageCaptureCore
import ImageIO

enum CameraStatus: Equatable {
    case disconnected, connecting, connected, error(String)
    var isConnected: Bool { self == .connected }
    var title: String {
        switch self{
        case .disconnected:return "Не подключено"
        case .connecting:return "Подключение"
        case .connected:return "Подключено"
        case .error(let s):return s
        }
    }
}

@MainActor final class CameraSession:ObservableObject {
    @Published private(set) var status:CameraStatus = .disconnected
    @Published private(set) var frame:UIImage?
    @Published private(set) var model:String=""
    @Published private(set) var properties:[CameraProperty]=[]
    @Published private(set) var recording:Bool?
    @Published private(set) var fps:Double=0
    @Published private(set) var diagnostic:String=""
    @Published private(set) var canCapture=false
    @Published private(set) var canFocus=false
    @Published private(set) var canRecord=false
    @Published private(set) var canTouchFocus=false
    @Published private(set) var canFocusPull=false
    @Published private(set) var isBusy=false
    @Published private(set) var sourceDescription=""
    @Published private(set) var frameDimensions=""
    @Published private(set) var demoMode=false
    private var browser:USBPTPBrowser?
    private var link:CameraLink?
    private var smartphoneHost:String?
    private var smartphoneStream:SonySmartphoneStream?
    private var loop:Task<Void,Never>?
    private var epoch=UUID()
    private var controls=Set<UInt16>()
    private var protocolVersion:UInt16=300
    private var allProperties=[UInt16:CameraProperty]()
    private var queued:[Operation]=[]
    private var wantedUSB=false
    private var pendingDisconnect=false
    private enum Operation {
        case capture, focus, record(Bool), set(UInt16,UInt64), touch(UInt32), nudge(Int)
    }

    func startUSB(){
        guard !isBusy else{return}
        disconnect()
        wantedUSB=true
        status = .connecting
        diagnostic="ZV-E10: Network → PC Remote Function → On, USB. Подключи кабелем USB-C с передачей данных."
        sourceDescription="USB-C / PTP"
        let b=browser ?? USBPTPBrowser();browser=b
        b.onAdd={[weak self] camera in Task{@MainActor in
            guard let self,self.wantedUSB,self.link==nil else{return}
            let u=USBPTPLink(camera)
            u.onRemoved={[weak self,weak u] in Task{@MainActor in
                guard let self,let u,let active=self.link as? USBPTPLink,active===u else{return}
                self.usbRemoved()
            }}
            self.begin(u)
        }}
        b.onRemove={[weak self] camera in Task{@MainActor in
            if let self,let current=self.link as? USBPTPLink,current.device===camera{self.usbRemoved()}
        }}
        let requestID=epoch
        b.start{[weak self] allowed in Task{@MainActor in
            guard let self,self.wantedUSB,self.epoch==requestID else{return}
            if !allowed{
                self.status = .error("Нет доступа к USB-камере")
                self.diagnostic="Разреши FramePilot доступ к Камере и Файлам/папкам в настройках iOS."
            }
        }}
    }
    private func usbRemoved(){
        guard wantedUSB else{return}
        loop?.cancel();epoch=UUID();link?.close();link=nil;resetDevice()
        status = .connecting
        diagnostic="Камера отключилась. Переподключи USB-C."
        sourceDescription="USB-C / PTP"
    }
    private func localHost(_ host:String)->String? {
        let cleaned=host.trimmingCharacters(in:.whitespacesAndNewlines)
        let components=cleaned.split(separator:".",omittingEmptySubsequences:false)
        let octets=components.compactMap{UInt8($0)}
        let local=octets.count==4 && (
            octets[0]==10 || octets[0]==192&&octets[1]==168 ||
            octets[0]==172&&(16...31).contains(octets[1]) || octets[0]==169&&octets[1]==254)
        guard components.count==4,local else{return nil}
        return octets.map(String.init).joined(separator:".")
    }
    func connectWiFi(host:String){
        guard !isBusy else{return}
        guard let cleaned=localHost(host) else{
            diagnostic="Укажи локальный IPv4 камеры, например 192.168.122.1."
            return
        }
        disconnect()
        sourceDescription="Wi-Fi / PTP-IP"
        diagnostic="Убедись, что iPhone подключён к Wi-Fi камеры и PC Remote включён."
        begin(WiFiPTPLink(host:cleaned))
    }
    func connectSmartphone(host:String){
        guard !isBusy else{return}
        guard let cleaned=localHost(host) else{
            diagnostic="[W00] Укажи IPv4 камеры из поля «Маршрутизатор» сети DIRECT в настройках Wi-Fi."
            status = .error("[W00] Не найдена сеть камеры")
            return
        }
        disconnect()
        smartphoneHost=cleaned
        sourceDescription="Wi-Fi / Smartphone Connection"
        diagnostic=CameraMobileDiagnostic.Stage.commandTCP.progress
        begin(WiFiPTPLink(host:cleaned,wifiOnly:true))
    }
    func disconnect(){
        // A queued operation has not touched the camera yet, so cancel it.
        // An operation already dequeued may hold a shutter/movie button down;
        // defer closing only in that case, allowing its release to finish.
        if isBusy && queued.isEmpty {pendingDisconnect=true;diagnostic="Завершаю команду перед отключением.";return}
        pendingDisconnect=false
        wantedUSB=false;browser?.stop()
        epoch=UUID();loop?.cancel();loop=nil
        link?.close();link=nil;resetDevice()
        status = .disconnected
        diagnostic=""
        sourceDescription=""
    }
    private func resetDevice(){
        smartphoneStream?.stop();smartphoneStream=nil;smartphoneHost=nil
        queued.removeAll();controls=[];protocolVersion=300;allProperties=[:];properties=[];recording=nil;frame=nil;fps=0;frameDimensions="";
        model="";canCapture=false;canFocus=false;canRecord=false;canTouchFocus=false;canFocusPull=false;isBusy=false;pendingDisconnect=false;demoMode=false
    }
    private func begin(_ transport:CameraLink){
        loop?.cancel()
        let id=UUID();epoch=id;link=transport
        model=smartphoneHost == nil ? transport.name:"Sony"
        status = .connecting
        loop=Task{[weak self] in
            guard let self else{return}
            do{
                try await transport.open()
                try self.ensureActive(id)
                try await self.handshake(transport,id)
                try self.ensureActive(id)
                if let host=self.smartphoneHost {
                    // PTP setup alone does not prove that the D278 HTTP source is usable.
                    self.diagnostic="Камера найдена; ждём первый кадр Smartphone Connection."
                    try await self.runSmartphone(transport,id,host:host)
                }else{
                    self.status = .connected
                    self.diagnostic="Соединение установлено; ждём изображение камеры."
                    await self.run(transport,id)
                }
            }catch{
                transport.close()
                guard self.epoch==id,!Task.isCancelled else{return}
                let mobile=self.smartphoneHost != nil
                let stage=(transport as? WiFiPTPLink)?.mobileStage ?? .commandTCP
                self.link=nil
                self.resetDevice()
                if mobile{
                    let report=CameraMobileDiagnostic.report(stage:stage,error:error)
                    self.status = .error(report)
                    self.diagnostic=report+"\nНа Sony открой «Подкл. смартфона → Соединение», выключи PC Remote. На iPhone разреши FramePilot доступ к локальной сети. Для DIRECT отсутствие интернета нормально; при необходимости укажи IP из поля «Маршрутизатор» вручную. Пришли код W… из этой строки для диагностики."
                }else{
                    self.status = .error(error.localizedDescription)
                    self.diagnostic="Проверь PC Remote, способ соединения и доступ к локальной сети. "+error.localizedDescription
                }
            }
        }
    }
    private func ensureActive(_ id:UUID)throws{
        guard epoch==id,!Task.isCancelled else{throw CameraWireError.disconnected}
    }
    private func send(_ l:CameraLink,_ id:UUID,_ op:UInt16,_ params:[UInt32]=[],_ out:Data?=nil)async throws->Data{
        try ensureActive(id)
        let response=try await l.send(op,params:params,out:out)
        try ensureActive(id)
        return try response.checked()
    }
    private func mobileStep(_ link:CameraLink,_ stage:CameraMobileDiagnostic.Stage,show:Bool=true){
        guard smartphoneHost != nil,let wifi=link as? WiFiPTPLink else{return}
        wifi.noteMobileStage(stage)
        if show{diagnostic=stage.progress}
    }
    private func handshake(_ l:CameraLink,_ id:UUID)async throws {
        // Sony mode v3, observed on original ZV-E10: 1 -> 2 -> ExtInfo(300,1) -> 3.
        // No guessed reset, firmware, authentication bypass, or other mutations.
        mobileStep(l,.identity)
        let identity=try CameraWire.deviceInfo(try await send(l,id,0x1001));model=identity.model
        if smartphoneHost != nil {
            guard Set<UInt16>([0x1002,0x9201,0x9202,0x9209]).isSubset(of:identity.operations) else{throw CameraWireError.unsupported}
            // Hardware-verified ZV-E10 2.02 Smartphone Connection sequence:
            // standard identity read -> OpenSession tx 0 -> SDIO remote handshake.
            mobileStep(l,.openSession)
            _ = try await send(l,id,0x1002,[1])
        }
        mobileStep(l,.phase1)
        _ = try await send(l,id,0x9201,[1,0,0])
        mobileStep(l,.phase2)
        _ = try await send(l,id,0x9201,[2,0,0])
        mobileStep(l,.capabilities)
        let info:Data
        if smartphoneHost != nil {
            var received=Data()
            for _ in 0..<20 {
                received=try await send(l,id,0x9202,[300,1])
                if !received.isEmpty,let version=received.fpUInt(0,bytes:2),version==200 || version==300,
                   let count=received.fpUInt(2,bytes:4) {
                    let available=try CameraWire.controlCodes(received)
                    if count>0 || !available.isEmpty{break}
                }
                try await Task.sleep(nanoseconds:100_000_000)
            }
            info=received
        }else{
        do{info=try await send(l,id,0x9202,[300,1])}
        catch CameraWireError.rejected(let code) where code==0x2005 || code==0x201D || code==0x2006{
            // Original ZV-E10 2.00 field capture confirms 200 support. No guessed mutation.
            info=try await send(l,id,0x9202,[200])
        }
        }
        guard let version=info.fpUInt(0,bytes:2),version==200 || version==300 else{throw CameraWireError.unsupported}
        protocolVersion=UInt16(version)
        controls=try CameraWire.controlCodes(info)
        mobileStep(l,.phase3)
        _ = try await send(l,id,0x9201,[3,0,0])
        if smartphoneHost != nil {
            // The independently tested legacy Smartphone Connection profile
            // allows remote initialization to settle before first properties read.
            diagnostic="Камера найдена; ждём завершения инициализации Smartphone Connection."
            try await Task.sleep(nanoseconds:3_500_000_000)
            try ensureActive(id)
        }
        mobileStep(l,.properties)
        try await refresh(l,id)
        // Set only the camera's advertised PC-remote control priority when offered.
        if smartphoneHost == nil,let p=allProperties[0xD25A],p.writable,p.options.contains(1),p.value != 1{
            _ = try await send(l,id,0x9205,[UInt32(p.code),1],CameraWire.bytes(p.dataType,1))
            try await refresh(l,id)
        }
    }
    private func refresh(_ l:CameraLink,_ id:UUID)async throws{
        let d=try await send(l,id,0x9209,protocolVersion>=300 ? [0]:[]) // v300 full descriptors (not only changed), v200 no parameter
        let parsed=try CameraWire.properties(d,version:protocolVersion)
        allProperties=Dictionary(parsed.map{($0.code,$0)},uniquingKeysWith:{_,new in new})
        let order:[UInt16]=[0xD21E,0xD20D,0x5007,0x5010,0x5005,0xD20F,0x500A,0xD218,0xD204]
        let listed=order.compactMap{code -> CameraProperty? in
            guard let p=allProperties[code] else{return nil}
            // Smartphone firmware 2.02 is confirmed for preview, not exposure writes/movie/touch.
            if smartphoneHost != nil{return CameraProperty(code:p.code,name:p.name,value:p.value,options:p.options,writable:false,dataType:p.dataType)}
            return p
        }
        if properties != listed{properties=listed}
        if let r=allProperties[0xD21D],r.value<=2{recording=r.value==1 || r.value==2}else{recording=nil}
        let card=allProperties[0xD222]?.value
        // Never shoot into a host-only buffer that we are not downloading; leave camera settings intact.
        canCapture=controls.contains(0xD2C1) && controls.contains(0xD2C2) && card==0x10
        canFocus=controls.contains(0xD2C1)
        canRecord=controls.contains(0xD2C8) && recording != nil
        // Capability gates, not guessed commands: remote-touch needs D284 availability.
        // Near/Far supports only enumerated relative step sizes, never fake absolute A/B positions.
        canTouchFocus=protocolVersion>=300 && controls.contains(0xD2E4) && allProperties[0xD284]?.value==1
        canFocusPull=controls.contains(0xD2D1) && allProperties[0x500A]?.value==1
        if smartphoneHost != nil {
            // Mobile D222 semantics differ; do not capture into an unknown save destination
            // or send any unverified control/write commands. Keep actual preview and readings.
            canCapture=false;canFocus=false;canRecord=false;canTouchFocus=false;canFocusPull=false;recording=nil
        }
    }
    private func runSmartphone(_ l:CameraLink,_ id:UUID,host:String)async throws{
        // D278 may become populated briefly after the final Sony handshake.
        mobileStep(l,.liveAddress)
        var raw=allProperties[0xD278]?.textValue
        for _ in 0..<20 {
            if let raw,!raw.isEmpty{break}
            try await Task.sleep(nanoseconds:150_000_000)
            try await refresh(l,id);raw=allProperties[0xD278]?.textValue
        }
        guard let raw,!raw.isEmpty else{throw CameraWireError.unsupported}
        let url=try CameraSmartphoneWire.url(raw,cameraHost:host)
        mobileStep(l,.http)
        let stream=SonySmartphoneStream();smartphoneStream=stream;stream.start(url:url)
        defer{stream.stop()}
        var lastFrame=Date(),lastUpdate=Date(),fpsStart=Date(),count=0
        while epoch==id,!Task.isCancelled{
            if let jpg=try stream.poll(){
                mobileStep(l,.jpeg,show:false)
                guard let imageSource=CGImageSourceCreateWithData(jpg as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),
                      let props=CGImageSourceCopyPropertiesAtIndex(imageSource,0,nil) as? [CFString:Any],
                      let w=props[kCGImagePropertyPixelWidth] as? Int,let h=props[kCGImagePropertyPixelHeight] as? Int,
                      w>0,h>0,w<=8192,h<=8192,w*h<=16_777_216,let image=UIImage(data:jpg) else{throw CameraWireError.malformed}
                if status != .connected {
                    // Switch once the first validated image is available, not on handshake alone.
                    status = .connected
                }
                mobileStep(l,.stream,show:false)
                frame=image;let dimensions="\(w) × \(h)"
                if dimensions != frameDimensions {frameDimensions=dimensions}
                count+=1;lastFrame=Date();diagnostic="Live View · исходный поток Smartphone Connection"
            }
            let now=Date(),elapsed=now.timeIntervalSince(fpsStart)
            if elapsed>=1{fps=Double(count)/elapsed;count=0;fpsStart=now}
            if now.timeIntervalSince(lastFrame)>8 {throw CameraWireError.timeout}
            if now.timeIntervalSince(lastUpdate)>1 {
                mobileStep(l,.propertyPolling,show:false)
                try await refresh(l,id);lastUpdate=Date()
                mobileStep(l,status == .connected ? .stream:.http,show:false)
            }
            try await Task.sleep(nanoseconds:30_000_000)
        }
    }
    private func run(_ l:CameraLink,_ id:UUID)async{
        var lastUpdate=Date.distantPast
        var fpsStart=Date(),count=0,consecutive=0
        while epoch==id && !Task.isCancelled{
            do{
                if !queued.isEmpty{
                    let op=queued.removeFirst();isBusy=true
                    do{
                        try await perform(op,l,id)
                        try ensureActive(id)
                        if pendingDisconnect{isBusy=false;disconnect();return}
                        try await confirmReadback(op,l,id)
                        try ensureActive(id)
                        switch op{
                        case .record(let start):
                            if recording != start{diagnostic="Камера приняла команду, но не подтвердила состояние записи."}
                            else{diagnostic=start ? "Камера подтвердила запись." : "Камера подтвердила остановку."}
                        case .set(let code,let value):
                            diagnostic=allProperties[code]?.value==value ? "Настройка подтверждена камерой." : "Камера сообщила другое значение настройки."
                        case .capture:
                            diagnostic="Команда спуска принята. Файл сохраняется на камеру."
                        default: diagnostic="Команда принята камерой."
                        }
                    }
                    catch{
                        guard epoch==id,!Task.isCancelled else{return}
                        diagnostic=error.localizedDescription
                    }
                    guard epoch==id,!Task.isCancelled else{return}
                    isBusy=false;lastUpdate=Date()
                    if pendingDisconnect{disconnect();return}
                }
                if Date().timeIntervalSince(lastUpdate)>1{
                    try await refresh(l,id);lastUpdate=Date()
                }
                if let p=allProperties[0xD221],p.value==0{
                    if fps != 0 {fps=0};count=0;fpsStart=Date()
                    diagnostic="Камера пока не отдаёт Live View. Проверь режим съёмки."
                    try await Task.sleep(nanoseconds:200_000_000);continue
                }
                // Read only virtual LiveView JPEG object. No camera media enumeration or deletion.
                let reply=try await l.send(0x1009,params:[0xFFFFC002],out:nil)
                try ensureActive(id)
                if reply.code==0x2001{
                    guard let jpeg=CameraWire.jpeg(reply.data),
                          let source=CGImageSourceCreateWithData(jpeg as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),
                          let props=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
                          let width=props[kCGImagePropertyPixelWidth] as? Int,let height=props[kCGImagePropertyPixelHeight] as? Int,
                          width>0,height>0,width<=8192,height<=8192,width*height<=16_777_216,
                          let image=UIImage(data:jpeg) else{throw CameraWireError.malformed}
                    frame=image
                    let dimensions="\(width) × \(height)"
                    if frameDimensions != dimensions {frameDimensions=dimensions}
                    count+=1;consecutive=0
                    if diagnostic=="Соединение установлено; ждём изображение камеры."{diagnostic="Live View · исходный поток камеры"}
                }else if reply.code==0x200F || reply.code==0x2019 { // AccessDenied/Busy: no new frame yet
                    // Normal temporary status; do not reconnect after one unavailable frame.
                    consecutive+=1
                }else{throw CameraWireError.rejected(reply.code)}
                let elapsed=Date().timeIntervalSince(fpsStart)
                if elapsed>=1 {fps=Double(count)/elapsed;count=0;fpsStart=Date()}
                if consecutive>75 {throw CameraWireError.timeout}
                try await Task.sleep(nanoseconds:30_000_000)
            }catch{
                guard epoch==id,!Task.isCancelled else{return}
                consecutive+=1;diagnostic=error.localizedDescription
                if consecutive>=5{
                    l.close();link=nil;resetDevice()
                    status = .error(error.localizedDescription)
                    return
                }
                try? await Task.sleep(nanoseconds:250_000_000)
            }
        }
    }
    private func confirmReadback(_ op:Operation,_ l:CameraLink,_ id:UUID)async throws{
        // Sony may acknowledge a setting/movie button before the published
        // state changes. Poll only descriptors; never retry the write/toggle.
        let deadline=DispatchTime.now().uptimeNanoseconds+2_000_000_000
        try await Task.sleep(nanoseconds:180_000_000)
        try ensureActive(id)
        guard !pendingDisconnect else{return}
        try await refresh(l,id)
        try ensureActive(id)
        while !pendingDisconnect && DispatchTime.now().uptimeNanoseconds<deadline {
            let confirmed:Bool
            switch op {
            case .record(let start): confirmed=recording==start
            case .set(let code,let value): confirmed=allProperties[code]?.value==value
            default:return
            }
            if confirmed{return}
            try await Task.sleep(nanoseconds:220_000_000)
            try ensureActive(id)
            guard !pendingDisconnect,DispatchTime.now().uptimeNanoseconds<deadline else{return}
            try await refresh(l,id)
            try ensureActive(id)
        }
    }
    private func button(_ l:CameraLink,_ id:UUID,_ code:UInt16,_ down:Bool)async throws {
        guard controls.contains(code) else{throw CameraWireError.unsupported}
        _ = try await send(l,id,0x9207,protocolVersion>=300 ? [UInt32(code),1]:[UInt32(code)],CameraWire.bytes(4,down ? 2:1))
    }
    private func perform(_ op:Operation,_ l:CameraLink,_ id:UUID)async throws{
        switch op{
        case .set(let code,let value):
            guard CameraWire.userCodes.contains(code),let p=allProperties[code],p.writable,p.options.contains(value) else{throw CameraWireError.unsupported}
            if p.value==value{return}
            _ = try await send(l,id,0x9205,[UInt32(code),1],CameraWire.bytes(p.dataType,value))
        case .focus:
            try await button(l,id,0xD2C1,true)
            do{try await Task.sleep(nanoseconds:300_000_000);try await button(l,id,0xD2C1,false)}
            catch{try? await button(l,id,0xD2C1,false);throw error}
        case .capture:
            guard canCapture else{throw CameraWireError.unsupported}
            try await button(l,id,0xD2C1,true)
            do{
                try await Task.sleep(nanoseconds:250_000_000)
                try await button(l,id,0xD2C2,true)
                try await Task.sleep(nanoseconds:80_000_000)
                try await button(l,id,0xD2C2,false)
                try await button(l,id,0xD2C1,false)
            }catch{
                try? await button(l,id,0xD2C2,false);try? await button(l,id,0xD2C1,false);throw error
            }
        case .record(let start):
            guard canRecord else{throw CameraWireError.unsupported}
            if recording==start{return}
            // Remote movie-button action is a press/release pair (Sony SDIO).
            try await button(l,id,0xD2C8,true)
            do{try await Task.sleep(nanoseconds:80_000_000);try await button(l,id,0xD2C8,false)}
            catch{try? await button(l,id,0xD2C8,false);throw error}
        case .touch(let pos):
            guard canTouchFocus else{throw CameraWireError.unsupported}
            _ = try await send(l,id,0x9207,[0xD2E4,1],CameraWire.bytes(6,UInt64(pos)))
        case .nudge(let step):
            guard canFocusPull else{throw CameraWireError.unsupported}
            _ = try await send(l,id,0x9207,protocolVersion>=300 ? [0xD2D1,1]:[0xD2D1],CameraWire.focusNudge(step))
        }
    }
    private func enqueue(_ operation:Operation){
        guard status == .connected,!isBusy,queued.isEmpty else{return}
        isBusy=true
        queued.append(operation)
    }
    func capture(){
        guard canCapture else{diagnostic="Чтобы снять фото, выбери сохранение на камеру в PC Remote.";return}
        enqueue(.capture)
    }
    func focus(){guard canFocus else{return};enqueue(.focus)}
    func setRecording(_ start:Bool){guard canRecord else{return};enqueue(.record(start))}
    func setProperty(_ property:CameraProperty,value:UInt64){
        guard smartphoneHost==nil,property.writable,property.options.contains(value) else{return}
        enqueue(.set(property.code,value))
    }
    func touchFocus(x:Double,y:Double){
        guard canTouchFocus,let p=try? CameraWire.touchPosition(x,y) else{return}
        enqueue(.touch(p))
    }
    func focusStep(_ step:Int){
        guard canFocusPull,(try? CameraWire.focusNudge(step)) != nil else{return}
        enqueue(.nudge(step))
    }
    #if DEBUG
    /// Simulator-only synthetic image source. It never sets camera status to connected,
    /// never requests camera permissions or sends a camera command, and cannot ship in Release.
    func enableTestPattern(){
        guard !isBusy else{return}
        disconnect()
        let id=UUID();epoch=id;demoMode=true
        status = .disconnected
        model="DEMO • Синтетическая шкала"
        sourceDescription="DEMO • Синтетическая шкала (без камеры)"
        frameDimensions="1280 × 720 (DEMO)"
        diagnostic="DEBUG • Синтетическая шкала. Камера не подключена."
        loop=Task{[weak self] in
            var tick=0
            while !Task.isCancelled {
                guard let self,self.epoch==id,self.demoMode else{return}
                self.frame=Self.testChart(tick:tick)
                self.fps=10
                tick=(tick+1)%120
                try? await Task.sleep(nanoseconds:100_000_000)
            }
        }
    }
    private static func testChart(tick:Int)->UIImage{
        let size=CGSize(width:1280,height:720),format=UIGraphicsImageRendererFormat()
        format.scale=1;format.opaque=true
        return UIGraphicsImageRenderer(size:size,format:format).image{ context in
            let cg=context.cgContext
            cg.setFillColor(UIColor.black.cgColor);cg.fill(CGRect(origin:.zero,size:size))
            let colors:[UIColor]=[.white,.yellow,.cyan,.green,.magenta,.red,.blue,.black]
            for (i,c) in colors.enumerated(){cg.setFillColor(c.cgColor);cg.fill(CGRect(x:i*160,y:0,width:160,height:380))}
            for i in 0..<128{
                let level=CGFloat(i)/127
                cg.setFillColor(UIColor(white:level,alpha:1).cgColor)
                cg.fill(CGRect(x:i*10,y:380,width:10,height:120))
            }
            cg.setFillColor(UIColor(white:0.18,alpha:1).cgColor);cg.fill(CGRect(x:0,y:500,width:1280,height:220))
            for i in 0..<12{
                cg.setFillColor(UIColor(hue:CGFloat(i)/12,saturation:0.75,brightness:0.9,alpha:1).cgColor)
                cg.fill(CGRect(x:40+i*100,y:530,width:83,height:60))
            }
            // Focus-peaking detail patch at native resolution.
            for x in stride(from:40,to:400,by:6){cg.setFillColor(UIColor(white:(x%12==4 ? 1:0),alpha:1).cgColor);cg.fill(CGRect(x:x,y:610,width:3,height:50))}
            let movingX=CGFloat(450+(tick%110)*6)
            cg.setFillColor(UIColor.systemOrange.cgColor);cg.fill(CGRect(x:movingX,y:625,width:18,height:28))
            let label="DEMO • SYNTHETIC TEST CHART • CAMERA DISCONNECTED" as NSString
            label.draw(at:CGPoint(x:38,y:680),withAttributes:[.font:UIFont.monospacedSystemFont(ofSize:23,weight:.semibold),.foregroundColor:UIColor.white])
        }
    }
    #endif

}

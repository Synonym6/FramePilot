import Foundation
import UIKit
import ImageCaptureCore
import Network

// A one-shot completion gate prevents callbacks and timeouts from resuming twice.
final class CameraReplyGate<T>: @unchecked Sendable {
    private let lock=NSLock()
    private var completion: ((Result<T,Error>)->Void)?
    init(_ completion:@escaping (Result<T,Error>)->Void) { self.completion=completion }
    func finish(_ result:Result<T,Error>) {
        lock.lock();let cb=completion;completion=nil;lock.unlock();cb?(result)
    }
}
func cameraAwait<T>(timeout:Double=5,_ work:@escaping (CameraReplyGate<T>)->Void) async throws -> T {
    try await withCheckedThrowingContinuation { (c:CheckedContinuation<T,Error>) in
        let gate=CameraReplyGate<T>{c.resume(with:$0)}
        DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+timeout){gate.finish(.failure(CameraWireError.timeout))}
        work(gate)
    }
}

struct CameraReply {
    let code:UInt16
    let data:Data
    func checked() throws -> Data {
        guard code==0x2001 else {throw CameraWireError.rejected(code)}
        return data
    }
}
protocol CameraLink: AnyObject {
    var name:String { get }
    func open() async throws
    func send(_ op:UInt16,params:[UInt32],out:Data?) async throws -> CameraReply
    func close()
}

// ImageCaptureCore is Apple's public iOS USB PTP transport; never opens raw USB endpoints.
final class USBPTPLink: NSObject,CameraLink,ICCameraDeviceDelegate {
    let device:ICCameraDevice
    var name:String {device.name ?? "Sony"}
    private let lifecycle=NSLock()
    private var closed=false
    private var active=false
    private var transaction:UInt32=0
    private var isActive:Bool { lifecycle.lock();defer{lifecycle.unlock()};return active && !closed }
    private var isClosed:Bool { lifecycle.lock();defer{lifecycle.unlock()};return closed }
    private func activate()throws{ lifecycle.lock();defer{lifecycle.unlock()};guard !closed else{throw CameraWireError.disconnected};active=true }
    private func deactivate(){lifecycle.lock();active=false;lifecycle.unlock()}
    private func closeOnce()->Bool{lifecycle.lock();defer{lifecycle.unlock()};if closed{return false};closed=true;active=false;return true}
    var onRemoved:(()->Void)?
    init(_ device:ICCameraDevice){self.device=device;super.init()}
    func open() async throws {
        for attempt in 0..<4{
            do {
                try Task.checkCancellation()
                guard !isClosed else{throw CameraWireError.disconnected}
                let _:Bool=try await cameraAwait(timeout:12){gate in
                    DispatchQueue.main.async {
                        guard !self.isClosed else{gate.finish(.failure(CameraWireError.disconnected));return}
                        self.device.delegate=self
                        self.device.requestOpenSession(options:nil){error in
                            if let error{gate.finish(.failure(error))}else{gate.finish(.success(true))}
                        }
                    }
                }
                try Task.checkCancellation()
                guard !isClosed else{throw CameraWireError.disconnected}
                guard device.capabilities.contains(ICDeviceCapability.cameraDeviceCanAcceptPTPCommands.rawValue) else {
                    throw CameraWireError.unsupported
                }
                try activate();return
            } catch {
                if attempt<3,!isClosed,(error as NSError).code == -9954 {try await Task.sleep(nanoseconds:500_000_000);continue}
                close();throw error
            }
        }
        throw CameraWireError.timeout
    }
    func send(_ op:UInt16,params:[UInt32],out:Data?) async throws -> CameraReply {
        guard isActive else {throw CameraWireError.disconnected}
        transaction &+= 1
        let command=CameraWire.command(op,params:params,transaction:transaction)
        do{
            try Task.checkCancellation()
            let reply:CameraReply=try await cameraAwait(timeout:6){gate in
                DispatchQueue.main.async {
                    guard self.isActive else {gate.finish(.failure(CameraWireError.disconnected));return}
                    self.device.requestSendPTPCommand(command,outData:out){ inData,response,error in
                        if let error {gate.finish(.failure(error));return}
                        do{gate.finish(.success(.init(code:try CameraWire.responseCode(response),data:inData)))}
                        catch{gate.finish(.failure(error))}
                    }
                }
            }
            try Task.checkCancellation();guard isActive else{throw CameraWireError.disconnected}
            return reply
        }catch{
            // A timed-out PTP request can complete late. Never issue another command on this session.
            close();throw error
        }
    }
    func close(){
        guard closeOnce() else{return}
        DispatchQueue.main.async{ self.device.requestCloseSession() }
    }
    func device(_ device:ICDevice,didOpenSessionWithError error:Error?){}
    func device(_ device:ICDevice,didCloseSessionWithError error:Error?){if !device.hasOpenSession{deactivate()}}
    func device(_ device:ICDevice,didEncounterError error:Error?){}
    func didRemove(_ device:ICDevice){deactivate();onRemoved?()}
    func deviceDidBecomeReady(withCompleteContentCatalog device:ICCameraDevice){}
    func cameraDeviceDidRemoveAccessRestriction(_ device:ICDevice){}
    func cameraDeviceDidEnableAccessRestriction(_ device:ICDevice){}
    func cameraDevice(_ camera:ICCameraDevice,didAdd items:[ICCameraItem]){}
    func cameraDevice(_ camera:ICCameraDevice,didRemove items:[ICCameraItem]){}
    func cameraDevice(_ camera:ICCameraDevice,didRenameItems items:[ICCameraItem]){}
    func cameraDeviceDidChangeCapability(_ camera:ICCameraDevice){}
    func cameraDevice(_ camera:ICCameraDevice,didReceiveThumbnail thumbnail:CGImage?,for item:ICCameraItem,error:Error?){}
    func cameraDevice(_ camera:ICCameraDevice,didReceiveMetadata metadata:[AnyHashable:Any]?,for item:ICCameraItem,error:Error?){}
    func cameraDevice(_ camera:ICCameraDevice,didReceivePTPEvent eventData:Data){}
}
final class USBPTPBrowser:NSObject,ICDeviceBrowserDelegate {
    let browser=ICDeviceBrowser()
    var onAdd:((ICCameraDevice)->Void)?
    var onRemove:((ICCameraDevice)->Void)?
    private var started=false
    private var authorizationEpoch=UUID()
    override init(){super.init();browser.delegate=self;browser.browsedDeviceTypeMask = .camera}
    func start(_ authorization:@escaping (Bool)->Void){
        let token=UUID();authorizationEpoch=token
        browser.requestControlAuthorization {[weak self] control in
            DispatchQueue.main.async {
                guard let self,self.authorizationEpoch==token else{return}
                guard control == .authorized else{authorization(false);return}
                self.browser.requestContentsAuthorization{[weak self] contents in
                    DispatchQueue.main.async{
                        guard let self,self.authorizationEpoch==token else{return}
                        guard contents == .authorized else{authorization(false);return}
                        authorization(true)
                        if !self.started{ self.started=true;self.browser.start() }
                        for d in self.browser.devices ?? [] {self.deviceBrowser(self.browser,didAdd:d,moreComing:false)}
                    }
                }
            }
        }
    }
    func stop(){authorizationEpoch=UUID();if started{browser.stop();started=false}}
    func deviceBrowser(_ browser:ICDeviceBrowser,didAdd device:ICDevice,moreComing:Bool){
        guard started,let c=device as? ICCameraDevice,c.usbVendorID==0x054C else{return}
        if let n=c.name?.uppercased(),n.contains("ZV-E10M2") || n.contains("ZV-E10 II"){return}
        onAdd?(c)
    }
    func deviceBrowser(_ browser:ICDeviceBrowser,didRemove device:ICDevice,moreGoing:Bool){
        if let c=device as? ICCameraDevice{onRemove?(c)}
    }
}

// Native PTP/IP, IEEE/ISO packet framing (same sequence publicly demonstrated
// by CrCmd.DPCC.ios PTPIPConnection). Includes strict transaction/length checks,
// two TCP channels, failure deadlines and event-channel reads.
final class WiFiPTPLink:CameraLink {
    let name:String
    private let host:String
    private let queue=DispatchQueue(label:"framepilot.ptpip")
    private var cmd:NWConnection?
    private var events:NWConnection?
    private var transaction:UInt32=0
    private var opened=false
    private let limit=CameraIPWire.maxPacket
    private var eventBuffer=Data()
    init(host:String){self.host=host;self.name="Sony (\(host))"}
    private func channel() -> NWConnection {
        let c=NWConnection(host:NWEndpoint.Host(host),port:NWEndpoint.Port(rawValue:15740)!,using:.tcp)
        return c
    }
    private func ready(_ c:NWConnection) async throws {
        try Task.checkCancellation()
        let _:Bool=try await cameraAwait(timeout:8){gate in
            c.stateUpdateHandler={state in
                switch state{case .ready:gate.finish(.success(true));case .failed(let e):gate.finish(.failure(e));case .cancelled:gate.finish(.failure(CameraWireError.disconnected));default:break}
            }
            c.start(queue:self.queue)
        }
        try Task.checkCancellation()
    }
    private func write(_ data:Data,_ c:NWConnection)async throws{
        try Task.checkCancellation()
        let _:Bool=try await cameraAwait(timeout:5){gate in
            c.send(content:data,completion:.contentProcessed{error in
                if let error{gate.finish(.failure(error))}else{gate.finish(.success(true))}
            })
        }
        try Task.checkCancellation()
    }
    private func read(_ count:Int,_ c:NWConnection)async throws -> Data{
        guard count>=0,count<=limit else{throw CameraWireError.malformed}
        if count==0{return Data()}
        var result=Data();result.reserveCapacity(count)
        while result.count<count{
            try Task.checkCancellation()
            let n=min(65536,count-result.count)
            let fragment:Data=try await cameraAwait(timeout:6){gate in
                c.receive(minimumIncompleteLength:1,maximumLength:n){d,_,complete,e in
                    if let e{gate.finish(.failure(e))}
                    else if let d,!d.isEmpty{gate.finish(.success(d))}
                    else if complete{gate.finish(.failure(CameraWireError.disconnected))}
                    else{gate.finish(.failure(CameraWireError.malformed))}
                }
            }
            try Task.checkCancellation()
            result.append(fragment)
        }
        return result
    }
    private func packet(_ type:UInt32,_ body:Data=Data())->Data{
        CameraIPWire.packet(type,body)
    }
    private func receivePacket(_ c:NWConnection)async throws -> (UInt32,Data){
        let h=try await read(8,c)
        let header=try CameraIPWire.header(h)
        return (header.type,try await read(header.bodyLength,c))
    }
    private func drainEvents(_ c:NWConnection){
        c.receive(minimumIncompleteLength:1,maximumLength:65536){[weak self] data,_,complete,error in
            guard let self,!complete,error==nil else{return}
            if let data {self.eventBuffer.append(data)}
            do {
                while self.eventBuffer.count>=8{
                    let h=try CameraIPWire.header(self.eventBuffer)
                    let length=h.bodyLength+8
                    guard length<=65536 else{throw CameraWireError.malformed}
                    if self.eventBuffer.count<length{break}
                    self.eventBuffer=Data(self.eventBuffer.dropFirst(length))
                    if h.type==13{c.send(content:CameraIPWire.packet(14),completion:.contentProcessed{_ in})}
                }
            }catch{c.cancel();return}
            self.drainEvents(c)
        }
    }
    func open() async throws {
        do{
            try Task.checkCancellation()
            let c=channel();cmd=c;try await ready(c)
            guard cmd===c else{throw CameraWireError.disconnected}
            var initBody=Data()
            // Stable per-install ID allows legitimate camera pairing across reconnects.
            let key="FramePilotPTPIdentifier"
            let id=UserDefaults.standard.string(forKey:key).flatMap(UUID.init(uuidString:)) ?? UUID()
            UserDefaults.standard.set(id.uuidString,forKey:key)
            var raw=id.uuid;Swift.withUnsafeBytes(of:&raw){initBody.append(contentsOf:$0)}
            for u in "FramePilot".utf16{initBody.fpAppendLE(u)}
            initBody.fpAppendLE(UInt16(0));initBody.fpAppendLE(UInt32(0x00010000))
            try await write(packet(1,initBody),c)
            let (type,body)=try await receivePacket(c)
            guard cmd===c else{throw CameraWireError.disconnected}
            guard type==2,let connection=body.fpUInt(0,bytes:4) else{throw CameraWireError.unsupported}
            let e=channel();events=e;try await ready(e)
            guard cmd===c,events===e else{throw CameraWireError.disconnected}
            var eventBody=Data();eventBody.fpAppendLE(UInt32(connection))
            try await write(packet(3,eventBody),e)
            let (eventType,_)=try await receivePacket(e)
            guard cmd===c,events===e else{throw CameraWireError.disconnected}
            guard eventType==4 else{throw CameraWireError.unsupported}
            drainEvents(e);opened=true
            _ = try await send(0x1002,params:[1],out:nil).checked()
        }catch{close();throw error}
    }
    func send(_ op:UInt16,params:[UInt32],out:Data?)async throws->CameraReply{
        try Task.checkCancellation()
        guard opened,let c=cmd,params.count<=5 else{throw CameraWireError.disconnected}
        transaction &+= 1
        let tx=transaction
        do{
            try await write(CameraIPWire.request(op,tx:tx,params:params,outbound:out != nil),c)
            if let out{
                var start=Data();start.fpAppendLE(tx);start.fpAppendLE(UInt64(out.count))
                try await write(packet(9,start),c)
                var end=Data();end.fpAppendLE(tx);end.append(out)
                try await write(packet(12,end),c)
            }
            var accumulator=CameraIPWire.Accumulator(tx:tx)
            for _ in 0..<4096{
                try Task.checkCancellation();guard opened,cmd===c else{throw CameraWireError.disconnected}
                let (type,body)=try await receivePacket(c)
                guard opened,cmd===c else{throw CameraWireError.disconnected}
                if type==13 {try await write(packet(14),c);continue}
                if let code=try accumulator.consume(type:type,body:body){return .init(code:code,data:accumulator.data)}
            }
            throw CameraWireError.malformed
        }catch{close();throw error}
    }
    func close(){opened=false;cmd?.cancel();events?.cancel();cmd=nil;events=nil}
}

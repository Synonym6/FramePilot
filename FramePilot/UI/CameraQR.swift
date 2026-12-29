import Foundation

/// A QR payload is used only during the explicit camera connection flow.
/// Never persist, print, or include it (or these fields) in diagnostics.
struct CameraQR: Equatable {
    let ssid: String
    let password: String
    let model: String?

    enum ParseError: Error, Equatable { case invalid }

    static func parse(_ raw: String) throws -> CameraQR {
        guard raw.utf8.count <= 1024 else { throw ParseError.invalid }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let sony = text.hasPrefix("W01:")
        let wifi = text.hasPrefix("WIFI:")
        guard sony || wifi else { throw ParseError.invalid }
        let body = String(text.dropFirst(sony ? 4 : 5))
        // Wi-Fi QR uses backslash-escaped delimiters. Sony's observed format
        // also accepts newline-separated fields. Preserve internal colons.
        var tokens: [String] = [], token = "", escaped = false
        for ch in body {
            if escaped {
                token.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == ";" || ch == "\n" || ch == "\r" || ch == "\r\n" {
                tokens.append(token)
                token = ""
            } else {
                token.append(ch)
            }
        }
        guard !escaped else { throw ParseError.invalid }
        tokens.append(token)
        var fields: [String: String] = [:]
        for token in tokens {
            let item = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !item.isEmpty else { continue }
            guard let colon = item.firstIndex(of: ":") else { throw ParseError.invalid }
            let key = String(item[..<colon])
            let value = String(item[item.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, fields[key] == nil else { throw ParseError.invalid }
            fields[key] = value
        }
        if wifi {
            guard ["WPA", "WPA2", "WPA/WPA2"].contains(fields["T"] ?? "") else { throw ParseError.invalid }
        }
        guard var ssid = fields["S"], !ssid.isEmpty, let password = fields["P"] else { throw ParseError.invalid }
        if sony && !ssid.hasPrefix("DIRECT-") {
            // ZV-E10 encodes only the four-character suffix plus a separate
            // model (C). The displayed network is DIRECT-<suffix>:<model>.
            if !ssid.contains(":") {
                guard let model = fields["C"], !model.isEmpty,
                      model.utf8.count <= 20 else { throw ParseError.invalid }
                ssid += ":" + model
            }
            ssid = "DIRECT-" + ssid
        }
        // First-generation ZV-E10 is the intended and only verified QR
        // schema here. Reject unrelated direct networks and other models.
        guard ssid.hasPrefix("DIRECT-"), ssid.hasSuffix(":ZV-E10"),
              fields["C"] == nil || fields["C"] == "ZV-E10",
              ssid.utf8.count > 14, ssid.utf8.count <= 32,
              !ssid.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              (8...63).contains(password.utf8.count),
              !password.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { throw ParseError.invalid }
        return CameraQR(ssid: ssid, password: password, model: fields["C"])
    }
}

// Pure candidate selection used by the Wi-Fi-only path monitor. No network scans.
// Sony's direct gateway is often 192.168.122.1; the actual DHCP/route gateway
// takes precedence. A first-host fallback is allowed only on one real local subnet.
enum CameraWiFiRoute {
    struct Subnet: Equatable {
        let address: UInt32
        let mask: UInt32
        init?(address:String,mask:String) {
            guard let ip=CameraWiFiRoute.ipv4(address),let bits=CameraWiFiRoute.ipv4(mask),
                  CameraWiFiRoute.isLocal(ip),bits != 0, (~bits) >= 3,
                  ((~bits) & ((~bits) &+ 1)) == 0 else{return nil}
            let base=ip & bits
            guard ip != base,ip != (base | ~bits) else{return nil}
            self.address=ip;self.mask=bits
        }
        func containsHost(_ ip:UInt32)->Bool{
            let base=address & mask
            return CameraWiFiRoute.isLocal(ip) && (ip & mask)==base &&
                ip != address && ip != base && ip != (base | ~mask)
        }
    }
    static func ipv4(_ raw:String)->UInt32? {
        let parts=raw.split(separator:".",omittingEmptySubsequences:false)
        guard parts.count==4 else{return nil}
        var ip:UInt32=0
        for part in parts {
            guard !part.isEmpty,part.utf8.allSatisfy({ (48...57).contains($0) }),let octet=UInt8(part) else{return nil}
            ip=(ip << 8)|UInt32(octet)
        }
        return ip
    }
    static func format(_ ip:UInt32)->String{
        [24,16,8,0].map{String((ip >> $0) & 255)}.joined(separator:".")
    }
    static func isLocal(_ ip:UInt32)->Bool {
        ip >> 24==10 || ip >> 16==0xc0a8 || (ip >> 20)==0xac1 || ip >> 16==0xa9fe
    }
    static func candidate(subnets:[Subnet],gateways:[String])->String?{
        // Only a reported gateway reachable on a current Wi-Fi local subnet.
        for raw in gateways {
            guard let ip=ipv4(raw),subnets.contains(where:{$0.containsHost(ip)}) else{continue}
            return format(ip)
        }
        let sony:UInt32=0xc0a87a01
        if subnets.contains(where:{$0.containsHost(sony)}){return format(sony)}
        // RawLab's observed gateway fallback: network + 1. Never guess where
        // link-local is the only address (DHCP likely not ready), a /15 or
        // larger network, or multiple subnets would yield ambiguous guesses.
        let local=Set(subnets.filter{$0.address >> 16 != 0xa9fe && $0.mask.leadingZeroBitCount==0 && $0.mask.nonzeroBitCount>=16}.compactMap{ subnet->UInt32? in
            let first=(subnet.address & subnet.mask) &+ 1
            return subnet.containsHost(first) ? first:nil
        })
        guard local.count==1,let first=local.first else{return nil}
        return format(first)
    }
}

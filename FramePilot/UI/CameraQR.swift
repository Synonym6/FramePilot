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

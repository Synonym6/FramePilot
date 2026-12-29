import Foundation

@main
struct CameraQRTests {
    static func main() throws {
        let cases: [(String, String, String)] = [
            ("W01:S:ZZ12;P:dummy123;C:ZV-E10;M:000000000000;", "DIRECT-ZZ12:ZV-E10", "dummy123"),
            ("W01:S:ZZ12:ZV-E10;P:dummy123;C:ZV-E10;M:000000000000", "DIRECT-ZZ12:ZV-E10", "dummy123"),
            ("W01:\nS: DIRECT-ZZ12:ZV-E10\nP: dummy123\nC: ZV-E10\nM: 000000000000", "DIRECT-ZZ12:ZV-E10", "dummy123"),
            ("WIFI:T:WPA;S:DIRECT-ZZ12:ZV-E10;P:dummy123;;", "DIRECT-ZZ12:ZV-E10", "dummy123"),
            (#"WIFI:T:WPA;S:DIRECT-ZZ12\;X:ZV-E10;P:dummy\;123;;"#, "DIRECT-ZZ12;X:ZV-E10", "dummy;123")
        ]
        for (raw, ssid, pass) in cases {
            let qr = try CameraQR.parse(raw)
            precondition(qr.ssid == ssid && qr.password == pass)
        }
        let invalid = [
            "", "https://example.invalid", "W01:M:000000000000", "WIFI:T:nopass;S:DIRECT-TEST;;",
            "WIFI:T:WPA;S:HomeNetwork;P:dummy123;;", "W01:S:TEST;P:short",
            "W01:S:TEST;P:dummy123;S:OTHER", "WIFI:T:WPA;S:DIRECT-TEST;P:dummy123\\",
            "W01:S:DIRECT-;P:dummy123",
            "W01:S:ZZ12;P:dummy123;C:ILCE-7CM2;",
            "WIFI:T:WPA;S:DIRECT-TEST;P:dummy123;;", "W01:S:" + String(repeating: "A", count: 40) + ";P:dummy123",
            "W01:S:TEST;P:dummy123;C:" + String(repeating: "A", count: 1100)
        ]
        for raw in invalid {
            do {
                _ = try CameraQR.parse(raw)
                fatalError("Unexpected successful QR parse")
            } catch CameraQR.ParseError.invalid {}
        }
        print("PASS \(cases.count + invalid.count) QR fixture cases")
    }
}

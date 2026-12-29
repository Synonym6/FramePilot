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
        // A genuine camera route may use a different DHCP subnet from the
        // common Sony .122 network. The route is selected before any PTP request.
        func subnet(_ ip:String,_ mask:String="255.255.255.0")->CameraWiFiRoute.Subnet {
            CameraWiFiRoute.Subnet(address:ip,mask:mask)!
        }
        let routes:[([CameraWiFiRoute.Subnet],[String],String?)]=[
            ([subnet("192.168.122.20")],[],"192.168.122.1"),
            ([subnet("192.168.122.20")],["192.168.122.254"],"192.168.122.254"),
            ([subnet("192.168.1.20")],["192.168.1.1"],"192.168.1.1"),
            ([subnet("192.168.49.20")],[],"192.168.49.1"),
            ([subnet("10.47.8.11","255.255.255.248")],[],"10.47.8.9"),
            ([subnet("172.23.1.12")],["172.23.1.2"],"172.23.1.2"),
            ([subnet("192.168.1.20")],["10.0.0.1","8.8.8.8","192.168.1.255","192.168.1.20"],"192.168.1.1"),
            ([subnet("192.168.122.20")],["8.8.8.8","192.168.122.0"],"192.168.122.1"),
            ([subnet("192.168.1.20"),subnet("192.168.49.20")],["192.168.49.254"],"192.168.49.254"),
            ([subnet("192.168.1.20"),subnet("192.168.49.20")],[],nil),
            ([subnet("169.254.12.35","255.255.0.0")],[],nil),
            ([subnet("10.0.2.3","255.0.0.0")],[],nil),
            ([subnet("192.168.1.1")],[],nil),
            ([],["192.168.122.1"],nil)
        ]
        for (subnets,gateways,expected) in routes{
            precondition(CameraWiFiRoute.candidate(subnets:subnets,gateways:gateways)==expected)
        }
        let invalidSubnet:[(String,String)]=[
            ("8.8.8.8","255.255.255.0"),
            ("192.168.1.0","255.255.255.0"),
            ("192.168.1.255","255.255.255.0"),
            ("192.168.1.24","255.0.255.0"),
            ("192.168.1.24","0.0.0.0"),
            ("192.168.1.24","255.255.255.255"),
            ("192.168.+1.24","255.255.255.0"),
            ("127.0.0.1","255.0.0.0")
        ]
        for (ip,mask) in invalidSubnet{precondition(CameraWiFiRoute.Subnet(address:ip,mask:mask)==nil)}
        print("PASS \(cases.count + invalid.count) QR and \(routes.count + invalidSubnet.count) route fixture cases")
    }
}

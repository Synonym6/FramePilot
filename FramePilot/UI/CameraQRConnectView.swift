import SwiftUI
import UIKit
import AVFoundation
import VisionKit
import NetworkExtension
import Darwin

/// Resolves only the active Wi-Fi interface (en0), never cellular or VPN.
/// Sony direct networks commonly use 192.168.122.1. Do not guess the
/// gateway of any other subnet: the manual IP/PC Remote path is separate.
/// The transport must still verify the camera before enabling actions.
enum CameraWiFiAddress {
    static func candidate() -> String? {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let start = interfaces else { return nil }
        defer { freeifaddrs(interfaces) }
        var pointer: UnsafeMutablePointer<ifaddrs>? = start
        while let current = pointer {
            let item = current.pointee
            pointer = item.ifa_next
            guard String(cString: item.ifa_name) == "en0",
                  let address = item.ifa_addr, let mask = item.ifa_netmask,
                  Int32(address.pointee.sa_family) == AF_INET,
                  Int32(mask.pointee.sa_family) == AF_INET else { continue }
            let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            let bits = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            let sony: UInt32 = 0xc0a87a01
            guard ip >> 8 == sony >> 8, bits != 0, (~bits) >= 3,
                  (sony & bits) == (ip & bits), ip != sony else { continue }
            return "192.168.122.1"
        }
        return nil
    }
}

@MainActor
struct CameraQRConnectView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    let connect: (_ joinedBySystem: Bool) -> Void
    @State private var credential: CameraQR?
    @State private var scanError: String?
    @State private var waitingForManual = false
    @State private var leftForSettings = false
    @State private var joining = false
    @State private var permissionDenied = false
    @State private var scannerReady = false
    @State private var attempt = UUID()
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("QR-код камеры")
                        .font(.title2.bold())
                    Text("На Sony: Сеть → Управл. со смартф. → Вкл. → Подключение. Наведите iPhone на QR-код на экране камеры.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    if let credential {
                        // Only the network name is shown; password is copied
                        // locally by explicit choice and never written to disk.
                        Label("Сеть камеры", systemImage: "wifi")
                            .font(.headline)
                        Text(credential.ssid)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                        if joining {
                            ProgressView("Подключаемся к Wi-Fi…")
                                .padding(.vertical, 12)
                        }
                        if waitingForManual {
                            Text("iOS не разрешила автоматическое подключение. Откройте Настройки → Wi-Fi, выберите эту сеть и вставьте пароль. Вернитесь сюда: приложение попробует подключиться к камере.")
                                .foregroundStyle(.secondary)
                            Button {
                                UIPasteboard.general.setItems(
                                    [["public.utf8-plain-text": credential.password]],
                                    options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)]
                                )
                                copied = true
                            } label: {
                                Label(copied ? "Пароль скопирован" : "Скопировать пароль", systemImage: "doc.on.doc")
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }.buttonStyle(.bordered)
                            Button { finish() } label: {
                                Text("Я подключился к Wi-Fi камеры")
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }.buttonStyle(.borderedProminent)
                        }
                        if !joining {
                            Button("Сканировать другой QR-код") { resetScan() }
                                .frame(minHeight: 44)
                        }
                    } else if scannerReady {
                        QRScannerSurface(onValid: accept, onError: { scanError = $0 })
                            .frame(height: 275)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .accessibilityLabel("Сканер QR-кода Sony")
                    } else if permissionDenied {
                        Text("Доступ к камере недоступен. Разрешите его в настройках iPhone или подключитесь к Wi-Fi камеры вручную.")
                            .foregroundStyle(.secondary)
                        Button("Открыть настройки приложения") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }.frame(minHeight: 44)
                    } else {
                        ProgressView("Запускаем сканер…").padding(.vertical, 20)
                    }
                    if let scanError {
                        Label(scanError, systemImage: "exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                    if credential == nil {
                        Button { finish() } label: {
                            Text("Я уже подключён к Wi-Fi камеры")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }.buttonStyle(.bordered)
                    }
                }
                .padding(22)
                .frame(maxWidth: 600, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Подключение по QR")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
        .onAppear { authorizeScanner() }
        .onDisappear {
            attempt = UUID()
            credential = nil
        }
        .onChange(of: phase) { newPhase in
            if newPhase == .background && waitingForManual { leftForSettings = true }
            if newPhase == .active && leftForSettings && waitingForManual {
                finish()
            } else if newPhase == .active && permissionDenied {
                authorizeScanner()
            }
        }
    }

    private func authorizeScanner() {
        guard DataScannerViewController.isSupported else {
            permissionDenied = true
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            scannerReady = DataScannerViewController.isAvailable
            permissionDenied = !scannerReady
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    scannerReady = granted && DataScannerViewController.isAvailable
                    permissionDenied = !scannerReady
                }
            }
        default:
            permissionDenied = true
        }
    }

    private func resetScan() {
        credential = nil
        scanError = nil
        copied = false
        waitingForManual = false
        leftForSettings = false
        joining = false
        attempt = UUID()
        authorizeScanner()
    }

    private func accept(_ item: CameraQR) {
        guard credential == nil, !joining else { return }
        credential = item
        scanError = nil
        joining = true
        let thisAttempt = UUID()
        attempt = thisAttempt
        let configuration = NEHotspotConfiguration(ssid: item.ssid, passphrase: item.password, isWEP: false)
        configuration.joinOnce = true
        // Requires Hotspot Configuration entitlement and explicit iOS user
        // approval. Sideloaded builds without it use the manual Wi-Fi fallback.
        NEHotspotConfigurationManager.shared.apply(configuration) { error in
            let nsError = error as NSError?
            let alreadyAssociated = nsError?.domain == NEHotspotConfigurationErrorDomain && nsError?.code == NEHotspotConfigurationError.alreadyAssociated.rawValue
            let ready = error == nil || alreadyAssociated
            DispatchQueue.main.async {
                guard thisAttempt == attempt else { return }
                if ready {
                    // apply() success means configuration was accepted, not
                    // necessarily that Wi-Fi has an assigned IP yet.
                    finish(joinedBySystem: !alreadyAssociated)
                } else {
                    joining = false
                    waitingForManual = true
                }
            }
        }
    }

    private func finish(joinedBySystem: Bool = false) {
        attempt = UUID()
        credential = nil
        waitingForManual = false
        leftForSettings = false
        joining = false
        dismiss()
        connect(joinedBySystem)
    }
}

/// Native Apple live scanner. The view and session exist only in the scanner
/// sheet. On invalid input no URL is opened, and no credentials are logged.
@MainActor
private struct QRScannerSurface: UIViewControllerRepresentable {
    let onValid: (CameraQR) -> Void
    let onError: (String) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(valid: onValid, error: onError) }
    func makeUIViewController(context: Context) -> Container {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isPinchToZoomEnabled: true,
            isGuidanceEnabled: true,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        return Container(scanner: scanner, error: onError)
    }
    func updateUIViewController(_ controller: Container, context: Context) {}
    static func dismantleUIViewController(_ controller: Container, coordinator: Coordinator) {
        controller.scanner.stopScanning()
    }

    final class Container: UIViewController {
        let scanner: DataScannerViewController
        let error: (String) -> Void
        init(scanner: DataScannerViewController, error: @escaping (String) -> Void) {
            self.scanner = scanner
            self.error = error
            super.init(nibName: nil, bundle: nil)
        }
        required init?(coder: NSCoder) { return nil }
        override func viewDidLoad() {
            super.viewDidLoad()
            addChild(scanner)
            scanner.view.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(scanner.view)
            NSLayoutConstraint.activate([
                scanner.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                scanner.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                scanner.view.topAnchor.constraint(equalTo: view.topAnchor),
                scanner.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
            ])
            scanner.didMove(toParent: self)
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            do { try scanner.startScanning() }
            catch { self.error("Не удалось запустить сканер. Подключитесь к Wi-Fi камеры вручную.") }
        }
        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            scanner.stopScanning()
        }
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let valid: (CameraQR) -> Void
        let error: (String) -> Void
        var consumed = false
        init(valid: @escaping (CameraQR) -> Void, error: @escaping (String) -> Void) {
            self.valid = valid
            self.error = error
        }
        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                guard !consumed, case .barcode(let barcode) = item, let payload = barcode.payloadStringValue else { continue }
                if let parsed = try? CameraQR.parse(payload) {
                    consumed = true
                    dataScanner.stopScanning()
                    valid(parsed)
                } else {
                    error("Это не QR-код подключения камеры Sony. Откройте на камере меню подключения к смартфону.")
                }
            }
        }
        func dataScanner(_ dataScanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            self.error("Сканер недоступен. Подключитесь к Wi-Fi камеры вручную.")
        }
    }
}

import SwiftUI
import Combine
import UniformTypeIdentifiers
import UIKit
import AVKit

private let fpBackground = Color(red: 0.045, green: 0.052, blue: 0.063)
private let fpPanel = Color(red: 0.086, green: 0.099, blue: 0.118)
private let fpBorder = Color.white.opacity(0.10)
private let fpAccent = Color(red: 0.35, green: 0.88, blue: 0.76)
private let fpMuted = Color(red: 0.58, green: 0.64, blue: 0.71)

/// Keep the system switch appearance while making the entire row the sole
/// physical activation surface. On iOS 26, a native Toggle inside a live
/// monitor/scroll sheet has intermittently ignored valid switch-thumb taps.
/// A single Button avoids separate track and row handlers (double toggling).
@MainActor
private struct FPFullRowToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 12) {
                configuration.label
                    .foregroundStyle(.primary)
                Spacer(minLength: 12)
                // Visual system switch only. It must not also receive taps
                // or appear as a second accessibility element.
                Toggle(configuration)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .fixedSize(horizontal: true, vertical: false)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Expose the original binding through a native Switch semantic
        // representation, rather than a second visible or tappable switch.
        // VoiceOver can activate through this representation; direct touch
        // on the whole row invokes the single Button above.
        .accessibilityRepresentation {
            Toggle(configuration).toggleStyle(.switch)
        }
    }
}

// Original field-monitor UI. The view never synthesizes a camera frame.
@MainActor
struct FramePilotView: View {
    @ObservedObject var camera: CameraSession
    @ObservedObject var processor: MonitorProcessor
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("monitor.host") private var host = ""
    @AppStorage("monitor.keepAwake") private var keepAwake = true
    @AppStorage("monitor.grid") private var showGrid = false
    @AppStorage("monitor.guide") private var guide = MonitorGuide.none.rawValue
    @AppStorage("monitor.desqueeze") private var desqueeze = 1.0

    @State private var showConnection = false
    @State private var showCameraQR = false
    @State private var discoveringCamera = false
    @State private var smartphoneAddress = ""
    @State private var showSmartphoneAddress = false
    @State private var discoveryID = UUID()
    @State private var discoveredCameraHint: String?
    @State private var discoveryTask: Task<Void, Never>?
    @State private var activeTool: MonitorTool?
    @State private var selectedProperty: PropertySelection?
    @State private var propertySelectionError: String?
    @State private var pendingProperty: UInt16?
    #if DEBUG
    @State private var fixtureProperties = FramePilotView.makePropertyFixtures()
    #endif
    @State private var locked = false
    @State private var showDiagnostics = false
    @State private var diagnosticCopied = false
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1
    @State private var lastFrameAt: Date?
    @State private var stale = false
    @State private var inspectorEnabled = false
    @State private var inspectorPoint: CGPoint?
    @State private var inspectorText: String?
    @State private var touchAFEnabled = false
    @State private var lastProcessedAt: Date?
    @State private var processingStale = false

    private let ticker = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    private var connected: Bool {
        if case .connected = camera.status { return true }
        return false
    }
    private var connecting: Bool {
        if case .connecting = camera.status { return true }
        return false
    }
    private var effectiveZoom: CGFloat { min(max(zoom * pinch, 1), 4) }
    private var currentGuide: MonitorGuide { MonitorGuide(rawValue: guide) ?? .none }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            VStack(spacing: wide ? 6 : 12) {
                header(wide: wide, compact: geo.size.width < 420)
                if wide {
                    HStack(alignment: .top, spacing: 10) {
                        VStack(spacing: 8) {
                            monitor(wide: true)
                            if !locked { cameraControls(wide: true) }
                        }
                        if !locked { tools(vertical: true) }
                    }
                } else {
                    monitor(wide: false)
                    if !locked {
                        tools(vertical: false)
                        cameraControls(wide: false)
                    }
                }
                if !locked && !wide {
                    footer(wide: wide)
                }
            }
            .padding(.horizontal, wide ? 8 : 14)
            .padding(.vertical, wide ? 2 : 8)
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .background(fpBackground.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showConnection) {
            connectionSheet
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $activeTool) { tool in
            toolSheet(tool)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $selectedProperty) { selection in
            propertySheet(selection.code)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationContentInteraction(.scrolls)
        }
        .sheet(isPresented: $showDiagnostics) {
            diagnosticsSheet
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .onReceive(camera.$frame) { image in
            guard let image, connected || camera.demoMode else {
                lastFrameAt = nil
                stale = false
                return
            }
            lastFrameAt = .now
            stale = false
            processor.submit(image)
        }
        .onReceive(camera.$canTouchFocus) { supported in
            if !supported { touchAFEnabled = false }
        }
        .onReceive(processor.$preview) { output in
            lastProcessedAt = output == nil ? nil : .now
            processingStale = false
        }
        .onReceive(ticker) { now in
            let nextStale = (connected || camera.demoMode) && (lastFrameAt.map { now.timeIntervalSince($0) > 1.5 } ?? false)
            if stale != nextStale { stale = nextStale }
            let delayed = (connected || camera.demoMode) && processor.preview != nil && (lastProcessedAt.map { now.timeIntervalSince($0) > 1.5 } ?? false)
            if processingStale != delayed { processingStale = delayed }
            if !hasFreshProcessedFrame(at: now) {
                if inspectorPoint != nil || inspectorText != nil { inspectorPoint = nil; inspectorText = nil }
            }
            // An effect change invalidates the displayed overlay until the new
            // generation renders. It must not end a healthy existing clip
            // by itself; genuinely aged source/output still stops recording.
            if !hasFreshProcessedFrame(at: now, requireCurrentSettings: false),
               processor.monitorRecording || processor.monitorPreparing {
                processor.stopMonitorRecording()
            }
        }
        .onReceive(camera.$isBusy) { busy in
            if !busy { pendingProperty = nil }
        }
        .onReceive(camera.$status) { state in
            if case .connected = state {
                if let frame = camera.frame { processor.submit(frame); lastFrameAt = .now }
                showConnection = false
            } else {
                if !propertyFixturesEnabled { selectedProperty = nil }
                pendingProperty = nil
                lastFrameAt = nil
                stale = false
                zoom = 1
                processor.clear()
                inspectorPoint = nil
                inspectorText = nil
                touchAFEnabled = false
                lastProcessedAt = nil
                processingStale = false
            }
            if case .connected = state {
                UIApplication.shared.isIdleTimerDisabled = keepAwake && scenePhase == .active
            } else {
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }
        .onChange(of: keepAwake) { _ in updateIdleTimer() }
        .onChange(of: scenePhase) { phase in
            updateIdleTimer()
            // Finish an active clip on loss of foreground. A microphone
            // permission prompt may temporarily be inactive, so only cancel
            // a pending permission request if the app actually backgrounds.
            if phase == .background || (phase == .inactive && processor.monitorRecording) {
                processor.stopMonitorRecording()
            }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            if processor.monitorRecording || processor.monitorPreparing { processor.stopMonitorRecording() }
        }
    }

    private func hasFreshProcessedFrame(at now: Date = .now, requireCurrentSettings: Bool = true) -> Bool {
        guard (connected || camera.demoMode), camera.frame != nil, processor.preview != nil,
              processor.previewFresh, !requireCurrentSettings || processor.previewMatchesSettings,
              let sourceAt = lastFrameAt, let outputAt = lastProcessedAt else { return false }
        let sourceAge = now.timeIntervalSince(sourceAt)
        let outputAge = now.timeIntervalSince(outputAt)
        return sourceAge >= 0 && sourceAge <= 1.5 && outputAge >= 0 && outputAge <= 1.5
    }

    private func canBeginMonitorClip() -> Bool {
        connected && !camera.demoMode && scenePhase == .active && hasFreshProcessedFrame()
            && !processor.monitorPreparing && !processor.monitorFinalizing && !processor.monitorRecording
    }

    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = connected && keepAwake && scenePhase == .active
    }

    // MARK: Header

    private func header(wide: Bool, compact: Bool) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "viewfinder")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(fpAccent)
                if !wide {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("FramePilot")
                            .font(.system(size: compact ? 15 : 19, weight: .semibold, design: .rounded))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        if !compact {
                            Text("ПОЛЕВОЙ МОНИТОР")
                                .font(.system(size: 9, weight: .medium))
                                .tracking(1.25)
                                .foregroundStyle(fpMuted)
                        }
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("FramePilot, полевой монитор")
            Spacer(minLength: 4)
            statusChip
            if connected, camera.recording == true {
                HStack(spacing: 4) {
                    Circle().fill(Color.red).frame(width: 8, height: 8)
                    Text("REC").font(.system(size: 12, weight: .semibold, design: .monospaced))
                }
                .foregroundStyle(.red)
                .accessibilityLabel("Камера записывает видео")
            }
            if processor.monitorRecording {
                Image(systemName: "record.circle.fill")
                    .foregroundStyle(fpAccent)
                    .accessibilityLabel("Записывается локальный клип")
            }
            if wide && !locked {
                Button { showDiagnostics = true } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: 18, weight: .medium))
                        .frame(width: 44, height: 44)
                        .background(fpPanel, in: RoundedRectangle(cornerRadius: 13))
                }.buttonStyle(.plain).accessibilityLabel("Диагностика подключения и настройки")
                    .accessibilityIdentifier("fp.diagnostics")
            }
            if !locked {
                Button {
                    showConnection = true
                } label: {
                    Image(systemName: connected ? "link" : "cable.connector")
                        .font(.system(size: 19, weight: .medium))
                        .frame(width: 44, height: 44)
                        .background(fpPanel, in: RoundedRectangle(cornerRadius: 13))
                }
                .buttonStyle(.plain)
                .foregroundStyle(connected ? fpAccent : .white)
                .accessibilityLabel("Подключение камеры")
                .accessibilityIdentifier("fp.connect.open")
            }
            Button {
                locked.toggle()
                if locked { activeTool = nil; selectedProperty = nil; showConnection = false; showDiagnostics = false }
            } label: {
                Image(systemName: locked ? "lock.fill" : "lock.open")
                    .font(.system(size: 18, weight: .medium))
                    .frame(width: 44, height: 44)
                    .background(locked ? fpAccent : fpPanel, in: RoundedRectangle(cornerRadius: 13))
                    .foregroundStyle(locked ? .black : .white)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(locked ? "Разблокировать интерфейс" : "Заблокировать интерфейс")
            .accessibilityIdentifier("fp.lock")
        }
        .frame(minHeight: 44)
    }

    private var statusChip: some View {
        HStack(spacing: 7) {
            if connecting {
                ProgressView().tint(fpAccent)
                    .scaleEffect(0.72)
                    .frame(width: 13, height: 13)
            } else {
                Circle()
                    .fill(camera.demoMode ? Color.orange : connected ? (stale ? Color.orange : fpAccent) : fpMuted)
                    .frame(width: 7, height: 7)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(camera.demoMode ? "DEMO" : connected ? (camera.model.isEmpty ? "Камера" : camera.model) : (connecting ? "Подключение" : "Не подключено"))
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                if camera.demoMode || connected || connecting {
                    Text(camera.demoMode ? "Синтетическая шкала" : stale ? "Кадр устарел" : connected ? "Подключено" : "Ожидаем камеру")
                        .font(.system(size: 10))
                        .foregroundStyle(stale ? .orange : fpMuted)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(fpPanel, in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("fp.status")
    }

    // MARK: Monitor

    private func monitor(wide: Bool) -> some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                RoundedRectangle(cornerRadius: 16).fill(.black)
                if connected || camera.demoMode, let source = camera.frame {
                    // Processor owns actual rendered frame, while raw source
                    // determines whether there is a real connection and image.
                    video(source: source, available: size)
                    monitorHUD(wide: wide)
                    if camera.demoMode {
                        VStack {
                            Spacer()
                            HStack {
                                Text("DEMO · КАМЕРА НЕ ПОДКЛЮЧЕНА")
                                    .font(.system(size: 10, weight: .semibold))
                                    .padding(.horizontal, 8).padding(.vertical, 6)
                                    .background(Color.black.opacity(0.86), in: Capsule())
                                    .foregroundStyle(.orange)
                                Spacer(minLength: 0)
                            }
                        }
                        .padding(9)
                        .allowsHitTesting(false)
                    }
                    if stale {
                        VStack {
                            Spacer()
                            Label("Последний кадр — сигнала нет", systemImage: "exclamationmark.triangle")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .background(Color.orange.opacity(0.86), in: Capsule())
                                .padding(.bottom, 12)
                        }
                        .allowsHitTesting(false)
                    }
                    if processor.settings.scope != .off, let scope = processor.scope, hasFreshProcessedFrame() {
                        scopeOverlay(scope, available: size)
                    }
                } else {
                    noSignal(wide: wide)
                }
                if locked {
                    VStack {
                        Spacer()
                        HStack(spacing: 5) {
                            Image(systemName: "lock.fill")
                            Text("Экран заблокирован")
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.black.opacity(0.78), in: Capsule())
                        .padding(.bottom, 8)
                    }
                    .allowsHitTesting(false)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(fpBorder, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Изображение с камеры")
        .accessibilityValue(hasFreshProcessedFrame()
                            ? (processor.settings.scope != .off && processor.scope != nil ? "Обработанный кадр · Скоп готов" : "Обработанный кадр")
                            : "Ожидаем обработанный кадр")
        .accessibilityIdentifier("fp.monitor")
    }

    private func video(source: UIImage, available: CGSize) -> some View {
        // De-squeeze changes the display geometry, not the original signal
        // or the input to scopes/LUTs. Keep pixel aspect honest.
        let displayedPreview = hasFreshProcessedFrame() ? processor.preview : nil
        let image = displayedPreview ?? source
        let geometry = MonitorGeometry(source: image.size, viewport: available, desqueeze: desqueeze, zoom: effectiveZoom)
        let fit = geometry.fitSize
        let width = fit.width
        let height = fit.height
        let layers = ZStack {
            if processor.settings.chromaKey, let reference = processor.overlayReference {
                Image(uiImage: reference)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: width, height: height)
                    .opacity(processor.referenceOpacity)
                    .allowsHitTesting(false)
            }
            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: width, height: height)
                .accessibilityLabel(displayedPreview != nil ? "Обработанный кадр" : "Исходный мониторинговый кадр")
                .accessibilityIdentifier(displayedPreview != nil ? "fp.preview.processed" : "fp.preview.raw")
            if displayedPreview != nil, let overlay = processor.overlay {
                Image(uiImage: overlay)
                    .resizable()
                    .interpolation(.none)
                    .frame(width: width, height: height)
                    .allowsHitTesting(false)
            }
            if !processor.settings.chromaKey, let reference = processor.overlayReference {
                Image(uiImage: reference)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: width, height: height)
                    .opacity(processor.referenceOpacity)
                    .allowsHitTesting(false)
            }
            if showGrid || currentGuide != .none {
                GuideOverlay(showGrid: showGrid, guide: currentGuide)
                    .frame(width: width, height: height)
                    .allowsHitTesting(false)
            }
            if inspectorEnabled, displayedPreview != nil, let point = inspectorPoint {
                Image(systemName: "plus.circle")
                    .font(.system(size: 18 / max(effectiveZoom, 1), weight: .semibold))
                    .foregroundStyle(fpAccent)
                    .position(x: width * point.x, y: height * point.y)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: fit.width, height: fit.height)
        .scaleEffect(geometry.zoom)
        .frame(width: geometry.viewport.width, height: geometry.viewport.height)
        .clipped()

        return layers
            .gesture(
                MagnificationGesture()
                    .updating($pinch) { value, state, _ in
                        if !locked { state = value }
                    }
                    .onEnded { value in
                        if !locked { zoom = min(max(zoom * value, 1), 4) }
                    }
            )
            .onTapGesture(count: 2) { if !locked && !inspectorEnabled && !touchAFEnabled { zoom = 1 } }
            .simultaneousGesture(
                SpatialTapGesture().onEnded { event in
                    guard (inspectorEnabled || touchAFEnabled), !locked, !stale else { return }
                    guard let point = geometry.normalizedPoint(event.location) else { return }
                    if inspectorEnabled {
                        // Never inspect the previous processed frame while
                        // the current view shows an unprocessed source.
                        guard displayedPreview != nil, hasFreshProcessedFrame(),
                              let current = processor.preview, current === image else {
                            inspectorPoint = nil
                            inspectorText = nil
                            return
                        }
                        inspectorPoint = point
                        inspectorText = processor.sample(x: Double(point.x), y: Double(point.y))
                    } else if touchAFEnabled && camera.canTouchFocus && !camera.isBusy {
                        camera.touchFocus(x: Double(point.x), y: Double(point.y))
                    }
                }
            )
            .accessibilityHint(inspectorEnabled ? "Коснитесь изображения, чтобы измерить цвет" : (touchAFEnabled ? "Коснитесь изображения для автофокуса" : "Увеличение двумя пальцами; двойное касание сбрасывает масштаб"))
    }

    private func monitorHUD(wide: Bool) -> some View {
        VStack {
            HStack(spacing: 5) {
                HStack(spacing: 5) {
                    Circle().fill(stale ? Color.orange : fpAccent).frame(width: 6, height: 6)
                    Text(camera.demoMode ? (stale ? "DEMO HOLD" : "DEMO") : (stale ? "HOLD" : "LIVE"))
                    if !processor.resolution.isEmpty {
                        Text(processor.resolution).foregroundStyle(fpMuted)
                    }
                    if camera.fps > 0 {
                        Text(String(format: "%.1f FPS", camera.fps)).foregroundStyle(fpMuted)
                    }
                }
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .lineLimit(1)
                .padding(.horizontal, 8).padding(.vertical, 6)
                .background(.black.opacity(0.8), in: Capsule())
                Spacer()
                if effectiveZoom > 1.02 || desqueeze != 1 {
                    Text(String(format: "%.1f×  ·  %.2f:1", Double(effectiveZoom), desqueeze))
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .background(.black.opacity(0.8), in: Capsule())
                }
            }
            if (connected || camera.demoMode) && !stale && !hasFreshProcessedFrame() {
                HStack {
                    Spacer()
                    Label(processor.preview == nil ? "Оригинальный поток · ждём обработку" :
                          !processor.previewMatchesSettings && processor.previewFresh ?
                          "Оригинальный поток · обновляем обработку" : "Оригинальный поток · обработка задерживается", systemImage: "hourglass")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .background(.black.opacity(0.84), in: Capsule())
                        .foregroundStyle(.orange)
                }
            }
            if inspectorEnabled, hasFreshProcessedFrame(), let value = inspectorText {
                HStack {
                    Spacer()
                    Text(value)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(.black.opacity(0.84), in: Capsule())
                        .foregroundStyle(fpAccent)
                }
            }
            Spacer(minLength: 0)
            if wide && !locked && (!camera.diagnostic.isEmpty || camera.isBusy) {
                HStack {
                    Text(camera.isBusy ? "Выполняется команда…" : camera.diagnostic)
                        .font(.system(size: 10, weight: .medium))
                        .lineLimit(1)
                        .frame(maxWidth: 245, alignment: .leading)
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .background(.black.opacity(0.78), in: Capsule())
                        .foregroundStyle(fpMuted)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(9)
        .allowsHitTesting(false)
    }

    private func scopeOverlay(_ image: UIImage, available: CGSize) -> some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(scopeTitle(processor.settings.scope).uppercased())
                            .font(.system(size: 9, weight: .semibold))
                            .tracking(0.6).lineLimit(1).minimumScaleFactor(0.65)
                        Spacer(minLength: 0)
                        Text(processor.settings.scopesPostLUT ? "POST" : "PRE")
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundStyle(fpAccent)
                    }
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.none)
                        .aspectRatio(contentMode: .fit)
                        .frame(height: min(105, max(45, available.height * 0.28)))
                        .accessibilityLabel("Изображение скопа")
                        .accessibilityIdentifier("fp.scope.overlay")
                }
                .padding(7)
                .frame(width: min(190, max(100, available.width * 0.38)))
                .background(.black.opacity(0.86), in: RoundedRectangle(cornerRadius: 9))
                .overlay {
                    RoundedRectangle(cornerRadius: 9).strokeBorder(fpBorder, lineWidth: 1)
                }
            }
        }
        .padding(10)
        .allowsHitTesting(false)
    }

    private func noSignal(wide: Bool) -> some View {
        VStack(spacing: wide ? 8 : 14) {
            Image(systemName: connecting ? "cable.connector" : "video.slash")
                .font(.system(size: wide ? 25 : 39, weight: .light))
                .foregroundStyle(fpMuted)
                .accessibilityHidden(true)
            Text(camera.demoMode ? "Ожидаем тестовую шкалу" : connected ? "Ожидаем изображение" : connecting ? "Подключение к камере…" : "Нет сигнала")
                .font(.system(size: wide ? 18 : 24, weight: .semibold))
                .multilineTextAlignment(.center)
            if !wide {
                Text(connected ? "Первый кадр появится после запуска Live View на камере." : "Подключите Sony ZV‑E10 кабелем или через локальную сеть.")
                    .font(.subheadline)
                    .foregroundStyle(fpMuted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 260)
            }
            if case .error(let message) = camera.status {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .lineLimit(wide ? 2 : 3)
                    .frame(maxWidth: 360)
            }
            if !locked, !connected {
                Button {
                    showConnection = true
                } label: {
                    Label(connecting ? "Открыть подключение" : "Подключить камеру", systemImage: "link")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                        .background(fpAccent, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(wide ? 9 : 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Tool controls

    private func tools(vertical: Bool) -> some View {
        Group {
            if vertical {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 6) {
                        ForEach(availableTools) { tool in
                            toolButton(tool, vertical: true)
                        }
                    }
                }
                .frame(width: 107)
                .accessibilityIdentifier("fp.tools.strip")
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(availableTools) { tool in
                            toolButton(tool, vertical: false)
                        }
                    }
                    .padding(.vertical, 1)
                }
                .accessibilityIdentifier("fp.tools.strip")
            }
        }
        .accessibilityLabel("Инструменты монитора")
    }

    private var availableTools: [MonitorTool] {
        MonitorTool.allCases.filter { $0 != .focusPull || camera.canFocusPull }
    }

    private func toolButton(_ tool: MonitorTool, vertical: Bool) -> some View {
        let active = toolActive(tool)
        return Button {
            activeTool = tool
        } label: {
            if vertical {
                HStack(spacing: 6) {
                    Image(systemName: tool.icon)
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 21)
                    Text(tool.shortTitle)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 7)
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(active ? fpAccent : fpMuted)
                .background(active ? fpAccent.opacity(0.11) : fpPanel, in: RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(active ? fpAccent.opacity(0.45) : fpBorder, lineWidth: 1) }
            } else {
                VStack(spacing: 5) {
                    Image(systemName: tool.icon)
                        .font(.system(size: 19, weight: .medium))
                    Text(tool.shortTitle)
                        .font(.system(size: 10, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .frame(width: 73, height: 60)
                .foregroundStyle(active ? fpAccent : fpMuted)
                .background(active ? fpAccent.opacity(0.11) : fpPanel, in: RoundedRectangle(cornerRadius: 11))
                .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(active ? fpAccent.opacity(0.45) : fpBorder, lineWidth: 1) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tool.title)
        .accessibilityIdentifier("fp.tool.\(tool.rawValue)")
        .accessibilityValue(active ? "Активно" : "Неактивно")
    }

    private func toolActive(_ tool: MonitorTool) -> Bool {
        switch tool {
        case .zebra: processor.settings.zebra
        case .falseColor: processor.settings.falseColor
        case .peaking: processor.settings.peaking
        case .scope: processor.settings.scope != .off
        case .lut: processor.settings.lutEnabled && processor.lutName != nil
        case .guides: showGrid || currentGuide != .none
        case .view: effectiveZoom > 1.02 || desqueeze != 1
        case .chroma: processor.settings.chromaKey
        case .overlay: processor.overlayReference != nil && processor.referenceOpacity > 0
        case .inspector: inspectorEnabled
        case .clips: processor.monitorRecording
        case .focusPull: camera.canFocusPull
        }
    }

    private func toolSheet(_ tool: MonitorTool) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    switch tool {
                    case .zebra:
                        Toggle("Зебра", isOn: $processor.settings.zebra)
                            .accessibilityIdentifier("fp.zebra.toggle")
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        Text("Выделяет диапазон нормализованной яркости мониторингового сигнала (0–100%). Это не измерение сенсорного RAW IRE.")
                            .foregroundStyle(fpMuted).font(.subheadline)
                        valueSlider("Нижняя граница", value: $processor.settings.zebraLow, range: 0...100, suffix: " %")
                            .onChange(of: processor.settings.zebraLow) { value in
                                if value > processor.settings.zebraHigh { processor.settings.zebraHigh = value }
                            }
                        valueSlider("Верхняя граница", value: $processor.settings.zebraHigh, range: 0...100, suffix: " %")
                            .onChange(of: processor.settings.zebraHigh) { value in
                                if value < processor.settings.zebraLow { processor.settings.zebraLow = value }
                            }
                        Button {
                            processor.settings.zebraLow = 90; processor.settings.zebraHigh = 100
                        } label: {
                            Text("Сбросить диапазон").font(.subheadline)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                    case .falseColor:
                        Toggle("False Color", isOn: $processor.settings.falseColor)
                            .accessibilityIdentifier("fp.falseColor.toggle")
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        Text("Псевдоцвет отражает яркость кадра и помогает оценить экспозицию. Значения относятся к поступившему изображению.")
                            .foregroundStyle(fpMuted).font(.subheadline)
                        falseColorLegend
                        Text("Яркость рассчитывается из 8-битного мониторингового потока: это ориентир, не измерение RAW-сигнала.")
                            .font(.caption).foregroundStyle(fpMuted)
                    case .peaking:
                        Toggle("Focus Peaking", isOn: $processor.settings.peaking)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        Text("Подсветка контрастных границ помогает оценить фокус. Это анализ картинки, а не подтверждение автофокуса камерой.")
                            .font(.subheadline).foregroundStyle(fpMuted)
                        valueSlider("Порог контраста", value: $processor.settings.peakingThreshold, range: 0...1, percent: true)
                    case .scope:
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(scopeOptions.indices, id: \.self) { i in
                                let item = scopeOptions[i]
                                Button {
                                    processor.settings.scope = item.0
                                } label: {
                                    HStack {
                                        Text(item.1)
                                        Spacer()
                                        if processor.settings.scope == item.0 {
                                            Image(systemName: "checkmark").foregroundStyle(fpAccent)
                                        }
                                    }
                                    .padding(.horizontal, 14)
                                    .frame(minHeight: 44)
                                    .background(fpPanel, in: RoundedRectangle(cornerRadius: 10))
                                }
                                .buttonStyle(.plain)
                                .accessibilityValue(processor.settings.scope == item.0 ? "Выбрано" : "Не выбрано")
                                .accessibilityIdentifier("fp.scope.\(item.0.rawValue)")
                            }
                        }
                        Toggle("Анализ после LUT", isOn: $processor.settings.scopesPostLUT)
                            .accessibilityIdentifier("fp.scope.postLUT")
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        Text("PRE анализирует оригинальный сигнал, POST — результат цветового преобразования.")
                            .foregroundStyle(fpMuted).font(.subheadline)
                    case .lut:
                        LUTPanel(processor: processor)
                    case .chroma:
                        Toggle("Chroma Key · зелёный", isOn: $processor.settings.chromaKey)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        valueSlider("Допуск цвета", value: $processor.settings.chromaThreshold, range: 0...1, percent: true)
                        Text("Убирает зелёный фон только в предпросмотре. Для проверки композиции импортируйте фон в инструменте «Наложение».")
                            .font(.subheadline).foregroundStyle(fpMuted)
                    case .overlay:
                        ReferencePanel(processor: processor)
                    case .inspector:
                        Toggle("Измерять цвет касанием", isOn: $inspectorEnabled)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                            .onChange(of: inspectorEnabled) { enabled in
                                if enabled { touchAFEnabled = false }
                                else { inspectorPoint = nil; inspectorText = nil }
                            }
                        Text("После включения коснитесь точки в живом кадре. FramePilot покажет её значение. Масштаб и анаморфная геометрия учитываются.")
                            .font(.subheadline).foregroundStyle(fpMuted)
                        if !hasFreshProcessedFrame() {
                            Label("Инспектор ждёт свежий обработанный кадр", systemImage: "hourglass")
                                .font(.caption).foregroundStyle(fpMuted)
                        } else if let value = inspectorText {
                            Text(value).font(.system(.body, design: .monospaced)).foregroundStyle(fpAccent)
                        }
                    case .clips:
                        MonitorClipPanel(processor: processor, canStart: canBeginMonitorClip()) {
                            if canBeginMonitorClip() { processor.startMonitorRecording() }
                        }
                    case .focusPull:
                        if connected && camera.canFocusPull {
                            Text("Ручной фокус · Near / Far").font(.headline)
                            Text("Дистанционное управление шагом фокусировки, если объектив и камера поддерживают его. Положение A/B не задаётся: абсолютная дистанция неизвестна.")
                                .font(.subheadline).foregroundStyle(fpMuted)
                            forFocusSteps(direction: -1, title: "Ближе")
                            forFocusSteps(direction: 1, title: "Дальше")
                            if camera.isBusy {
                                Label("Камера выполняет команду", systemImage: "hourglass")
                                    .foregroundStyle(fpMuted).font(.caption)
                            }
                        } else {
                            Label("Шаговое управление фокусом недоступно", systemImage: "info.circle")
                            Text("Подключите поддерживаемый объектив, включите MF на камере. Управление появится после подтверждения камерой.")
                                .font(.subheadline).foregroundStyle(fpMuted)
                        }
                    case .guides:
                        Toggle("Сетка третей", isOn: $showGrid)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        Text("Формат кадрирования")
                            .font(.subheadline.weight(.semibold))
                        ForEach(MonitorGuide.allCases) { value in
                            Button {
                                guide = value.rawValue
                            } label: {
                                HStack {
                                    Text(value.title)
                                    Spacer()
                                    if currentGuide == value { Image(systemName: "checkmark").foregroundStyle(fpAccent) }
                                }
                                .padding(.horizontal, 14)
                                .frame(minHeight: 44)
                                .background(fpPanel, in: RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                        }
                        Text("Границы меняют только предпросмотр, не формат записи камеры.")
                            .font(.caption).foregroundStyle(fpMuted)
                    case .view:
                        if camera.canTouchFocus {
                            Toggle("Фокус касанием", isOn: $touchAFEnabled)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                                .onChange(of: touchAFEnabled) { enabled in
                                    if enabled { inspectorEnabled = false; inspectorPoint = nil; inspectorText = nil }
                                }
                            Text("Фокус касанием несовместим с инспектором: активен только один режим.")
                                .font(.caption).foregroundStyle(fpMuted)
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("Масштаб").font(.subheadline.weight(.medium))
                                Spacer()
                                Text(String(format: "%.1f×", Double(zoom))).monospacedDigit()
                            }
                            Slider(value: Binding(get: { Double(zoom) }, set: { zoom = CGFloat($0) }), in: 1...4, step: 0.1)
                                .frame(minHeight: 44).contentShape(Rectangle())
                                .accessibilityLabel("Масштаб")
                        }
                        Text("Анаморфное растяжение")
                            .font(.subheadline.weight(.semibold))
                        ForEach([1.0, 1.25, 1.33, 1.5, 1.8, 2.0], id: \.self) { value in
                            Button {
                                desqueeze = value
                            } label: {
                                HStack {
                                    Text(value == 1 ? "Без растяжения" : String(format: "%.2f×", value))
                                    Spacer()
                                    if abs(desqueeze - value) < 0.001 {
                                        Image(systemName: "checkmark").foregroundStyle(fpAccent)
                                    }
                                }
                                .padding(.horizontal, 14)
                                .frame(minHeight: 44)
                                .background(fpPanel, in: RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                        }
                        Button { zoom = 1; desqueeze = 1 } label: {
                            Text("Сбросить вид").font(.subheadline)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: 600, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(fpBackground)
            .navigationTitle(tool.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { activeTool = nil }
                        .accessibilityIdentifier("fp.sheet.done")
                }
            }
            .tint(fpAccent)
        }
        .toggleStyle(FPFullRowToggleStyle())
        .preferredColorScheme(.dark)
    }

    private func forFocusSteps(direction: Int, title: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold))
            HStack(spacing: 8) {
                ForEach([1, 3, 7], id: \.self) { step in
                    Button {
                        guard connected && camera.canFocusPull && !camera.isBusy else { return }
                        camera.focusStep(direction * step)
                    } label: {
                        Text(String(format: "%+d", direction * step))
                            .font(.system(.body, design: .monospaced).weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(fpPanel, in: RoundedRectangle(cornerRadius: 9))
                    }
                    .buttonStyle(.plain)
                    .disabled(!connected || !camera.canFocusPull || camera.isBusy)
                    .opacity(camera.isBusy ? 0.4 : 1)
                    .accessibilityLabel("\(title), шаг \(step)")
                }
            }
        }
    }

    private var falseColorLegend: some View {
        let bands: [(String, Color)] = [
            ("0–3%", Color(red: 131/255, green: 76/255, blue: 195/255)),
            ("3–10%", Color(red: 50/255, green: 80/255, blue: 204/255)),
            ("10–40%", Color(red: 75/255, green: 96/255, blue: 116/255)),
            ("40–48%", Color(red: 40/255, green: 190/255, blue: 94/255)),
            ("48–58%", Color(red: 126/255, green: 128/255, blue: 132/255)),
            ("58–72%", Color(red: 241/255, green: 130/255, blue: 170/255)),
            ("72–90%", Color(red: 179/255, green: 183/255, blue: 184/255)),
            ("90–97%", Color(red: 255/255, green: 216/255, blue: 55/255)),
            ("97–100%", Color(red: 242/255, green: 51/255, blue: 42/255))
        ]
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
            ForEach(bands.indices, id: \.self) { i in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 4).fill(bands[i].1).frame(width: 20, height: 20)
                    Text(bands[i].0).font(.caption).monospacedDigit()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(7)
                .background(fpPanel, in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .accessibilityElement(children: .contain)
    }

    private let scopeOptions: [(ScopeKind, String)] = [
        (.off, "Выключено"),
        (.histogram, "Гистограмма"),
        (.waveform, "Waveform · яркость"),
        (.rgbParade, "RGB Parade"),
        (.vectorscope, "Vectorscope")
    ]
    private func scopeTitle(_ scope: ScopeKind) -> String {
        scopeOptions.first(where: { $0.0 == scope })?.1 ?? "Скоп"
    }

    // MARK: Camera actions and state

    private func cameraControls(wide: Bool) -> some View {
        Group {
            if wide {
                HStack(spacing: 7) {
                    propertyStrip
                    cameraActions
                }
            } else {
                VStack(spacing: 8) {
                    propertyStrip
                    cameraActions
                }
            }
        }
    }

    private struct PropertySelection: Identifiable {
        let code: UInt16
        var id: UInt16 { code }
    }

    private var propertyFixturesEnabled: Bool {
        #if DEBUG
        return !connected && ProcessInfo.processInfo.arguments.contains("--ui-property-fixtures")
        #else
        return false
        #endif
    }

    private var shownProperties: [CameraProperty] {
        #if DEBUG
        if propertyFixturesEnabled { return fixtureProperties }
        #endif
        return camera.properties
    }

    private var propertyEditingEnabled: Bool {
        (connected || propertyFixturesEnabled) && !locked && !camera.isBusy
    }

    private func propertyID(_ code: UInt16) -> String {
        String(format: "fp.property.%04x", Int(code))
    }

    private var propertyStrip: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            HStack(spacing: 6) {
                if propertyFixturesEnabled {
                    Text("DEMO · параметры")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("fp.property.fixture")
                }
                if shownProperties.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("НАСТРОЙКИ КАМЕРЫ").tracking(0.6)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(fpMuted)
                        Text(connected ? "Нет доступных параметров" : "После подключения")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(fpPanel, in: RoundedRectangle(cornerRadius: 9))
                } else {
                    ForEach(shownProperties, id: \.code) { property in
                        if property.writable && orderedOptions(property).count > 1 {
                            HStack(spacing: 1) {
                                propertyStepButton(property, direction: -1)
                                Button {
                                    propertySelectionError = nil
                                    selectedProperty = PropertySelection(code: property.code)
                                } label: {
                                    parameterLabel(name: property.name, value: property.displayValue, writable: true, pending: pendingProperty == property.code)
                                }
                                .buttonStyle(.plain)
                                .disabled(!propertyEditingEnabled)
                                .accessibilityLabel(property.name)
                                .accessibilityValue(pendingProperty == property.code ? property.displayValue + ", применяется" : property.displayValue)
                                .accessibilityIdentifier(propertyID(property.code))
                                propertyStepButton(property, direction: 1)
                            }
                            .background(fpPanel, in: RoundedRectangle(cornerRadius: 10))
                        } else {
                            parameterLabel(name: property.name, value: property.displayValue, writable: false)
                        }
                    }
                }
            }
        }
        .accessibilityLabel("Параметры камеры")
        .accessibilityIdentifier("fp.properties.strip")
    }

    /// Keep exact wire values. Numeric exposure choices are ordered by the
    /// value a photographer sees, not unsigned wire representations.
    /// Enumerated modes retain the camera's advertised order.
    private func orderedOptions(_ property: CameraProperty) -> [UInt64] {
        var seen = Set<UInt64>()
        let unique = property.options.filter { seen.insert($0).inserted }
        func sortValue(_ v: UInt64) -> Double? {
            switch property.code {
            case 0xD21E:
                let iso = v & 0x00FF_FFFF
                return iso == 0xFF_FFFF ? 0 : Double(iso)
            case 0x5007:
                return v == 0 || v == 0xffff ? Double.greatestFiniteMagnitude : Double(v)
            case 0xD20D:
                let n = (v >> 16) & 0xffff, d = v & 0xffff
                return d == 0 ? Double.greatestFiniteMagnitude : Double(n) / Double(d)
            case 0x5010:
                return Double(Int16(bitPattern: UInt16(truncatingIfNeeded: v)))
            case 0xD20F:
                return Double(v)
            default: return nil
            }
        }
        guard let first = unique.first, sortValue(first) != nil else { return unique }
        return unique.enumerated().sorted {
            let lhs = sortValue($0.element) ?? 0, rhs = sortValue($1.element) ?? 0
            return lhs == rhs ? $0.offset < $1.offset : lhs < rhs
        }.map { $0.element }
    }

    private func neighbor(_ property: CameraProperty, direction: Int) -> UInt64? {
        let options = orderedOptions(property)
        guard let index = options.firstIndex(of: property.value) else { return nil }
        let next = index + direction
        guard options.indices.contains(next) else { return nil }
        return options[next]
    }

    private func propertyStepButton(_ property: CameraProperty, direction: Int) -> some View {
        let enabled = propertyEditingEnabled && property.writable && neighbor(property, direction: direction) != nil
        return Button {
            // Resolve again at the time of the tap; polling may have changed
            // the supported options while this view was on screen.
            guard let latest = shownProperties.first(where: { $0.code == property.code }),
                  let option = neighbor(latest, direction: direction) else { return }
            if applyProperty(code: latest.code, option: option) {
                propertySelectionError = nil
            } else if selectedProperty?.code == latest.code {
                propertySelectionError = "Значение сейчас недоступно. Проверьте текущие настройки камеры."
            }
        } label: {
            Image(systemName: direction < 0 ? "chevron.down" : "chevron.up")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(enabled ? fpAccent : fpMuted.opacity(0.42))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(property.name + (direction < 0 ? ", предыдущее значение" : ", следующее значение"))
        .accessibilityIdentifier(propertyID(property.code) + (direction < 0 ? ".previous" : ".next"))
    }

    @discardableResult
    private func applyProperty(code: UInt16, option: UInt64) -> Bool {
        guard propertyEditingEnabled,
              let property = shownProperties.first(where: { $0.code == code }),
              property.writable, property.options.contains(option) else { return false }
        if property.value == option { return true }
        #if DEBUG
        if propertyFixturesEnabled {
            // Isolated UI test fixture. It never feeds CameraSession or
            // advertises a real connection, and is absent from Release.
            guard let index = fixtureProperties.firstIndex(where: { $0.code == code }) else { return false }
            fixtureProperties[index] = CameraProperty(code: property.code, name: property.name, value: option,
                options: property.options, writable: property.writable, dataType: property.dataType, textValue: property.textValue)
            return true
        }
        #endif
        guard connected else { return false }
        camera.setProperty(property, value: option)
        guard camera.isBusy else { return false }
        pendingProperty = property.code
        return true
    }

    private func propertySheet(_ code: UInt16) -> some View {
        NavigationStack {
            if let property = shownProperties.first(where: { $0.code == code }) {
                let options = orderedOptions(property)
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        propertyStepButton(property, direction: -1)
                        VStack(spacing: 2) {
                            Text(property.displayValue)
                                .font(.system(.title2, design: .monospaced).weight(.semibold))
                                .foregroundStyle(fpAccent)
                                .accessibilityIdentifier(propertyID(code) + ".current")
                            Text(camera.isBusy ? "Ожидаем подтверждения камеры…" :
                                    propertyFixturesEnabled ? "DEMO · без камеры" : "Текущее значение")
                                .font(.caption).foregroundStyle(fpMuted)
                        }
                        .frame(maxWidth: .infinity)
                        propertyStepButton(property, direction: 1)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(fpPanel)
                    if let propertySelectionError {
                        Label(propertySelectionError, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    }
                    ScrollViewReader { proxy in
                        List {
                            ForEach(options, id: \.self) { option in
                                Button {
                                    if applyProperty(code: code, option: option) {
                                        propertySelectionError = nil
                                        selectedProperty = nil
                                    } else {
                                        propertySelectionError = "Значение сейчас недоступно. Проверьте текущие настройки камеры."
                                    }
                                } label: {
                                    HStack {
                                        Text(property.label(for: option))
                                            .font(.system(.body, design: .monospaced))
                                        Spacer()
                                        if property.value == option {
                                            Image(systemName: "checkmark")
                                                .foregroundStyle(fpAccent)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(!propertyEditingEnabled || !property.writable)
                                .accessibilityIdentifier(propertyID(code) + ".option." + String(option))
                                .accessibilityAddTraits(property.value == option ? .isSelected : [])
                                .id(option)
                            }
                        }
                        .listStyle(.plain)
                        .accessibilityIdentifier("fp.property.options")
                        .onAppear {
                            if options.contains(property.value) {
                                proxy.scrollTo(property.value, anchor: .center)
                            }
                        }
                    }
                }
                .navigationTitle(property.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) {
                    Button("Готово") { selectedProperty = nil }
                        .accessibilityIdentifier("fp.property.done")
                } }
            } else {
                ContentUnavailableView("Параметр недоступен", systemImage: "exclamationmark.triangle")
                    .toolbar { ToolbarItem(placement: .cancellationAction) {
                        Button("Готово") { selectedProperty = nil }
                    } }
            }
        }
    }

    #if DEBUG
    private static func makePropertyFixtures() -> [CameraProperty] {
        let iso: [UInt64] = [100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250,
                             1600, 2000, 2500, 3200, 4000, 5000, 6400, 8000, 10000, 12800,
                             16000, 20000, 25600, 32000]
        return [
            CameraProperty(code: 0xD21E, name: "ISO", value: 100, options: iso, writable: true, dataType: 6),
            CameraProperty(code: 0xD20D, name: "Выдержка", value: 0x10032, options: [0x10064, 0x10032, 0x10019], writable: true, dataType: 6),
            CameraProperty(code: 0x5007, name: "Диафрагма", value: 280, options: [180, 280, 400, 560, 800, 1100], writable: true, dataType: 4),
            CameraProperty(code: 0x5005, name: "Баланс белого", value: 2, options: [2, 4, 5, 6, 7, 0x8010, 0x8011, 0x8012], writable: true, dataType: 4),
            CameraProperty(code: 0xD20F, name: "Температура WB", value: 5600, options: [2500, 3200, 4000, 5600, 6500, 8500], writable: true, dataType: 4),
            CameraProperty(code: 0x5010, name: "Экспокоррекция", value: 0, options: [64536, 65036, 0, 500, 1000], writable: true, dataType: 3)
        ]
    }
    #endif

    private func parameterLabel(name: String, value: String, writable: Bool, pending: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name.uppercased())
                .font(.system(size: 9, weight: .semibold))
                .tracking(0.3)
                .foregroundStyle(fpMuted)
                .lineLimit(1)
            HStack(spacing: 5) {
                Text(value).font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                if writable {
                    if pending {
                        ProgressView().controlSize(.mini).tint(fpAccent)
                            .frame(width: 11, height: 11)
                    } else {
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(fpAccent)
                            .frame(width: 11, height: 11)
                    }
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .frame(minWidth: 70, minHeight: 44, alignment: .leading)
        .background(fpPanel, in: RoundedRectangle(cornerRadius: 9))
        .accessibilityElement(children: .combine)
    }

    private var cameraActions: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            Button {
                if connected && !locked && camera.canFocus && !camera.isBusy { camera.focus() }
            } label: {
                Label("AF", systemImage: "scope")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(fpPanel, in: RoundedRectangle(cornerRadius: 11))
            }
            .buttonStyle(.plain)
            .disabled(!connected || locked || !camera.canFocus || camera.isBusy)
            .opacity(connected && camera.canFocus && !camera.isBusy ? 1 : 0.4)
            .accessibilityLabel("Автофокус")
            .accessibilityIdentifier("fp.camera.focus")

            Button {
                if connected && !locked && camera.canCapture && !camera.isBusy { camera.capture() }
            } label: {
                Image(systemName: "camera")
                    .font(.system(size: 18, weight: .medium))
                    .frame(width: 46, height: 44)
                    .background(fpPanel, in: RoundedRectangle(cornerRadius: 11))
            }
            .buttonStyle(.plain)
            .disabled(!connected || locked || !camera.canCapture || camera.isBusy)
            .opacity(connected && camera.canCapture && !camera.isBusy ? 1 : 0.4)
            .accessibilityLabel(camera.canCapture ? "Сделать фотографию" : "Удалённый спуск недоступен")
            .accessibilityIdentifier("fp.camera.capture")

            Button {
                guard connected, !locked, camera.canRecord, !camera.isBusy, let recording = camera.recording else { return }
                camera.setRecording(!recording)
            } label: {
                HStack(spacing: 6) {
                    ZStack {
                        Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.4)
                            .frame(width: 24, height: 24)
                        if camera.recording == true {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color.red).frame(width: 12, height: 12)
                        } else {
                            Circle().fill(Color.red).frame(width: 15, height: 15)
                        }
                    }
                    Text(camera.recording == true ? "СТОП" : "REC")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 44)
                .background(fpPanel, in: RoundedRectangle(cornerRadius: 11))
            }
            .buttonStyle(.plain)
            .disabled(!connected || locked || !camera.canRecord || camera.isBusy || camera.recording == nil)
            .opacity(connected && camera.canRecord && !camera.isBusy && camera.recording != nil ? 1 : 0.4)
            .accessibilityLabel(camera.recording == true ? "Остановить запись видео" : "Начать запись видео")
            .accessibilityIdentifier("fp.camera.record")
        }
        .foregroundStyle(.white)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func footer(wide: Bool) -> some View {
        HStack(alignment: .center, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                if let error = processor.error, !error.isEmpty {
                    Text(error).font(.caption2).foregroundStyle(.orange).lineLimit(2)
                } else if case .error(let message) = camera.status {
                    Text(message).font(.caption2).foregroundStyle(.orange).lineLimit(2)
                } else if camera.isBusy {
                    Text("Выполняется команда…").font(.caption2).foregroundStyle(fpAccent).lineLimit(1)
                } else {
                    Text(camera.diagnostic.isEmpty ? "Локальное подключение · без облака" : camera.diagnostic)
                        .font(.caption2)
                        .foregroundStyle(fpMuted)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 3)
            Button {
                showDiagnostics = true
            } label: {
                Label("Состояние", systemImage: "info.circle")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(fpMuted)
                    .padding(.leading, 7)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Диагностика подключения и настройки")
            .accessibilityIdentifier("fp.diagnostics")
        }
        .frame(minHeight: 44)
    }

    private var connectionSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .center, spacing: 10) {
                        Image(systemName: "camera.aperture")
                            .foregroundStyle(fpAccent)
                            .font(.system(size: 28, weight: .medium))
                            .frame(width: 46, height: 46)
                            .background(fpPanel, in: RoundedRectangle(cornerRadius: 12))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Sony ZV‑E10").font(.headline)
                            Text("Первое поколение · внешний монитор")
                                .font(.caption).foregroundStyle(fpMuted)
                        }
                    }

                    if case .error(let message) = camera.status {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .font(.subheadline).foregroundStyle(.orange)
                    } else if !camera.diagnostic.isEmpty {
                        Text(camera.diagnostic)
                            .font(.subheadline).foregroundStyle(fpMuted)
                    }
                    if connected || connecting || camera.demoMode {
                        HStack {
                            statusChip
                            Spacer()
                            Button(role: .destructive) { camera.disconnect() } label: {
                                Text(camera.demoMode ? "Закрыть DEMO" : connected ? "Отключить" : "Отменить")
                                    .frame(minHeight: 44)
                            }.buttonStyle(.bordered)
                        }
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        Label("USB-C", systemImage: "cable.connector")
                            .font(.headline)
                        Text("Включите управление с компьютера / PC Remote на камере и подключите её к iPhone кабелем с передачей данных.")
                            .font(.subheadline).foregroundStyle(fpMuted)
                        Button { camera.startUSB() } label: {
                            Label("Подключить кабелем", systemImage: "cable.connector")
                                .font(.system(size: 14, weight: .semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .foregroundStyle(.black)
                                .background(fpAccent, in: RoundedRectangle(cornerRadius: 11))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("fp.connect.usb")
                        .disabled(connected || connecting || discoveringCamera)
                        .opacity(connected || connecting ? 0.4 : 1)
                    }
                    .padding(14)
                    .background(fpPanel, in: RoundedRectangle(cornerRadius: 14))

                    VStack(alignment: .leading, spacing: 12) {
                        Label("Wi-Fi · смартфон", systemImage: "qrcode.viewfinder")
                            .font(.headline)
                        Text("Включите управление со смартфона и откройте QR-код подключения на Sony.")
                            .foregroundStyle(fpMuted)
                            .font(.subheadline)
                        Button { showCameraQR = true } label: {
                            Label("Сканировать QR-код камеры", systemImage: "qrcode.viewfinder")
                                .font(.system(size: 14, weight: .semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .foregroundStyle(.black)
                                .background(fpAccent, in: RoundedRectangle(cornerRadius: 11))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("fp.connect.qr")
                        .disabled(connected || connecting || discoveringCamera)
                        Button { connectSmartphoneFromNetwork() } label: {
                            Label("Я уже подключён к Wi-Fi камеры", systemImage: "wifi")
                                .font(.system(size: 14, weight: .semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .foregroundStyle(fpAccent)
                                .background(fpAccent.opacity(0.11), in: RoundedRectangle(cornerRadius: 11))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("fp.connect.smartphone")
                        .disabled(connected || connecting || discoveringCamera)
                        if discoveringCamera {
                            ProgressView("Проверяем сеть камеры…")
                                .font(.subheadline)
                        }
                        if let discoveredCameraHint {
                            Label(discoveredCameraHint, systemImage: "info.circle")
                                .font(.footnote).foregroundStyle(.orange)
                        }
                        DisclosureGroup("Указать IP камеры вручную", isExpanded: $showSmartphoneAddress) {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("В Настройки → Wi-Fi → ⓘ рядом с DIRECT-… найдите поле «Маршрутизатор» и введите его адрес. Оставьте на Sony режим подключения смартфона.")
                                    .font(.footnote).foregroundStyle(fpMuted)
                                TextField("IP камеры / маршрутизатора", text: $smartphoneAddress)
                                    .keyboardType(.numbersAndPunctuation)
                                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                                    .padding(12).frame(minHeight: 44)
                                    .background(fpBackground, in: RoundedRectangle(cornerRadius: 10))
                                    .accessibilityIdentifier("fp.connect.smartphone.ip")
                                Button {
                                    discoveredCameraHint = nil
                                    camera.connectSmartphone(host: smartphoneAddress)
                                } label: {
                                    Label("Подключиться к смартфонному режиму", systemImage: "wifi")
                                        .frame(maxWidth: .infinity, minHeight: 44)
                                }
                                .buttonStyle(.bordered)
                                .disabled(smartphoneAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }.padding(.top, 8)
                        }
                        .disabled(connected || connecting || discoveringCamera)
                        .tint(fpAccent)
                    }
                    .padding(14)
                    .background(fpPanel, in: RoundedRectangle(cornerRadius: 14))

                    VStack(alignment: .leading, spacing: 12) {
                        Label("Wi-Fi · PC Remote", systemImage: "wifi")
                            .font(.headline)
                        Text("Дополнительно: подключите iPhone к той же локальной сети или Wi-Fi Direct камеры в режиме PC Remote. Укажите адрес камеры.")
                            .font(.subheadline).foregroundStyle(fpMuted)
                        TextField("IP-адрес камеры", text: $host)
                            .keyboardType(.numbersAndPunctuation)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(.body, design: .monospaced))
                            .padding(12)
                            .frame(minHeight: 44)
                            .background(fpBackground, in: RoundedRectangle(cornerRadius: 10))
                            .disabled(connected || connecting || discoveringCamera)
                            .accessibilityLabel("IP-адрес камеры")
                            .accessibilityIdentifier("fp.connect.manualip")
                        Button {
                            let address = host.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !address.isEmpty { camera.connectWiFi(host: address) }
                        } label: {
                            Label("Подключиться по Wi-Fi", systemImage: "wifi")
                                .font(.system(size: 14, weight: .semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .foregroundStyle(fpAccent)
                                .background(fpAccent.opacity(0.11), in: RoundedRectangle(cornerRadius: 11))
                        }
                        .buttonStyle(.plain)
                        .disabled(connected || connecting || discoveringCamera || host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .opacity(connected || connecting || host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.4 : 1)
                    }
                    .padding(14)
                    .background(fpPanel, in: RoundedRectangle(cornerRadius: 14))

                    #if DEBUG
                    if !connected && !connecting && !camera.demoMode {
                        Button {
                            camera.enableTestPattern()
                            showConnection = false
                        } label: {
                            Label("DEMO · синтетическая шкала", systemImage: "testtube.2")
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .foregroundStyle(.orange)
                                .background(fpPanel, in: RoundedRectangle(cornerRadius: 11))
                        }
                        .buttonStyle(.plain)
                    }
                    #endif
                    Text("Разрешите доступ к камере и локальной сети, если iOS запросит его. Управление доступно только после реального подключения и подтверждения камерой.")
                        .font(.caption).foregroundStyle(fpMuted)
                }
                .padding(18)
                .frame(maxWidth: 600, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(fpBackground)
            .navigationTitle("Подключение")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { showConnection = false }
                        .accessibilityIdentifier("fp.sheet.done")
                }
            }
            .tint(fpAccent)
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showCameraQR) {
            CameraQRConnectView { joinedBySystem in
                connectSmartphoneFromNetwork(joinedBySystem: joinedBySystem)
            }
        }
        .onDisappear {
            // The QR sheet does not dismiss the parent. Cancelling the parent
            // prevents delayed network attempts after the user leaves.
            if !showCameraQR {
                discoveryID = UUID()
                discoveryTask?.cancel()
                discoveryTask = nil
                discoveringCamera = false
            }
        }
    }

    private func connectSmartphoneFromNetwork(joinedBySystem: Bool = false) {
        guard !connected, !connecting, !discoveringCamera else { return }
        discoveredCameraHint = nil
        discoveringCamera = true
        discoveryTask?.cancel()
        let attempt=UUID();discoveryID=attempt
        discoveryTask = Task { @MainActor in
            defer {
                if discoveryID==attempt {discoveringCamera=false;discoveryTask=nil}
            }
            // Wait for DHCP and the actual Wi-Fi route even when there is no
            // Internet on Sony's hotspot. No network scans or cellular fallback.
            let route=CameraWiFiAddress()
            defer { route.stop() }
            if joinedBySystem { try? await Task.sleep(nanoseconds: 2_500_000_000) }
            var hasAddress=false
            for tick in 0..<18 {
                guard !Task.isCancelled, showConnection,discoveryID==attempt else { return }
                let observation=route.observation()
                hasAddress=hasAddress || observation.hasIPv4
                // Give NWPathMonitor its initial route callback before using
                // the observed Wi-Fi interface's same-subnet fallback.
                if tick>=2,let address=observation.candidate {
                    smartphoneAddress=address
                    camera.connectSmartphone(host: address)
                    return
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            guard !Task.isCancelled,showConnection,discoveryID==attempt else{return}
            showSmartphoneAddress=true
            discoveredCameraHint=hasAddress
                ? "[W00] Wi-Fi есть, но IP камеры не определился. В Настройки → Wi-Fi → ⓘ у сети DIRECT-… найдите «Маршрутизатор» и введите его ниже. Разрешите «Локальная сеть» для FramePilot."
                : "[W00] iPhone ещё не получил локальный IPv4 от камеры. Проверьте подключение к DIRECT-… и подождите получения IP; если интернет недоступен, это нормально. Разрешите «Локальная сеть» для FramePilot."

        }
    }

    private var diagnosticsSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Toggle("Не выключать экран при подключении", isOn: $keepAwake)
                        .accessibilityIdentifier("fp.settings.keepAwake")
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    Divider()
                    Text("Подключение").font(.headline)
                    statusChip
                    Text(camera.diagnostic.isEmpty ? "Диагностических сообщений пока нет." : camera.diagnostic)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(fpMuted)
                        .textSelection(.enabled)
                    if camera.sourceDescription == "Wi-Fi / Smartphone Connection",
                       camera.diagnostic.hasPrefix("[W") {
                        Button {
                            // Smartphone reports contain only a stage and sanitized
                            // codes, never the QR payload or private stream URL.
                            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
                            UIPasteboard.general.setItems(
                                [[UTType.plainText.identifier: "FramePilot " + version + "\n" + camera.diagnostic]],
                                options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(600)]
                            )
                            diagnosticCopied = true
                        } label: {
                            Label(diagnosticCopied ? "Скопировано" : "Скопировать диагностику Wi-Fi",
                                  systemImage: diagnosticCopied ? "checkmark" : "doc.on.doc")
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("fp.diagnostics.copywifi")
                        .onChange(of: camera.diagnostic) { _, _ in diagnosticCopied = false }
                        .onDisappear { diagnosticCopied = false }
                    }
                    if camera.demoMode {
                        Text("DEBUG: синтетическая тестовая шкала. Камера не подключена, удалённые команды и запись недоступны.")
                            .foregroundStyle(.orange).font(.caption)
                    }
                    if connected {
                        LabeledContent("Транспорт", value: camera.sourceDescription.isEmpty ? "—" : camera.sourceDescription)
                        LabeledContent("Разрешение входа", value: camera.frameDimensions.isEmpty ? processor.resolution : camera.frameDimensions)
                        LabeledContent("Частота кадров", value: camera.fps > 0 ? String(format: "%.1f FPS", camera.fps) : "—")
                        LabeledContent("Актуальность", value: stale ? "Нет новых кадров" : camera.frame == nil ? "Ожидаем" : "Получаем кадры")
                        if !camera.canCapture {
                            Text("Для удалённого фото проверьте, что снимки сохраняются на карту памяти камеры, а не только на компьютер.")
                                .font(.caption).foregroundStyle(fpMuted)
                        }
                        if !camera.canCapture || !camera.canRecord || !camera.canFocus {
                            Text("Недоступные функции камеры заблокированы; они появятся только если камера подтверждает их поддержку. Шаговое управление MF и касание для AF появляются только после подтверждения возможностей камеры. Абсолютные позиции A/B недоступны.")
                                .font(.caption).foregroundStyle(fpMuted)
                        }
                    }
                    if let error = processor.error {
                        Text(error).font(.footnote).foregroundStyle(.orange).textSelection(.enabled)
                    }
                    Text("Разрешение и FPS ограничены сигналом, который передаёт камера. Инструменты анализа и LUT не изменяют оригинальную видеозапись на карте памяти.")
                        .font(.caption).foregroundStyle(fpMuted)
                }
                .padding(20)
                .frame(maxWidth: 600, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(fpBackground)
            .navigationTitle("Состояние")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { showDiagnostics = false }
                        .accessibilityIdentifier("fp.sheet.done")
                }
            }
            .tint(fpAccent)
        }
        .toggleStyle(FPFullRowToggleStyle())
        .preferredColorScheme(.dark)
    }
}

// MARK: Subviews and presentation helpers

private enum MonitorTool: String, CaseIterable, Identifiable {
    case zebra, falseColor, peaking, scope, lut, guides, view, inspector, chroma, overlay, clips, focusPull
    var id: String { rawValue }
    var title: String {
        switch self {
        case .zebra: "Зебра"
        case .falseColor: "False Color"
        case .peaking: "Focus Peaking"
        case .scope: "Скопы"
        case .lut: "Цвет · LUT"
        case .guides: "Направляющие"
        case .view: "Масштаб и формат"
        case .inspector: "Инспектор сигнала"
        case .chroma: "Chroma Key"
        case .overlay: "Наложение изображения"
        case .clips: "Запись потока"
        case .focusPull: "Шаговый фокус"
        }
    }
    var shortTitle: String {
        switch self {
        case .zebra: "Зебра"
        case .falseColor: "False Color"
        case .peaking: "Peaking"
        case .scope: "Скопы"
        case .lut: "LUT"
        case .guides: "Сетка"
        case .view: "Вид"
        case .inspector: "Инспектор"
        case .chroma: "Chroma"
        case .overlay: "Overlay"
        case .clips: "Клип"
        case .focusPull: "Focus MF"
        }
    }
    var icon: String {
        switch self {
        case .zebra: "line.3.horizontal.decrease"
        case .falseColor: "circle.hexagongrid"
        case .peaking: "scope"
        case .scope: "waveform.path.ecg"
        case .lut: "circle.lefthalf.filled"
        case .guides: "grid"
        case .view: "arrow.up.left.and.arrow.down.right"
        case .inspector: "eyedropper.halffull"
        case .chroma: "person.crop.rectangle"
        case .overlay: "square.on.square"
        case .clips: "film"
        case .focusPull: "smallcircle.filled.circle"
        }
    }
}

private enum MonitorGuide: String, CaseIterable, Identifiable {
    case none, square, fourThree, widescreen, cinema, vertical
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: "Без рамки"
        case .square: "1:1 · квадрат"
        case .fourThree: "4:3"
        case .widescreen: "16:9"
        case .cinema: "2.39:1 · кино"
        case .vertical: "9:16 · вертикально"
        }
    }
    var aspect: CGFloat? {
        switch self {
        case .none: nil
        case .square: 1
        case .fourThree: 4.0 / 3.0
        case .widescreen: 16.0 / 9.0
        case .cinema: 2.39
        case .vertical: 9.0 / 16.0
        }
    }
}

private struct GuideOverlay: View {
    let showGrid: Bool
    let guide: MonitorGuide
    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            if showGrid {
                var path = Path()
                for fraction in [CGFloat(1.0 / 3.0), CGFloat(2.0 / 3.0)] {
                    path.move(to: CGPoint(x: size.width * fraction, y: 0))
                    path.addLine(to: CGPoint(x: size.width * fraction, y: size.height))
                    path.move(to: CGPoint(x: 0, y: size.height * fraction))
                    path.addLine(to: CGPoint(x: size.width, y: size.height * fraction))
                }
                context.stroke(path, with: .color(.white.opacity(0.55)), lineWidth: 0.8)
            }
            if let ratio = guide.aspect {
                let w = min(size.width, size.height * ratio)
                let h = w / ratio
                let rect = CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2,
                                 width: w, height: h)
                let inset = rect.insetBy(dx: 1, dy: 1)
                context.stroke(Path(inset), with: .color(fpAccent.opacity(0.88)),
                               style: StrokeStyle(lineWidth: 1.3, dash: [4, 3]))
            }
        }
        .accessibilityHidden(true)
    }
}


@MainActor
private struct LUTPanel: View {
    @ObservedObject var processor: MonitorProcessor
    @State private var showImporter = false
    @State private var importError: String?
    @State private var confirmRemoval=false
    @State private var removalID: UUID?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let name = processor.lutName {
                Label(name, systemImage: "doc.fill")
                    .accessibilityIdentifier("fp.lut.selected")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                    .foregroundStyle(fpAccent)
            } else {
                Text("LUT не выбран")
                    .accessibilityIdentifier("fp.lut.none")
                    .font(.subheadline).foregroundStyle(fpMuted)
            }
            if !processor.savedLUTs.isEmpty {
                VStack(spacing: 6) {
                    ForEach(processor.savedLUTs) { item in
                        HStack(spacing: 0) {
                            Button {
                                processor.selectLUT(item.id)
                                importError=nil
                            } label: {
                                HStack {
                                    VStack(alignment:.leading,spacing:4){
                                        Text(item.name).lineLimit(2).font(.subheadline.weight(.medium))
                                        Text("\(item.dimension)³ · 3D LUT").font(.caption).foregroundStyle(fpMuted)
                                    }
                                    Spacer()
                                    if processor.activeLUTID==item.id {
                                        Image(systemName:"checkmark.circle.fill").foregroundStyle(fpAccent)
                                    }
                                }
                                .padding(.horizontal,12).padding(.vertical,8).frame(minHeight:44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(processor.lutLoading)
                            Button(role: .destructive) {
                                removalID=item.id
                                confirmRemoval=true
                            } label: {
                                Image(systemName:"trash")
                                    .foregroundStyle(fpMuted)
                                    .frame(width:44,height:44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).disabled(processor.lutLoading)
                            .accessibilityLabel("Удалить копию LUT " + item.name)
                        }
                        .background(fpPanel,in:RoundedRectangle(cornerRadius:10))
                    }
                }
            }
            if processor.lutLoading {ProgressView("Загрузка LUT…").tint(fpAccent)}
            Toggle("Применить LUT", isOn: $processor.settings.lutEnabled)
                .accessibilityIdentifier("fp.lut.enabled")
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .disabled(processor.lutName == nil || processor.lutLoading)
            valueSlider("Интенсивность", value: $processor.settings.lutIntensity, range: 0...1, percent: true)
                .disabled(processor.lutName == nil || processor.lutLoading)
            Button {
                showImporter = true
            } label: {
                Label("Импортировать .cube", systemImage: "folder")
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(.black)
                    .background(fpAccent, in: RoundedRectangle(cornerRadius: 11))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("fp.lut.import")
            .disabled(processor.lutLoading)
            if let error = importError ?? processor.error {
                Text(error).font(.footnote).foregroundStyle(.orange)
            }
            Text("Библиотека до 16 LUT хранится локально. Преобразование цвета применяется к изображению на iPhone. Оно не загружается в прошивку камеры и не записывается в исходное видео.")
                .font(.caption).foregroundStyle(fpMuted)
        }
        .confirmationDialog("Удалить копию LUT из FramePilot? Исходный .cube не изменится.",isPresented:$confirmRemoval,titleVisibility:.visible) {
            Button("Удалить копию LUT",role:.destructive){
                if let id=removalID {processor.removeLUT(id)}
                removalID=nil;importError=nil
            }
            Button("Отмена",role:.cancel){removalID=nil}
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [UTType(filenameExtension: "cube") ?? .data, .data]) { result in
            switch result {
            case .success(let url):
                guard url.pathExtension.lowercased() == "cube" else {
                    importError = "Выберите файл с расширением .cube."
                    return
                }
                importError = nil
                processor.importLUT(url: url)
                // Processor owns access, bounded parsing, persistence and enabling.
            case .failure(let error):
                importError = error.localizedDescription
            }
        }
    }
}


@MainActor
private struct ReferencePanel: View {
    @ObservedObject var processor: MonitorProcessor
    @State private var showImporter = false
    @State private var importError: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let image = processor.overlayReference {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxHeight: 140)
                    .frame(maxWidth: .infinity)
                    .background(fpPanel, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityLabel("Импортированное изображение")
                valueSlider("Прозрачность", value: $processor.referenceOpacity, range: 0...1, percent: true)
            } else {
                Text("Изображение не выбрано").foregroundStyle(fpMuted)
            }
            Button { showImporter = true } label: {
                Label("Импортировать изображение", systemImage: "photo")
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(.black)
                    .background(fpAccent, in: RoundedRectangle(cornerRadius: 11))
            }.buttonStyle(.plain)
            Button(role: .destructive) { processor.clearReference(); importError = nil } label: {
                Text("Удалить наложение").frame(minHeight: 44)
            }.disabled(processor.overlayReference == nil)
            if let error = importError ?? processor.error {
                Text(error).font(.footnote).foregroundStyle(.orange)
            }
            Text("Обычный режим накладывает картинку поверх кадра. С Chroma Key она используется как фон. Оригинальный файл на карте памяти не меняется.")
                .font(.caption).foregroundStyle(fpMuted)
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let url): importError = nil; processor.importReference(url: url)
            case .failure(let error): importError = error.localizedDescription
            }
        }
    }
}

@MainActor
private struct MonitorClipPanel: View {
    @ObservedObject var processor: MonitorProcessor
    let canStart: Bool
    let start: () -> Void
    private var pending: Bool { processor.monitorPreparing || processor.monitorFinalizing }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Локальная запись · iPhone").font(.headline)
            Text("Сохраняет мониторинговый видеопоток с LUT, без интерфейса и направляющих. Это не исходное 4K/RAW-видео и не запись на Sony.")
                .font(.subheadline).foregroundStyle(fpMuted)
            Toggle("Записать звук с микрофона", isOn: $processor.monitorMicEnabled)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .disabled(processor.monitorRecording || pending)
            Text("По умолчанию звук выключен. При включении iOS запросит разрешение на микрофон и выберет доступный вход; звук по протоколу камеры не передаётся.")
                .font(.caption).foregroundStyle(fpMuted)
            Button {
                if processor.monitorRecording { processor.stopMonitorRecording() }
                else if canStart && !pending { start() }
            } label: {
                Label(processor.monitorFinalizing ? "Сохранение…" : processor.monitorPreparing ? "Подготовка…" : processor.monitorRecording ? "Остановить клип" : "Начать клип",
                      systemImage: pending ? "hourglass" : processor.monitorRecording ? "stop.circle.fill" : "record.circle")
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(processor.monitorRecording ? .white : .black)
                    .background(processor.monitorRecording ? Color.red : fpAccent, in: RoundedRectangle(cornerRadius: 11))
            }
            .buttonStyle(.plain)
            .disabled(pending || (!processor.monitorRecording && !canStart))
            .opacity(!pending && (processor.monitorRecording || canStart) ? 1 : 0.4)
            if processor.monitorFinalizing {
                Label("Сохраняем клип в файлы", systemImage: "hourglass")
                    .font(.caption.weight(.semibold)).foregroundStyle(fpAccent)
            } else if processor.monitorPreparing {
                Label("Ожидаем разрешение и запуск записи", systemImage: "hourglass")
                    .font(.caption.weight(.semibold)).foregroundStyle(fpAccent)
            } else if processor.monitorRecording {
                Label("Пишем мониторинговый поток", systemImage: "circle.fill")
                    .font(.caption.weight(.semibold)).foregroundStyle(fpAccent)
            } else if !canStart {
                Text("Подключите камеру и дождитесь свежих обработанных кадров.").font(.caption).foregroundStyle(fpMuted)
            }
            if let clip = processor.lastClip {
                Divider()
                Text("Последний сохранённый клип").font(.headline)
                MonitorClipPlayer(url: clip).id(clip)
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                ShareLink(item: clip) {
                    Label("Поделиться MP4", systemImage: "square.and.arrow.up")
                        .frame(minHeight: 44)
                }
            }
            if let error = processor.error {
                Text(error).font(.footnote).foregroundStyle(.orange)
            }
        }
    }
}

@MainActor
private struct MonitorClipPlayer: View {
    let url: URL
    @State private var player: AVPlayer?
    var body: some View {
        ZStack {
            Color.black
            if let player { VideoPlayer(player: player) }
        }
        .onAppear { player = AVPlayer(url: url) }
        .onDisappear { player?.pause(); player = nil }
    }
}

private func valueSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, suffix: String = "", percent: Bool = false) -> some View {
    VStack(alignment: .leading, spacing: 10) {
        HStack {
            Text(title).font(.subheadline.weight(.medium))
            Spacer()
            Text(percent ? String(format: "%.0f%%", value.wrappedValue * 100) : String(format: "%.0f%@", value.wrappedValue, suffix))
                .font(.system(.subheadline, design: .monospaced))
                .foregroundStyle(fpAccent)
        }
        Slider(value: value, in: range, step: percent ? 0.01 : 1)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .tint(fpAccent)
            .accessibilityLabel(title)
    }
}

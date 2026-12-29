import XCTest

final class FramePilotUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func shot(_ app: XCUIApplication, name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func waitUntil(_ description: String, timeout: TimeInterval = 10, condition: @escaping () -> Bool) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: timeout), .completed, description)
    }

    private func openTool(_ app: XCUIApplication, _ tool: String) {
        let button = app.buttons["fp.tool.\(tool)"]
        // A 390pt portrait viewport cannot display every tool at once.
        // Scroll only the monitor's own rail, never the main image.
        let identifiedStrip = app.scrollViews["fp.tools.strip"]
        for _ in 0..<5 {
            if button.exists && button.isHittable { break }
            let strip = identifiedStrip.exists ? identifiedStrip : app.scrollViews.allElementsBoundByIndex.first {
                $0.isHittable && $0.frame.height >= 50 && $0.frame.height < 95 && $0.frame.width > $0.frame.height * 2
            }
            guard let strip, strip.isHittable else { break }
            strip.swipeLeft()
        }
        XCTAssertTrue(button.waitForExistence(timeout: 8), "Missing tool: \(tool)")
        XCTAssertTrue(button.isHittable, "Tool not reachable: \(tool)")
        button.tap()
        XCTAssertTrue(doneButton(app).waitForExistence(timeout: 8), "Tool sheet did not open: \(tool)")
    }

    private func doneButton(_ app: XCUIApplication) -> XCUIElement {
        let identified = app.buttons["fp.sheet.done"]
        // Toolbar buttons can expose the application title on older
        // SwiftUI accessibility implementations, so keep a localized fallback.
        return identified.exists ? identified : app.buttons["Готово"]
    }

    private func closeSheet(_ app: XCUIApplication) {
        let done = doneButton(app)
        XCTAssertTrue(done.waitForExistence(timeout: 6))
        XCTAssertTrue(done.isHittable)
        done.tap()
        waitUntil("Sheet should dismiss") {
            !app.buttons["fp.sheet.done"].exists && !app.buttons["Готово"].exists
        }
    }

    private func revealInSheet(_ app: XCUIApplication, _ element: XCUIElement) {
        // Medium sheets may need to scroll or expand before their last rows
        // become hittable. The largest visible scroll view is the sheet;
        // monitor rails underneath are excluded by height.
        for _ in 0..<4 {
            if element.exists && element.isHittable { return }
            let candidates = app.scrollViews.allElementsBoundByIndex.filter {
                $0.isHittable && $0.frame.height > 120
            }
            guard let scroll = candidates.max(by: { $0.frame.height < $1.frame.height }) else { break }
            scroll.swipeUp()
        }
    }

    private func switchOn(_ app: XCUIApplication, _ toggle: XCUIElement, _ on: Bool) {
        revealInSheet(app, toggle)
        XCTAssertTrue(toggle.waitForExistence(timeout: 8))
        XCTAssertTrue(toggle.isHittable)
        let expected = on ? "1" : "0"
        if toggle.value as? String != expected { toggle.tap() }
        waitUntil("Expected switch state \(expected)") { toggle.value as? String == expected }
    }

    private func assertMonitorLayout(_ app: XCUIApplication, monitor: XCUIElement, landscape: Bool) {
        let window = app.windows.firstMatch
        waitUntil("Window should change to \(landscape ? "landscape" : "portrait")", timeout: 15) {
            guard window.exists, monitor.exists else { return false }
            let frame = window.frame
            guard frame.width > 100 && frame.height > 100 else { return false }
            return landscape ? frame.width > frame.height : frame.height > frame.width
        }
        XCTAssertGreaterThan(monitor.frame.width, 100)
        XCTAssertGreaterThan(monitor.frame.height, 100)
        let viewport = window.frame.insetBy(dx: -2, dy: -2)
        XCTAssertTrue(viewport.contains(CGPoint(x: monitor.frame.midX, y: monitor.frame.midY)),
                      "Monitor should remain centered inside the visible window")
        if landscape {
            XCTAssertGreaterThan(monitor.frame.width, monitor.frame.height, "Monitor must reflow horizontally")
        }
        for id in ["fp.camera.focus", "fp.camera.capture", "fp.camera.record"] {
            let control = app.buttons[id]
            XCTAssertTrue(control.waitForExistence(timeout: 6), "\(id) missing")
            XCTAssertFalse(control.isEnabled, "\(id) must not send commands in DEBUG demo")
            XCTAssertFalse(control.frame.isEmpty, "\(id) has no visible accessibility frame")
            XCTAssertTrue(viewport.contains(CGPoint(x: control.frame.midX, y: control.frame.midY)),
                          "\(id) outside visible window")
        }
    }

    private func processedFrameReady(_ app: XCUIApplication) -> Bool {
        let monitor = element(app, "fp.monitor")
        let value = monitor.value as? String ?? ""
        return value.hasPrefix("Обработанный кадр") || element(app, "fp.preview.processed").exists
    }

    private func scopeReady(_ app: XCUIApplication) -> Bool {
        let monitor = element(app, "fp.monitor")
        return (monitor.value as? String ?? "").contains("Скоп готов") || element(app, "fp.scope.overlay").exists
    }

    func testDemoAndRotation() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-demo"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }

        let monitor = element(app, "fp.monitor")
        let status = element(app, "fp.status")
        XCTAssertTrue(status.waitForExistence(timeout: 20), "DEBUG connection indicator must be explicit")
        waitUntil("Synthetic chart must be identified as DEMO", timeout: 15) {
            status.label.localizedCaseInsensitiveContains("DEMO")
        }
        XCTAssertTrue(monitor.waitForExistence(timeout: 10))
        waitUntil("Actual processed synthetic image must appear", timeout: 20) { self.processedFrameReady(app) }
        assertMonitorLayout(app, monitor: monitor, landscape: false)
        shot(app, name: "01-portrait-demo")

        openTool(app, "zebra")
        switchOn(app, app.switches["fp.zebra.toggle"], true)
        shot(app, name: "02-zebra-tool")
        closeSheet(app)
        waitUntil("Zebra active") { app.buttons["fp.tool.zebra"].value as? String == "Активно" }
        shot(app, name: "02b-zebra-chart")
        // Leave subsequent false-color screenshot uncluttered by zebra.
        openTool(app, "zebra")
        switchOn(app, app.switches["fp.zebra.toggle"], false)
        closeSheet(app)

        openTool(app, "falseColor")
        switchOn(app, app.switches["fp.falseColor.toggle"], true)
        shot(app, name: "02c-false-color-tool")
        closeSheet(app)
        waitUntil("False Color active") { app.buttons["fp.tool.falseColor"].value as? String == "Активно" }
        waitUntil("Processed image after False Color") { self.processedFrameReady(app) }
        shot(app, name: "02d-false-color-chart")
        openTool(app, "falseColor")
        switchOn(app, app.switches["fp.falseColor.toggle"], false)
        closeSheet(app)

        openTool(app, "scope")
        let waveform = app.buttons["fp.scope.waveform"]
        XCTAssertTrue(waveform.waitForExistence(timeout: 8))
        XCTAssertTrue(waveform.isHittable)
        waveform.tap()
        waitUntil("Waveform selected") { waveform.value as? String == "Выбрано" }
        // Scope source control works independently of camera capabilities.
        switchOn(app, app.switches["fp.scope.postLUT"], false)
        shot(app, name: "02e-scope-tool")
        closeSheet(app)
        waitUntil("Actual scope image", timeout: 15) { self.scopeReady(app) }
        shot(app, name: "02f-waveform-chart")

        openTool(app, "lut")
        let lutImport = app.buttons["fp.lut.import"]
        revealInSheet(app, lutImport)
        XCTAssertTrue(lutImport.waitForExistence(timeout: 8))
        XCTAssertTrue(lutImport.isHittable, "LUT file importer must be accessible")
        let applyLUT = app.switches["fp.lut.enabled"]
        XCTAssertTrue(applyLUT.waitForExistence(timeout: 8))
        // Fresh install must not claim a LUT is selected. If a repeat
        // simulator run retained a real LUT, its selected state is allowed.
        if element(app, "fp.lut.none").exists { XCTAssertFalse(applyLUT.isEnabled) }
        shot(app, name: "02g-lut-tool")
        closeSheet(app)

        let diagnostics = app.buttons["fp.diagnostics"]
        XCTAssertTrue(diagnostics.waitForExistence(timeout: 8))
        XCTAssertTrue(diagnostics.isHittable)
        diagnostics.tap()
        let awake = app.switches["fp.settings.keepAwake"]
        XCTAssertTrue(awake.waitForExistence(timeout: 8))
        let wasOn = awake.value as? String == "1"
        switchOn(app, awake, !wasOn)
        switchOn(app, awake, wasOn)
        shot(app, name: "02h-settings")
        closeSheet(app)

        // Rotate the running app, preserving monitor state. Do not terminate,
        // relaunch or substitute a screenshot from an artificial layout.
        XCUIDevice.shared.orientation = .landscapeLeft
        assertMonitorLayout(app, monitor: monitor, landscape: true)
        waitUntil("Still DEMO after real simulator rotation") {
            status.label.localizedCaseInsensitiveContains("DEMO")
        }
        waitUntil("Processed image after rotation", timeout: 15) { self.processedFrameReady(app) }
        waitUntil("Waveform should survive rotation", timeout: 15) { self.scopeReady(app) }
        shot(app, name: "03-landscape-demo")

        XCUIDevice.shared.orientation = .portrait
        assertMonitorLayout(app, monitor: monitor, landscape: false)
        shot(app, name: "04-portrait-after-rotation")
    }
}

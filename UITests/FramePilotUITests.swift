import XCTest
import UIKit

final class FramePilotUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func attach(_ capture: XCUIScreenshot, name: String) {
        let attachment = XCTAttachment(screenshot: capture)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func shot(_ app: XCUIApplication, name: String) {
        attach(app.screenshot(), name: name)
    }

    private func captureLandscape(_ app: XCUIApplication, monitor: XCUIElement) {
        // App/element screenshots on the prior iOS 26.5 simulator runs had
        // a landscape-sized PNG, EXIF orientation 8, and a portrait crop of
        // the rotated view. Use an independent full-screen screenshot, not
        // an element crop. Do not repair missing pixels or crop the evidence.
        let window = app.windows.firstMatch
        var lastWindow = CGRect.zero
        var lastMonitor = CGRect.zero
        var stableSince = Date()
        waitUntil("Landscape frame stable before evidence capture", timeout: 30) {
            let w = window.frame, m = monitor.frame
            guard w.width > w.height, m.width > m.height else {
                stableSince = Date()
                return false
            }
            if w != lastWindow || m != lastMonitor {
                lastWindow = w
                lastMonitor = m
                stableSince = Date()
                return false
            }
            return Date().timeIntervalSince(stableSince) >= 0.35
        }
        let rail = app.scrollViews["fp.tools.strip"]
        if rail.exists && !rail.frame.isEmpty {
            XCTAssertGreaterThan(rail.frame.midX, monitor.frame.midX,
                                 "Landscape tool rail must be on the right of the monitor")
        }

        let fullScreen = XCUIScreen.main.screenshot()
        attach(fullScreen, name: "03-landscape-screen-raw")
        let elementCapture = app.screenshot()
        attach(elementCapture, name: "03-landscape-app-crop-diagnostic")

        // UIImage.size takes orientation metadata into account. Materialize
        // that visual orientation at the screenshot's original pixel scale,
        // so viewers ignoring EXIF still see the same full-screen pixels.
        // If the screen API reports a portrait image, retain the raw image
        // and automatic XCTest recording instead of guessing a crop.
        let source = fullScreen.image
        var normalized = false
        if source.size.width > source.size.height {
            let format = UIGraphicsImageRendererFormat()
            format.scale = source.scale
            format.opaque = true
            let upright = UIGraphicsImageRenderer(size: source.size, format: format).image { _ in
                source.draw(in: CGRect(origin: .zero, size: source.size))
            }
            if let data = upright.pngData() {
                let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
                attachment.name = "03-landscape-demo"
                attachment.lifetime = .keepAlways
                add(attachment)
                normalized = true
            }
        }

        func imageFacts(_ image: UIImage) -> String {
            let pixelWidth = image.cgImage?.width ?? 0
            let pixelHeight = image.cgImage?.height ?? 0
            return "logical=\(image.size), pixels=\(pixelWidth)x\(pixelHeight), orientation=\(image.imageOrientation.rawValue)"
        }
        let layout = XCTAttachment(string: """
        Device orientation: \(XCUIDevice.shared.orientation.rawValue)
        App window: \(window.frame)
        Monitor: \(monitor.frame)
        Tool rail: \(rail.exists ? String(describing: rail.frame) : "not separately exposed")
        Camera focus: \(app.buttons["fp.camera.focus"].frame)
        Camera capture: \(app.buttons["fp.camera.capture"].frame)
        Camera record: \(app.buttons["fp.camera.record"].frame)
        Full-screen capture: \(imageFacts(source))
        App-element capture: \(imageFacts(elementCapture.image))
        Orientation-only normalized full-screen PNG: \(normalized)
        """)
        layout.name = "03-landscape-layout-evidence"
        layout.lifetime = .keepAlways
        add(layout)

        // A brief hold also makes the stable landscape visible in automatic
        // XCTest screen recording if a screenshot has incorrect metadata.
        Thread.sleep(forTimeInterval: 2)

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
        XCTAssertTrue(toggle.isEnabled)
        let expected = on ? "1" : "0"
        let initialValue = toggle.value as? String
        let frame = toggle.frame
        var tapOffset: CGVector?
        if initialValue != expected {
            guard let initialValue, ["0", "1"].contains(initialValue),
                  frame.width > 0, frame.height > 0 else {
                attach(XCUIScreen.main.screenshot(), name: "switch-invalid-initial-state")
                XCTFail("Invalid native switch state \(toggle.identifier): \(String(describing: initialValue)), frame \(frame)")
                return
            }
            // The accessible switch represents a full-row Button now.
            // Tap the label/row region exactly once, not the native thumb.
            // SwiftUI can report the whole row or only its actuator as the
            // AX frame. In the latter case use a point just to its left,
            // inside the same visible row (LTR UI).
            let x: CGFloat = frame.width > 100
                ? frame.width * 0.25
                : (frame.minX > 120 ? -60 : frame.width * 0.5)
            let offset = CGVector(dx: x, dy: frame.height * 0.5)
            tapOffset = offset
            toggle.coordinate(withNormalizedOffset: .zero).withOffset(offset).tap()
        }
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            toggle.value as? String == expected
        }, object: nil)
        let result = XCTWaiter.wait(for: [ready], timeout: 10)
        if result != .completed {
            attach(XCUIScreen.main.screenshot(), name: "switch-state-failure")
            let details = XCTAttachment(string: """
            Switch: \(toggle.identifier)
            Before: \(String(describing: initialValue))
            Expected: \(expected)
            Observed: \(String(describing: toggle.value))
            Initial frame: \(frame)
            Final frame: \(toggle.frame)
            Single row tap offset (points from AX origin): \(String(describing: tapOffset))
            """)
            details.name = "switch-state-failure-details"
            details.lifetime = .keepAlways
            add(details)
        }
        XCTAssertEqual(result, .completed, "Expected switch \(toggle.identifier) state \(expected)")
    }

    private func assertMonitorLayout(_ app: XCUIApplication, monitor: XCUIElement, landscape: Bool) {
        let window = app.windows.firstMatch
        waitUntil("Window should change to \(landscape ? "landscape" : "portrait")", timeout: 45) {
            let frame = window.frame
            guard frame.width > 100 && frame.height > 100 else { return false }
            return landscape ? (frame.width > frame.height && monitor.frame.width > monitor.frame.height)
                             : frame.height > frame.width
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

    /// Read one actual display pixel in normalized sRGB, not an internal
    /// processor buffer or a label that could describe an obsolete overlay.
    private func rgbPixel(_ image: CGImage, at point: CGPoint) -> [Int]? {
        let x = Int(point.x), y = Int(point.y)
        guard x >= 0, y >= 0, x < image.width, y < image.height,
              let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var rgba = [UInt8](repeating: 0, count: 4)
        let success = rgba.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: 1, height: 1,
                bitsPerComponent: 8, bytesPerRow: 4, space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        return success ? rgba.prefix(3).map(Int.init) : nil
    }

    private func falseColorSamples(_ capture: XCUIScreenshot, window: CGRect, monitor: CGRect) -> ([Int], [Int])? {
        let source = capture.image
        let image: CGImage?
        if source.imageOrientation == .up {
            image = source.cgImage
        } else {
            // Respect screenshot orientation metadata, never crop or invent
            // missing pixels. Device and accessibility frames must agree.
            let format = UIGraphicsImageRendererFormat()
            format.scale = source.scale
            format.opaque = true
            image = UIGraphicsImageRenderer(size: source.size, format: format).image { _ in
                source.draw(in: CGRect(origin: .zero, size: source.size))
            }.cgImage
        }
        guard let image, window.width > 0, window.height > 0, monitor.width > 0, monitor.height > 0,
              abs(CGFloat(image.width) / CGFloat(image.height) - window.width / window.height) < 0.05 else { return nil }
        // The DEBUG source is a 16:9 chart, aspect-fit in the monitor at
        // default zoom/desqueeze. Sample inside two stable bars, away from
        // the UI, borders, moving marker, and any interpolated color edge.
        let width = min(monitor.width, monitor.height * 16.0 / 9.0)
        let height = width * 9.0 / 16.0
        let left = monitor.midX - width / 2
        let y = monitor.midY - height / 2 + height * 0.25
        func pixelPoint(_ fraction: CGFloat) -> CGPoint {
            CGPoint(x: (left + width * fraction - window.minX) * CGFloat(image.width) / window.width,
                    y: (y - window.minY) * CGFloat(image.height) / window.height)
        }
        guard let whiteBar = rgbPixel(image, at: pixelPoint(1.0 / 16.0)),
              let blackBar = rgbPixel(image, at: pixelPoint(15.0 / 16.0)) else { return nil }
        return (whiteBar, blackBar)
    }

    private func assertFalseColorRendered(_ app: XCUIApplication, monitor: XCUIElement) {
        var lastCapture: XCUIScreenshot?
        var lastSamples = "No fresh processed frame sampled"
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard self.processedFrameReady(app) else { return false }
            let window = app.windows.firstMatch.frame
            let monitorFrame = monitor.frame
            let capture = XCUIScreen.main.screenshot()
            lastCapture = capture
            guard let (whiteBar, blackBar) = self.falseColorSamples(capture, window: window, monitor: monitorFrame) else {
                lastSamples = "Unable to map screenshot to chart; window \(window), monitor \(monitorFrame)"
                return false
            }
            lastSamples = "White bar \(whiteBar), black bar \(blackBar)"
            // The false-color map renders bright white red and dark black
            // purple. Both must match within screen-color conversion tolerance;
            // original chart or an old zebra overlay cannot satisfy this.
            func close(_ actual: [Int], _ expected: [Int]) -> Bool {
                zip(actual, expected).allSatisfy { abs($0.0 - $0.1) <= 15 }
            }
            return close(whiteBar, [242, 51, 42]) && close(blackBar, [131, 76, 195])
        }, object: nil)
        let result = XCTWaiter.wait(for: [ready], timeout: 10)
        if result != .completed {
            attach(lastCapture ?? XCUIScreen.main.screenshot(), name: "false-color-render-failure")
            let details = XCTAttachment(string: lastSamples)
            details.name = "false-color-render-samples"
            details.lifetime = .keepAlways
            add(details)
        }
        XCTAssertEqual(result, .completed, "Expected fresh false-color overlay pixels, not original/stale frame: \(lastSamples)")
    }

    private func scopeReady(_ app: XCUIApplication) -> Bool {
        let monitor = element(app, "fp.monitor")
        return (monitor.value as? String ?? "").contains("Скоп готов") || element(app, "fp.scope.overlay").exists
    }

    func testCameraPropertyChoices() throws {
        let app = XCUIApplication()
        // Dedicated UI-only synthetic options; no camera permissions, live
        // connection, or PTP commands. Ordinary DEMO remains read-only.
        app.launchArguments = ["--ui-property-fixtures"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer { app.terminate() }

        let iso = app.buttons["fp.property.d21e"]
        let previous = app.buttons["fp.property.d21e.previous"]
        let next = app.buttons["fp.property.d21e.next"]
        XCTAssertTrue(element(app, "fp.property.fixture").waitForExistence(timeout: 20))
        XCTAssertTrue(iso.waitForExistence(timeout: 10))
        XCTAssertEqual(iso.value as? String, "100")
        XCTAssertFalse(previous.isEnabled, "Cannot step below the first advertised ISO")
        XCTAssertTrue(next.isEnabled)
        next.tap()
        waitUntil("One tap increments ISO") { iso.value as? String == "125" }

        // Open independent native List, scroll beyond initial screen and
        // select one option with exactly one tap.
        iso.tap()
        let done = app.buttons["fp.property.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        let list = element(app, "fp.property.options")
        let far = app.buttons["fp.property.d21e.option.32000"]
        for _ in 0..<12 {
            if far.exists && far.isHittable { break }
            if list.exists && list.isHittable { list.swipeUp() }
            else { app.swipeUp() }
        }
        XCTAssertTrue(far.waitForExistence(timeout: 8), "Last ISO choice must be reachable by scrolling")
        XCTAssertTrue(far.isHittable)
        shot(app, name: "05-camera-iso-list")
        far.tap()
        waitUntil("Single selection dismisses property sheet") { !done.exists }
        waitUntil("Selected ISO displayed") { iso.value as? String == "32000" }
        XCTAssertFalse(next.isEnabled, "Cannot step past the last advertised ISO")
        XCTAssertTrue(previous.isEnabled)
        previous.tap()
        waitUntil("One tap decrements ISO") { iso.value as? String == "25600" }

        // A second setting uses the same component, including signed
        // wire values for exposure compensation rather than unsigned sort.
        let exposure = app.buttons["fp.property.5010"]
        let strip = element(app, "fp.properties.strip")
        for _ in 0..<12 {
            if exposure.exists && exposure.isHittable { break }
            guard strip.exists, strip.isHittable else { break }
            strip.swipeLeft()
        }
        XCTAssertTrue(exposure.waitForExistence(timeout: 8))
        XCTAssertTrue(exposure.isHittable)
        XCTAssertEqual(exposure.value as? String, "+0.0 EV")
        let exposurePrevious = app.buttons["fp.property.5010.previous"]
        // Reveal the previous control if the strip ends at the card center.
        if !exposurePrevious.isHittable { strip.swipeLeft() }
        XCTAssertTrue(exposurePrevious.isHittable)
        exposurePrevious.tap()
        waitUntil("Signed EV decrements correctly") { exposure.value as? String == "-0.5 EV" }
        shot(app, name: "06-camera-property-step")
    }

    private func revealPropertyControl(_ app: XCUIApplication, _ target: XCUIElement) {
        let identifiedStrip = app.scrollViews["fp.properties.strip"]
        let matchingStrip = element(app, "fp.properties.strip")
        for attempt in 0..<12 {
            if target.exists && target.isHittable { return }
            // SwiftUI can expose a horizontal ScrollView as a generic element
            // rather than a scroll view. Fall back only to a short horizontal
            // rail, never the main monitor or the vertical landscape tools.
            let strip: XCUIElement?
            if identifiedStrip.exists && identifiedStrip.isHittable { strip = identifiedStrip }
            else if matchingStrip.exists && matchingStrip.isHittable { strip = matchingStrip }
            else {
                strip = app.scrollViews.allElementsBoundByIndex.first {
                    $0.isHittable && $0.frame.height >= 40 && $0.frame.height < 95 &&
                    $0.frame.width > $0.frame.height * 2
                }
            }
            guard let strip else { break }
            if attempt < 6 { strip.swipeLeft() } else { strip.swipeRight() }
        }
        XCTAssertTrue(target.waitForExistence(timeout: 10), "Camera property control missing")
        XCTAssertTrue(target.isHittable, "Camera property control must be reachable")
    }

    private func revealPropertyOption(_ app: XCUIApplication, _ target: XCUIElement) {
        let list = element(app, "fp.property.options")
        for _ in 0..<12 {
            if target.exists && target.isHittable { return }
            if list.exists && list.isHittable { list.swipeUp() }
            else {
                // In a compact landscape sheet the list may be an AX table or
                // collection view rather than a generic ScrollView.
                let candidates = app.tables.allElementsBoundByIndex + app.collectionViews.allElementsBoundByIndex
                if let nativeList = candidates.filter({ $0.isHittable && $0.frame.height > 100 })
                    .max(by: { $0.frame.height < $1.frame.height }) {
                    nativeList.swipeUp()
                } else {
                    app.swipeUp()
                }
            }
        }
        XCTAssertTrue(target.waitForExistence(timeout: 10), "Advertised camera option missing")
        XCTAssertTrue(target.isHittable, "Advertised camera option must be reachable")
    }

    func testCameraPropertyChoicesLandscape() throws {
        let app = XCUIApplication()
        // Local UI fixtures only. No camera, no permission prompt and no
        // transport connection. The app must remain disconnected.
        app.launchArguments = ["--ui-property-fixtures"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        XCTAssertTrue(element(app, "fp.property.fixture").waitForExistence(timeout: 20))
        let monitor = element(app, "fp.monitor")
        XCTAssertTrue(monitor.waitForExistence(timeout: 15))
        XCUIDevice.shared.orientation = .landscapeLeft
        assertMonitorLayout(app, monitor: monitor, landscape: true)

        let iso = app.buttons["fp.property.d21e"]
        revealPropertyControl(app, iso)
        XCTAssertEqual(iso.value as? String, "100")
        let done = app.buttons["fp.property.done"]
        iso.tap()
        XCTAssertTrue(done.waitForExistence(timeout: 15))
        let same = app.buttons["fp.property.d21e.option.100"]
        revealPropertyOption(app, same)
        same.tap()
        waitUntil("Current ISO selection dismisses sheet", timeout: 20) { !done.exists }
        waitUntil("Current ISO is unchanged and visible", timeout: 20) {
            iso.isHittable && iso.value as? String == "100"
        }

        // Open the same long, independent numeric list after rotation.
        // ISO 800 is beyond the first visible rows of a landscape sheet.
        iso.tap()
        XCTAssertTrue(done.waitForExistence(timeout: 15))
        let iso800 = app.buttons["fp.property.d21e.option.800"]
        revealPropertyOption(app, iso800)
        attach(XCUIScreen.main.screenshot(), name: "07-landscape-iso-options")
        iso800.tap()
        waitUntil("One ISO row tap dismisses landscape selector", timeout: 20) { !done.exists }
        waitUntil("Landscape ISO selection applied", timeout: 20) { iso.value as? String == "800" }

        // Shutter duration is sorted as a rational, not the encoded integer.
        let shutter = app.buttons["fp.property.d20d"]
        revealPropertyControl(app, shutter)
        XCTAssertEqual(shutter.value as? String, "1/50")
        shutter.tap()
        XCTAssertTrue(done.waitForExistence(timeout: 15))
        let slower = app.buttons["fp.property.d20d.option." + String(0x10019)]
        revealPropertyOption(app, slower)
        slower.tap()
        waitUntil("One shutter row tap dismisses landscape selector", timeout: 20) { !done.exists }
        waitUntil("Shutter selection applied", timeout: 20) { shutter.value as? String == "1/25" }
        let shutterNext = app.buttons["fp.property.d20d.next"]
        XCTAssertTrue(shutterNext.waitForExistence(timeout: 10))
        XCTAssertFalse(shutterNext.isEnabled, "Cannot step beyond slowest advertised duration")
        let shutterPrevious = app.buttons["fp.property.d20d.previous"]
        revealPropertyControl(app, shutterPrevious)
        XCTAssertTrue(shutterPrevious.isEnabled)
        shutterPrevious.tap()
        waitUntil("Shutter previous step is exactly one advertised choice", timeout: 20) {
            shutter.value as? String == "1/50"
        }
    }

    func testConnectionChoices() throws {
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer { app.terminate() }
        let open = app.buttons["fp.connect.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 30))
        open.tap()
        for id in ["fp.connect.usb", "fp.connect.qr", "fp.connect.smartphone"] {
            let button = app.buttons[id]
            revealInSheet(app, button)
            XCTAssertTrue(button.waitForExistence(timeout: 15), "Missing connection path: \(id)")
            XCTAssertTrue(button.isEnabled)
        }
        // Expand smartphone-specific manual IP separately from PC Remote.
        // Check the field and the disabled empty submit, without connecting.
        let disclosureButton = app.buttons["Указать IP камеры вручную"]
        let disclosure = disclosureButton.exists ? disclosureButton :
            app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Указать IP камеры вручную")).firstMatch
        revealInSheet(app, disclosure)
        XCTAssertTrue(disclosure.waitForExistence(timeout: 15), "Smartphone manual IP disclosure missing")
        XCTAssertTrue(disclosure.isHittable)
        disclosure.tap()
        let smartphoneManual = app.textFields["fp.connect.smartphone.ip"]
        revealInSheet(app, smartphoneManual)
        XCTAssertTrue(smartphoneManual.waitForExistence(timeout: 15), "Smartphone manual IP field missing")
        XCTAssertTrue(smartphoneManual.isHittable)
        let smartphoneSubmit = app.buttons["Подключиться к смартфонному режиму"]
        revealInSheet(app, smartphoneSubmit)
        XCTAssertTrue(smartphoneSubmit.waitForExistence(timeout: 15))
        XCTAssertFalse(smartphoneSubmit.isEnabled, "Empty smartphone IP must not initiate network access")
        let manual = app.textFields["fp.connect.manualip"]
        revealInSheet(app, manual)
        XCTAssertTrue(manual.waitForExistence(timeout: 15), "Manual IP must remain available")
        shot(app, name: "05-connection-options")
    }

    func testLandscapeEvidence() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-demo", "--ui-isolated-settings"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        let monitor = element(app, "fp.monitor")
        let status = element(app, "fp.status")
        XCTAssertTrue(status.waitForExistence(timeout: 20))
        XCTAssertTrue(monitor.waitForExistence(timeout: 15))
        waitUntil("Processed synthetic image", timeout: 30) { self.processedFrameReady(app) }
        assertMonitorLayout(app, monitor: monitor, landscape: false)
        shot(app, name: "01-portrait-demo")

        XCUIDevice.shared.orientation = .landscapeLeft
        assertMonitorLayout(app, monitor: monitor, landscape: true)
        waitUntil("Still DEMO after real simulator rotation", timeout: 20) {
            status.label.localizedCaseInsensitiveContains("DEMO")
        }
        waitUntil("Processed image after rotation", timeout: 30) { self.processedFrameReady(app) }
        captureLandscape(app, monitor: monitor)
        XCUIDevice.shared.orientation = .portrait
        assertMonitorLayout(app, monitor: monitor, landscape: false)
        shot(app, name: "04-portrait-after-rotation")
    }

    func testDemoAndRotation() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-demo", "--ui-isolated-settings"]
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
        assertFalseColorRendered(app, monitor: monitor)
        shot(app, name: "02d-false-color-chart")
        openTool(app, "falseColor")
        switchOn(app, app.switches["fp.falseColor.toggle"], false)
        closeSheet(app)

        openTool(app, "scope")
        let waveform = app.buttons["fp.scope.waveform"]
        revealInSheet(app, waveform)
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
        captureLandscape(app, monitor: monitor)

        XCUIDevice.shared.orientation = .portrait
        assertMonitorLayout(app, monitor: monitor, landscape: false)
        shot(app, name: "04-portrait-after-rotation")
    }
}

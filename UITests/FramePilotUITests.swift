import XCTest

final class FramePilotUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure=false
    }
    private func shot(_ app:XCUIApplication,name:String){
        let screenshot=XCTAttachment(screenshot:app.screenshot())
        screenshot.name=name;screenshot.lifetime = .keepAlways;add(screenshot)
    }
    func testDemoAndRotation() throws {
        let app=XCUIApplication()
        app.launchArguments=["--ui-demo"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        let monitor=app.descendants(matching:.any).matching(identifier:"fp.monitor").firstMatch
        let label=app.descendants(matching:.any).matching(identifier:"fp.status").firstMatch
        XCTAssertTrue(label.waitForExistence(timeout:15),"DEBUG test chart must be explicit, not actual camera connection")
        let demo=NSPredicate(format:"label CONTAINS[c] 'DEMO'")
        expectation(for:demo,evaluatedWith:label)
        waitForExpectations(timeout:10)
        XCTAssertTrue(monitor.waitForExistence(timeout:10))
        shot(app,name:"01-portrait-demo")
        let zebra=app.buttons["fp.tool.zebra"]
        XCTAssertTrue(zebra.waitForExistence(timeout:8))
        XCTAssertTrue(zebra.isHittable);zebra.tap()
        let toggle=app.switches["fp.zebra.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout:5))
        if (toggle.value as? String) != "1" {toggle.tap()}
        shot(app,name:"02-zebra-tool")
        let done=app.buttons["Готово"]
        if done.exists && done.isHittable {done.tap();shot(app,name:"02b-zebra-chart")}
        // Launch a clean demo to restore default presentation before rotation.
        app.terminate()
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        XCTAssertTrue(label.waitForExistence(timeout:15))
        shot(app,name:"03-landscape-demo")
        if monitor.exists { XCTAssertFalse(monitor.frame.isEmpty) }
        let record=app.buttons["fp.camera.record"];if record.exists {XCTAssertFalse(record.isEnabled,"Camera record cannot work in demo")}
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
    }
}

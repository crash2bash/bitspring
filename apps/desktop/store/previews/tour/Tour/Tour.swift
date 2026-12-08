import XCTest

// The App Store preview's take: one pass through the demo app, paced for the camera.
// Player → Signal → Library → an album → Equalizer: Audeze LCD-2 picked from the AutoEQ catalogue → Player.
final class Tour: XCTestCase {
    func testTour() throws {
        let app = XCUIApplication(bundleIdentifier: "dev.local.hifi.native")
        // English whatever the simulator's language: the taps below find the controls by their English labels.
        app.launchArguments = ["-language", "en", "-demo", "eqprofile", "-tab", "player", "-face", "cover"]
        app.launch()
        func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
        }
        func hold(_ s: Double) { Thread.sleep(forTimeInterval: s) }
        hold(3.5)
        app.buttons["Signal"].firstMatch.tap()
        hold(3.5)
        app.buttons["Library"].firstMatch.tap()
        hold(1.5)
        at(220, 760).press(forDuration: 0.05, thenDragTo: at(220, 420), withVelocity: 260, thenHoldForDuration: 0.2)
        hold(1.2)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Strings in Winter, Halvorsen'")).firstMatch.tap()
        hold(2.8)
        app.buttons["Equalizer"].firstMatch.tap()
        hold(2)
        // Down to Headphones, then the catalogue.
        at(220, 760).press(forDuration: 0.05, thenDragTo: at(220, 140), withVelocity: 700, thenHoldForDuration: 0.1)
        hold(0.8)
        app.buttons["Headphone profiles…"].firstMatch.tap()
        hold(1.5)
        for ch in "LCD-2" { app.typeText(String(ch)); hold(0.18) }
        hold(1.2)
        app.buttons["Audeze LCD-2, 3 measurements"].firstMatch.tap()
        hold(1.3)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'oratory1990'")).firstMatch.tap()
        hold(1.2)
        // Back up to the curve, now the LCD-2's.
        at(220, 200).press(forDuration: 0.05, thenDragTo: at(220, 860), withVelocity: 700, thenHoldForDuration: 0.1)
        hold(3)
        app.buttons["Player"].firstMatch.tap()
        hold(1)
        app.buttons["Cover"].firstMatch.tap()
        hold(2.5)
    }
}

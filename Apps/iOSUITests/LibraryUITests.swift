import notify
import RFBTestServer
import UIKit
import XCTest

/// The library and what is opened from it, with a library of samples.
@MainActor
final class LibraryUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        let data = FileManager.default.temporaryDirectory
            .appending(path: "OpenScreensUITests-\(UUID().uuidString)")
        app.launchEnvironment["OPENSCREENS_DATA_DIR"] = data.path
        app.launchEnvironment["OPENSCREENS_SAMPLE_DATA"] = "1"
        self.app = app
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    /// Quick Connect looked at the clipboard by itself as it opened, for an
    /// address to offer. That has the system ask whether the app may read
    /// what was copied in another, and without leave there was no Paste.
    func testAnAddressCopiedInAnotherAppIsPastedIntoQuickConnect() throws {
        // The test is an app of its own.
        UIPasteboard.general.string = "vnc://studio.local"
        app.launch()
        let quickConnect = app.buttons["Quick Connect"].firstMatch
        XCTAssertTrue(quickConnect.waitForExistence(timeout: 20))
        quickConnect.tap()

        let address = app.textFields.firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 10), "Quick Connect never opened")
        let paste = app.buttons["Paste"].firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 5), "no way to paste")
        paste.tap()

        let pasted = expectation(
            for: NSPredicate(format: "value == %@", "vnc://studio.local"), evaluatedWith: address)
        wait(for: [pasted], timeout: 5)
        XCTAssertTrue(app.buttons["Connect"].firstMatch.isEnabled)
    }

    /// A form on iPhone and iPad shows only the example in a text field, and
    /// a new computer's said “Optional” with no word of what was.
    func testTheFieldsOfANewComputerSayWhatTheyAreFor() throws {
        app.launch()
        let add = app.buttons["Add Computer"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 20))
        add.tap()
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 10), "the editor never opened")
        for name in ["Name", "Address", "Port", "User Name", "Password"] {
            let label = app.staticTexts[name].firstMatch
            for _ in 0..<3 where !label.exists { app.swipeUp() }
            XCTAssertTrue(label.exists, "nothing says which field is for: \(name)")
        }
    }

    /// Whether to connect to the address of a link was asked over the
    /// library, for which the screen of the session went away. It ran on
    /// without one, whatever the answer was, with nowhere to end it from.
    func testALinkIsAskedAboutInFrontOfTheSessionOnScreen() async throws {
        let image = try XCTUnwrap(DemoDesktop.image(width: 800, height: 600))
        let first = RFBTestServer(image: image), second = RFBTestServer(image: image)
        defer {
            first.stop()
            second.stop()
        }
        let ports = (first: try await first.start(), second: try await second.start())
        app.launchEnvironment["OPENSCREENS_CONNECT"] = "vnc://127.0.0.1:\(ports.first)"
        app.launchEnvironment["OPENSCREENS_KIND"] = "linux"
        app.launch()
        let isConnected = await first.waitForEvents(timeout: .seconds(20)) { $0.contains(.connected) }
        XCTAssertTrue(isConnected, "the app never connected")
        let screen = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Screen of")).firstMatch
        XCTAssertTrue(screen.waitForExistence(timeout: 10), "the remote screen never appeared")

        let link = try XCTUnwrap(URL(string: "openscreens://127.0.0.1:\(ports.second)?kind=linux"))
        let question = app.alerts.firstMatch
        XCUIDevice.shared.system.open(link)
        XCTAssertTrue(question.waitForExistence(timeout: 10), "the link was not asked about")
        XCTAssertTrue(screen.exists, "the question took the session's screen away")
        question.buttons["Cancel"].tap()
        XCTAssertTrue(question.waitForNonExistence(timeout: 5))
        XCTAssertTrue(screen.exists)
        XCTAssertFalse(first.events.contains(.disconnected))
        XCTAssertFalse(second.events.contains(.connected))

        XCUIDevice.shared.system.open(link)
        XCTAssertTrue(question.waitForExistence(timeout: 10), "the link was not asked about")
        question.buttons["Connect"].tap()
        let hasMoved = await second.waitForEvents(timeout: .seconds(20)) { $0.contains(.connected) }
        XCTAssertTrue(hasMoved, "the app never connected to the link's address")
        let hasEnded = await first.waitForEvents(timeout: .seconds(5)) { $0.contains(.disconnected) }
        XCTAssertTrue(hasEnded, "the session before is still running")
        XCTAssertTrue(screen.waitForExistence(timeout: 10))
        let isDrawn = await showsAPicture()
        XCTAssertTrue(isDrawn, "the new session's screen stayed black")
    }

    /// A sheet that was open when the app was left lay in front of the lock
    /// when it was back, and could be used: the settings, say, where the lock
    /// is turned off.
    func testTheLockCoversAnOpenSheet() throws {
        let face = SimulatedFace()
        defer { face.forget() }
        app.launchArguments = ["-requiresAuthentication", "YES"]
        app.launch()
        let lock = app.staticTexts["SoSoRemote Is Locked"].firstMatch
        XCTAssertTrue(lock.waitForExistence(timeout: 20), "the app did not lock")
        XCTAssertTrue(face.unlock(until: { !lock.exists }), "the lock did not open")

        app.buttons["Quick Connect"].firstMatch.tap()
        let address = app.textFields.firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 10), "Quick Connect never opened")
        address.typeText("studio.local")
        // An iPhone Duo in the Simulator does not go home when it is told to.
        XCUIApplication(bundleIdentifier: "com.apple.Preferences").activate()
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
        app.activate()

        XCTAssertTrue(lock.waitForExistence(timeout: 10), "the app did not lock again")
        XCTAssertFalse(address.isHittable, "the sheet is in front of the lock")

        // Behind the lock it is as it was left.
        XCTAssertTrue(face.unlock(until: { !lock.exists }), "the lock did not open")
        XCTAssertTrue(address.isHittable)
        XCTAssertEqual(address.value as? String, "studio.local")
    }

    /// A library that was damaged was put aside without a word, and an empty
    /// one took its place, as if everything in it had been deleted.
    func testADamagedLibraryIsSpokenOf() throws {
        let folder = URL(filePath: try XCTUnwrap(app.launchEnvironment["OPENSCREENS_DATA_DIR"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not a library".utf8).write(to: folder.appending(path: "Library.json"))
        app.launchEnvironment["OPENSCREENS_SAMPLE_DATA"] = nil
        app.launch()

        let notice = app.staticTexts["Your library could not be read"].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 20), "nothing was said")
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.lifetime = .keepAlways
        add(picture)
        app.buttons["OK"].firstMatch.tap()
        XCTAssertTrue(notice.waitForNonExistence(timeout: 5), "the notice stayed")
    }

    /// Waits for something other than black in the middle of the screen.
    private func showsAPicture() async -> Bool {
        for _ in 0..<20 {
            var middle: [UInt8] = [0, 0, 0, 0]
            if let picture = XCUIScreen.main.screenshot().image.cgImage {
                let context = CGContext(
                    data: &middle, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                context?.draw(picture, in: CGRect(
                    x: -picture.width / 2, y: -picture.height / 2, width: picture.width, height: picture.height))
            }
            if middle[..<3].contains(where: { $0 > 40 }) { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return false
    }
}

/// The face, or the finger, that a simulator takes for its owner's.
@MainActor
private struct SimulatedFace {
    private static let enrollment = "com.apple.BiometricKit.enrollmentChanged"

    init() {
        enroll(true)
    }

    func forget() {
        enroll(false)
    }

    private func enroll(_ isEnrolled: Bool) {
        var token: Int32 = 0
        notify_register_check(Self.enrollment, &token)
        notify_set_state(token, isEnrolled ? 1 : 0)
        notify_post(Self.enrollment)
        notify_cancel(token)
    }

    /// Shows the owner until the app has seen them. The system takes a moment
    /// to start looking, and what it is shown before counts for nothing.
    func unlock(until isUnlocked: () -> Bool) -> Bool {
        for _ in 0..<20 {
            notify_post("com.apple.BiometricKit_Sim.pearl.match")
            notify_post("com.apple.BiometricKit_Sim.fingerTouch.match")
            RunLoop.current.run(until: .now + 0.5)
            if isUnlocked() { return true }
        }
        return false
    }
}

#if targetEnvironment(simulator)
extension LibraryUITests {
    private func directoryRequest(_ path: String, _ body: [String: Any]?, token: String? = nil) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:8787/v1/" + path)!)
        request.httpMethod = path == "tickets/inbox" ? "GET" : (body == nil ? "DELETE" : "POST")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testWelcomeOpensAccount() throws {
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment.removeValue(forKey: "OPENSCREENS_SAMPLE_DATA")
        app.launch()
        let login = app.buttons["account.welcome"].firstMatch
        XCTAssertTrue(login.waitForExistence(timeout: 15))
        XCTAssertTrue(login.isHittable)
        XCTAssertTrue(app.buttons["快速连接"].firstMatch.exists)
        XCTAssertTrue(app.buttons["添加电脑"].firstMatch.exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        login.tap()
        XCTAssertTrue(app.textFields["用户名"].firstMatch.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["创建账号"].firstMatch.exists)
    }

    private func openAccountPanel() {
        app.launch()
        let button = app.buttons["account.devices"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 12))
        button.tap()
    }

    func testRevokedPhoneReturns() throws {
        try XCTSkipUnless(Bundle(for: LibraryUITests.self).bundleIdentifier?.hasPrefix("dev.pokyu.accountcheck.") == true)
        continueAfterFailure = false
        openAccountPanel()
        XCTAssertTrue(app.staticTexts["登录已失效，请重新登录。"].firstMatch.waitForExistence(timeout: 8))
        app.terminate()
        openAccountPanel()
        let email = app.textFields["用户名"].firstMatch
        XCTAssertTrue(email.waitForExistence(timeout: 6))
        XCTAssertFalse(app.staticTexts["登录已失效，请重新登录。"].firstMatch.exists)
        email.tap()
        email.typeText("ui@example.org")
        let password = app.secureTextFields.firstMatch
        password.tap()
        password.typeText("TemporaryTest123")
        XCTAssertFalse(app.textFields["本机名称"].firstMatch.exists)
        let submit = app.buttons["登录"].firstMatch
        if !submit.isHittable { app.swipeUp() }
        submit.tap()
        XCTAssertTrue(deviceLabel("iPhone").waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["仅在本机退出"].firstMatch.exists)
        app.buttons["修改密码"].firstMatch.tap()
        for (label, value) in [("当前密码", "TemporaryTest123"), ("新密码", "NewTemporary456"), ("确认新密码", "NewTemporary456")] {
            let field = app.secureTextFields[label].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 6))
            field.tap()
            field.typeText(value)
        }
        let save = app.buttons["修改密码并退出其他设备"].firstMatch
        if !save.isHittable { app.swipeUp() }
        save.tap()
        let back = app.buttons["返回账号"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        back.tap()
        XCTAssertTrue(deviceLabel("iPhone").waitForExistence(timeout: 6))
    }

    func testOfflineSignOut() throws {
        try XCTSkipUnless(Bundle(for: LibraryUITests.self).bundleIdentifier?.hasPrefix("dev.pokyu.accountcheck.") == true)
        continueAfterFailure = false
        app.launch()
        let retry = app.buttons["account.retrySync"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 12))
        retry.tap()
        app.buttons["account.devices"].firstMatch.tap()
        let logout = app.buttons["退出登录并移除本机"].firstMatch
        XCTAssertTrue(logout.waitForExistence(timeout: 8))
        logout.tap()
        let local = app.buttons["仅在本机退出"].firstMatch
        XCTAssertTrue(local.waitForExistence(timeout: 8))
        local.tap()
        app.buttons["清除本机登录"].firstMatch.tap()
        let email = app.textFields["用户名"].firstMatch
        XCTAssertTrue(email.waitForExistence(timeout: 6))
        app.terminate()
        openAccountPanel()
        XCTAssertTrue(email.waitForExistence(timeout: 6))
        XCTAssertFalse(logout.exists)
    }

    private func deviceLabel(_ model: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", model + " · ")).firstMatch
    }

    /// Attach without relaunching: the demo owns its temporary credentials and RFB port.
    func testSharedDeskFromAccountPanel() async throws {
        try XCTSkipUnless(Bundle(for: LibraryUITests.self).bundleIdentifier?.hasPrefix("dev.pokyu.deskcheck.") == true)
        continueAfterFailure = false
        let desk = XCUIApplication(bundleIdentifier: "dev.pokyu.sosoremote.desk")
        XCTAssertNotEqual(desk.state, .notRunning, "Start the shared desk demo before testing")
        desk.activate()
        let canvas = desk.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Screen of")).firstMatch
        if !canvas.exists {
            let host = desk.staticTexts["共享清单 · 模拟桌面"].firstMatch
            XCTAssertTrue(host.waitForExistence(timeout: 10))
            let connect = desk.buttons["连接"].firstMatch
            XCTAssertTrue(connect.waitForExistence(timeout: 5))
            connect.tap()
        }
        XCTAssertTrue(canvas.waitForExistence(timeout: 15))
        try await Task.sleep(for: .seconds(3))
        XCTAssertFalse(desk.textFields.firstMatch.exists)
        let phone = UIDevice.current.userInterfaceIdiom == .phone
        // In portrait the iPhone's top controls shift the fitted picture down.
        // The screen midpoint can land in the gutter above the third item.
        let thirdRow: CGFloat = phone ? 0.54 : 0.5
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: thirdRow)).tap()
        try await Task.sleep(for: .milliseconds(500))
        // Sample the blank right side of the row. Selection changes white to mint.
        let picture = try XCTUnwrap(desk.screenshot().image.cgImage)
        var pixel = [UInt8](repeating: 0, count: 4)
        try pixel.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(picture, in: CGRect(
                x: -CGFloat(picture.width) * 0.8, y: -CGFloat(picture.height) * (1 - thirdRow),
                width: CGFloat(picture.width), height: CGFloat(picture.height)))
        }
        XCTAssertGreaterThan(pixel[1], 225)
        XCTAssertGreaterThan(Int(pixel[1]) - Int(pixel[0]), 7, "Third row did not receive focus")
        if phone {
            desk.typeText("设计")
            try await Task.sleep(for: .milliseconds(650))
            desk.typeText("评审")
        } else {
            desk.typeText(" 14")
            try await Task.sleep(for: .milliseconds(750))
            desk.typeText(XCUIKeyboardKey.delete.rawValue)
            try await Task.sleep(for: .milliseconds(400))
            desk.typeText("5:00")
            try await Task.sleep(for: .milliseconds(800))
            canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: thirdRow)).tap()
        }
        XCTAssertFalse(desk.textFields.firstMatch.exists)
        try await Task.sleep(for: .milliseconds(600))
        let capture = XCTAttachment(screenshot: desk.screenshot())
        capture.lifetime = .keepAlways
        add(capture)
    }

    /// Dedicated clean internet build only. Never submit credentials or create an account.
    func testInternetFirstUse() throws {
        try XCTSkipUnless(Bundle(for: LibraryUITests.self).bundleIdentifier?.hasPrefix("dev.pokyu.internetcheck.") == true)
        continueAfterFailure = false
        app.launch()
        let name = app.textFields["internet.username"].firstMatch
        let password = app.secureTextFields["internet.password"].firstMatch
        let invitation = app.secureTextFields["internet.invitation"].firstMatch
        let submit = app.buttons["internet.submit"].firstMatch
        let mode = app.buttons["internet.switch"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 20))
        XCTAssertTrue(password.exists && submit.exists && mode.exists)
        XCTAssertFalse(submit.isEnabled)
        XCTAssertFalse(invitation.exists)
        XCTAssertFalse(app.textFields["账号服务地址"].exists)
        name.tap()
        name.typeText("sample")
        password.tap()
        password.typeText("demo")
        XCTAssertTrue(submit.isEnabled, "A short test password and username must not require an email")
        if !mode.isHittable { app.swipeUp() }
        mode.tap()
        // The test targets the current invitation-only internet service.
        XCTAssertTrue(invitation.waitForExistence(timeout: 20))
        XCTAssertFalse(submit.isEnabled)
        XCTAssertFalse(app.textFields["账号服务地址"].exists)
        if !mode.isHittable { app.swipeUp() }
        mode.tap()
        XCTAssertTrue(password.waitForExistence(timeout: 5))
        XCTAssertFalse(submit.isEnabled)
        XCTAssertFalse(invitation.exists)
        XCTAssertEqual(name.value as? String, "sample")
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.lifetime = .keepAlways
        add(capture)
    }

    /// External counterparts must be isolated fixtures. Operates only the
    /// DeskClock stopwatch and timer in the approved Android emulator session.
    func testPhoneAssistance() async throws {
        try XCTSkipUnless(Bundle(for:LibraryUITests.self).bundleIdentifier?.hasPrefix("dev.pokyu.assistcheck.") == true)
        continueAfterFailure = false
        enum Failure:Error { case timeout, missingControl, badFixture }
        let root = URL.documentsDirectory
        func signal(_ name:String) throws {
            try Data([1]).write(to:root.appendingPathComponent(name),options:.atomic)
        }
        func waitFor(_ name:String, seconds:Int = 65) async throws {
            for _ in 0..<(seconds*5) {
                if FileManager.default.fileExists(atPath:root.appendingPathComponent(name).path) { return }
                try await Task.sleep(for:.milliseconds(200))
            }
            XCTFail("Timed out at "+name)
            throw Failure.timeout
        }
        func tap(_ item:XCUIElement, seconds:Double = 10) throws {
            guard item.waitForExistence(timeout:seconds), item.isHittable else { throw Failure.missingControl }
            item.tap()
        }
        func capture(_ name:String) throws {
            try app.screenshot().pngRepresentation.write(to:root.appendingPathComponent(name+".png"),options:.atomic)
        }
        try signal("assist-ready")
        defer { try? signal("stop-record") }
        app.launch()
        let name = app.textFields["internet.username"].firstMatch
        let password = app.secureTextFields["internet.password"].firstMatch
        guard name.waitForExistence(timeout:20) else { throw Failure.missingControl }
        try await waitFor("lab.json")
        let file = root.appendingPathComponent("lab.json")
        let fields = try JSONDecoder().decode([String].self,from:Data(contentsOf:file))
        try FileManager.default.removeItem(at:file)
        guard fields.count == 2, fields[0].range(of:"^lab[0-9a-f]{32}$",options:.regularExpression) != nil,
              fields[1].range(of:"^[0-9a-f]{32}$",options:.regularExpression) != nil else { throw Failure.badFixture }
        try tap(name)
        name.typeText(fields[0])
        try tap(password)
        password.typeText(fields[1])
        let login = app.buttons["internet.submit"].firstMatch
        if !login.isHittable { app.swipeUp() }
        try tap(login)
        let home = app.buttons["internet.shelf.all"].firstMatch
        guard home.waitForExistence(timeout:45) else { throw Failure.missingControl }
        for source in [XCUIApplication(bundleIdentifier:"com.apple.springboard"),app!] {
            let offer = source.buttons.matching(NSPredicate(format:"label IN %@",["Not Now","以后再说","暂不","现在不要"])).firstMatch
            if offer.waitForExistence(timeout:1.2) && offer.isHittable { offer.tap(); break }
        }
        let receiving = FileManager.default.fileExists(atPath:root.appendingPathComponent("receive").path)
        let broadcast = FileManager.default.fileExists(atPath:root.appendingPathComponent("broadcast").path)
        let onlyView = FileManager.default.fileExists(atPath:root.appendingPathComponent("readonly").path)
        let request = app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@ AND label CONTAINS %@",
            broadcast ? "phone.view." : "phone.control.",broadcast ? "Lab Broadcast" : "Pixel B")).firstMatch
        try signal("library")
        if receiving {
            let share = app.buttons["phone.share"].firstMatch
            guard share.waitForExistence(timeout:120) else { throw Failure.timeout }
            try capture("incoming")
            try signal("confirmed")
            try tap(app.buttons["phone.end"].firstMatch)
            try await Task.sleep(for:.seconds(1))
            XCTAssertFalse(share.exists)
            try signal("verified")
            return
        }
        guard request.waitForExistence(timeout:45) else {
            try capture("unavailable")
            throw Failure.missingControl
        }
        try capture("phones")
        try signal("record")
        try await Task.sleep(for:.seconds(1.6))
        try tap(request)
        try signal("invited")
        try await Task.sleep(for:.milliseconds(700))
        try capture("pending")
        let screen = app.descendants(matching:.any)["phone.screen"].firstMatch
        let end = app.buttons["phone.end"].firstMatch
        guard screen.waitForExistence(timeout:broadcast ? 160 : 95) else {
            try capture("noscreen")
            throw Failure.timeout
        }
        let mode = app.staticTexts["phone.mode"].firstMatch
        if onlyView || broadcast { XCTAssertTrue(mode.label.hasPrefix("仅观看")) }
        else { XCTAssertTrue(mode.label.hasPrefix("可操作") || mode.label.hasPrefix("操作暂停")) }
        try signal("frame")
        try capture("first")
        if broadcast {
            XCTAssertFalse(app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                            "phone.control.","Lab Broadcast")).firstMatch.exists)
            try await Task.sleep(for:.seconds(3))
            try capture("broadcast-screen")
        } else {
            try await waitFor("clock-ready",seconds:95)
            if !onlyView {
                let active = NSPredicate(format:"label BEGINSWITH %@", "可操作")
                guard app.staticTexts.matching(active).firstMatch.waitForExistence(timeout:12) else { throw Failure.missingControl }
            }
            try capture("clock")
            func point(_ dx:Double,_ dy:Double) -> XCUICoordinate {
                screen.coordinate(withNormalizedOffset:CGVector(dx:dx,dy:dy))
            }
            // The test fixture may also request four complete 4–8–delete–delete
            // cycles on a disposable Android Clock. The host checks each result.
            for index in 1...17 {
                let next = "step-\(index)"
                try await waitFor(next,seconds:95)
                let step = try String(contentsOf:root.appendingPathComponent(next),encoding:.utf8)
                if step == "finish" { break }
                guard screen.exists, end.isHittable else { throw Failure.missingControl }
                print("Gesture status", index, mode.label)
                switch step {
                case "stopwatch": point(0.777,0.104).tap()
                case "play": point(0.50,0.872).tap()
                case "timer": point(0.553,0.104).tap()
                case "four": point(0.19,0.47).tap()
                case "eight": point(0.50,0.575).tap()
                case "clearDigit": point(0.895,0.204).tap()
                case "swipe": point(0.18,0.54).press(forDuration:0.08,thenDragTo:point(0.82,0.54),
                                                        withVelocity:.fast,thenHoldForDuration:0)
                default: throw Failure.badFixture
                }
                try signal("sent-\(index)")
                let digit = ["four","eight","clearDigit"].contains(step)
                try await Task.sleep(for:.milliseconds(digit ? 900 : 2000))
                try capture("after-\(index)")
            }
            try capture("result")
        }
        try tap(end)
        XCTAssertTrue(screen.waitForNonExistence(timeout:8))
        try signal("stop-record")
        XCTAssertTrue(home.waitForExistence(timeout:10))
        try capture("back")
        try signal("verified")
    }

    /// The runner receives the same temporary desktop fixture as mobile-lab.
    /// This test uses only the visible UI, including a real sign-in and device removal.
    func testInternetJourney() async throws {
        try XCTSkipUnless(Bundle(for: LibraryUITests.self).bundleIdentifier?.hasPrefix("dev.pokyu.journeycheck.") == true)
        continueAfterFailure = false
        let root = URL.documentsDirectory
        func signal(_ name: String) throws { try Data([1]).write(to: root.appendingPathComponent(name), options: .atomic) }
        func waitFor(_ name: String, seconds: Int) async throws {
            for _ in 0..<(seconds * 5) {
                if FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path) { return }
                try await Task.sleep(for: .milliseconds(200))
            }
            XCTFail("Timed out waiting for the test fixture " + name)
            throw StepFailure.timeout
        }
        enum StepFailure: Error { case missingButton, timeout }
        func tap(_ element: XCUIElement, _ seconds: TimeInterval = 8) throws {
            guard element.waitForExistence(timeout:seconds) else {
                XCTFail("No matching control for this step")
                throw StepFailure.missingButton
            }
            element.tap()
        }
        func capture(_ name: String) throws {
            try app.screenshot().pngRepresentation.write(to: root.appendingPathComponent(name + ".png"), options: .atomic)
        }
        try signal("expect-rotation")
        try signal("expect-pad")
        try signal("prepare")
        defer { try? signal("verified") }
        app.launch()
        let name = app.textFields["internet.username"].firstMatch
        let password = app.secureTextFields["internet.password"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 20))
        try await waitFor("lab.json", seconds: 55)
        let file = root.appendingPathComponent("lab.json")
        let credentials = try JSONDecoder().decode([String].self, from: Data(contentsOf: file))
        try FileManager.default.removeItem(at: file)
        guard credentials.count == 2, credentials[0].range(of: "^lab[0-9a-f]{32}$", options: .regularExpression) != nil,
              UUID(uuidString: credentials[1]) != nil else { return XCTFail("Invalid temporary fixture") }
        try tap(name)
        name.typeText(credentials[0])
        try tap(password)
        password.typeText(credentials[1])
        let login = app.buttons["internet.submit"].firstMatch
        if !login.isHittable { app.swipeUp() }
        try tap(login)
        let desktop = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Lab-Desktop", "进入桌面")).firstMatch
        guard desktop.waitForExistence(timeout: 25) else { return XCTFail("No available lab desktop") }
        // iOS may offer to save this one-off lab password. Decline only that offer.
        let prompts = [XCUIApplication(bundleIdentifier: "com.apple.springboard"), app!]
        for source in prompts {
            let offer = source.buttons.matching(NSPredicate(format: "label IN %@", ["Not Now", "以后再说", "暂不", "现在不要"])).firstMatch
            if offer.waitForExistence(timeout: 1.5) && offer.isHittable {
                offer.tap()
                break
            }
        }
        for _ in 0..<20 where !desktop.isHittable { try await Task.sleep(for: .milliseconds(250)) }
        try capture("devices")
        guard desktop.isHittable else { return XCTFail("Lab desktop covered by another interface") }
        try signal("library-ready")
        let star = app.buttons.matching(NSPredicate(format:"label == %@", "收藏 Lab-Desktop")).firstMatch
        let other = app.buttons.matching(NSPredicate(format:"label CONTAINS %@ AND label CONTAINS %@", "Lab-Viewer", "查看原因")).firstMatch
        try tap(star)
        try tap(app.buttons["internet.shelf.favorites"].firstMatch)
        XCTAssertTrue(other.waitForNonExistence(timeout:6))
        XCTAssertTrue(desktop.isHittable)
        try capture("favorites")
        let display = app.buttons["internet.display"].firstMatch
        func toggleLayout() throws {
            let layout = app.buttons["internet.layout"].firstMatch
            try tap(display)
            if !layout.waitForExistence(timeout:3) && display.isHittable { display.tap() }
            try tap(layout)
        }
        try toggleLayout()
        XCTAssertTrue(desktop.waitForExistence(timeout:5))
        try capture("compact")
        try toggleLayout()
        try tap(app.buttons["internet.shelf.all"].firstMatch)
        XCTAssertTrue(other.waitForExistence(timeout:5))
        try tap(app.buttons["internet.search"].firstMatch)
        let search = app.textFields["internet.query"].firstMatch
        try tap(search)
        search.typeText("viewer")
        XCTAssertTrue(desktop.waitForNonExistence(timeout:5))
        XCTAssertTrue(other.exists)
        try capture("search")
        try tap(app.buttons["取消"].firstMatch)
        try tap(other)
        XCTAssertTrue(app.buttons["刷新状态"].firstMatch.waitForExistence(timeout:6))
        try capture("detail")
        try tap(app.buttons["完成"].firstMatch)
        do {
            try tap(app.buttons.matching(NSPredicate(format:"label == %@", "Lab-Desktop 的更多操作")).firstMatch)
            try tap(app.buttons["加入分组"].firstMatch)
            try tap(app.buttons["internet.createGroupForDevice"].firstMatch)
            let group = app.alerts.firstMatch.textFields.firstMatch
            try tap(group)
            group.typeText("Studio")
            try tap(app.alerts.firstMatch.buttons["创建"].firstMatch)
            let folders = app.buttons["internet.groups"].firstMatch
            if folders.exists { try tap(folders) }
            try tap(app.buttons["internet.shelf.group.Studio"].firstMatch)
            XCTAssertTrue(other.waitForNonExistence(timeout:5))
            let member = app.buttons.matching(NSPredicate(format:"label CONTAINS %@", "Lab-Desktop")).firstMatch
            XCTAssertTrue(member.waitForExistence(timeout:6))
            try capture("grouped")
            try tap(app.buttons["internet.shelf.all"].firstMatch)
        }
        guard desktop.waitForExistence(timeout:25) else { return XCTFail("Lab lost its incoming connection listener") }
        try signal("record")
        try await Task.sleep(for: .seconds(1))
        let tools = app.buttons["桌面工具"].firstMatch
        if UIDevice.current.userInterfaceIdiom == .phone {
            try tap(app.buttons.matching(NSPredicate(format:"label == %@", "Lab-Desktop 的更多操作")).firstMatch)
            try tap(app.buttons["internet.startViewing"].firstMatch)
            guard tools.waitForExistence(timeout:35) else { return XCTFail("View-only connection did not start") }
        } else {
            try tap(desktop)
            guard tools.waitForExistence(timeout:35) else { return XCTFail("No remote desktop appeared") }
            try tap(tools)
            try tap(app.buttons["仅观看"].firstMatch)
        }
        let resume = app.buttons["恢复操作"].firstMatch
        guard resume.waitForExistence(timeout: 6) else { return XCTFail("View-only mode did not open") }
        let screen = app.descendants(matching:.any)["internet.screen"].firstMatch
        let pad = app.descendants(matching:.any)["internet.touchpad"].firstMatch
        let keyboard = app.buttons["显示或隐藏键盘"].firstMatch
        let keyBar = app.buttons["internet.keys"].firstMatch
        let left = app.buttons["internet.key.←"].firstMatch
        let zoom = app.buttons["internet.zoom"].firstMatch
        let pointer = app.buttons["internet.pointerMode"].firstMatch
        func tapScreen(_ x:CGFloat, _ y:CGFloat) throws {
            guard screen.waitForExistence(timeout:6) else { throw StepFailure.missingButton }
            screen.coordinate(withNormalizedOffset:CGVector(dx:x,dy:y)).tap()
        }
        XCTAssertFalse(pad.exists)
        XCTAssertFalse(keyBar.exists)
        try capture("view-only")
        try tapScreen(0.75,0.35)
        screen.twoFingerTap()
        try signal("view-tapped")
        try await waitFor("protected",seconds:12)
        resume.tap()
        if !pad.waitForExistence(timeout:2), app.keyboards.firstMatch.exists && keyboard.isHittable {
            // Simulator and iPadOS can report both keyboard types as present.
            keyboard.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout:5))
        }
        guard pad.waitForExistence(timeout:6) else { return XCTFail("Missing portrait trackpad") }
        try await Task.sleep(for:.milliseconds(400))
        try capture("controls")
        pad.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5)).tap()
        try await waitFor("pad-clicked",seconds:12)
        // A relative swipe to the right, followed by an explicit left click.
        let start = pad.coordinate(withNormalizedOffset:CGVector(dx:0.42,dy:0.5))
        let finish = pad.coordinate(withNormalizedOffset:CGVector(dx:0.62,dy:0.5))
        start.press(forDuration:0.03,thenDragTo:finish,withVelocity:.slow,thenHoldForDuration:0)
        try tap(app.buttons["internet.leftClick"].firstMatch)
        try await waitFor("pad-moved",seconds:12)
        try capture("trackpad")
        try tap(app.buttons["internet.rightClick"].firstMatch)
        try await waitFor("right-clicked",seconds:12)
        try tap(tools)
        try tap(app.buttons["常用按键"].firstMatch)
        try tap(app.buttons["Esc"].firstMatch)
        try tap(pointer)
        try tap(pointer)
        let fitted = screen.frame
        try tap(zoom)
        XCTAssertTrue(pad.waitForNonExistence(timeout:5))
        try await Task.sleep(for:.milliseconds(600))
        let enlarged = screen.frame
        XCTAssertGreaterThan(enlarged.width,fitted.width * 1.8)
        // Pan without holding long enough for a remote drag. Grow and shrink
        // the tool area while zoomed; the same horizontal point must stay in view.
        let dragFrom = app.coordinate(withNormalizedOffset:CGVector(dx:0.62,dy:0.45))
        let dragTo = app.coordinate(withNormalizedOffset:CGVector(dx:0.45,dy:0.45))
        dragFrom.press(forDuration:0.03,thenDragTo:dragTo,withVelocity:.slow,thenHoldForDuration:0.3)
        try await Task.sleep(for:.milliseconds(350))
        let panned = screen.frame
        XCTAssertLessThan(panned.minX,enlarged.minX - 12)
        let center = (app.frame.midX-panned.minX)/panned.width
        try capture("zoomed")
        try tap(keyBar)
        XCTAssertTrue(left.waitForExistence(timeout:6))
        let resized = screen.frame
        XCTAssertEqual((app.frame.midX-resized.minX)/resized.width,center,accuracy:0.025)
        try tap(app.buttons["按键分区"].firstMatch)
        try tap(app.buttons["功能键"].firstMatch)
        XCTAssertTrue(app.buttons["internet.key.F1"].firstMatch.waitForExistence(timeout:6))
        try capture("functions")
        try tap(keyBar)
        try tapScreen(0.56,0.46)
        try await waitFor("zoom-clicked",seconds:12)
        try tap(zoom)
        XCTAssertTrue(pad.waitForExistence(timeout:5))
        try tap(app.buttons["internet.fullscreen"].firstMatch)
        let restore = app.buttons["internet.restore"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout:6))
        XCTAssertFalse(tools.exists)
        try capture("fullscreen")
        try tap(restore)
        try tap(tools)
        try tap(app.buttons["连接信息"].firstMatch)
        let done = app.buttons["完成"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout:6))
        try capture("connection")
        try tap(done)
        XCTAssertTrue(pad.waitForExistence(timeout:6))
        try tapScreen(0.50,0.40)
        if keyboard.exists && keyboard.isHittable { keyboard.tap() }
        try await Task.sleep(for: .milliseconds(500))
        app.typeText("remote ready 13")
        if !left.exists { try tap(keyBar) }
        try tap(left)
        app.typeText("2")
        try await Task.sleep(for: .milliseconds(800))
        try capture("keys")
        let save = app.buttons["internet.key.⌘S"].firstMatch
        if save.isHittable { save.tap() }
        else {
            try tap(tools)
            try tap(app.buttons["常用按键"].firstMatch)
            try tap(app.buttons["保存 ⌘S"].firstMatch)
        }
        // Do not wait for the save response before dismissing the keyboard.
        if app.keyboards.firstMatch.exists {
            try tap(keyboard)
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout:5))
        }
        if left.exists { try tap(keyBar) }
        XCTAssertTrue(pad.waitForExistence(timeout:6))
        try await waitFor("saved", seconds: 15)
        try capture("desktop")
        let rotate = app.buttons["internet.rotate"].firstMatch
        let phone = UIDevice.current.userInterfaceIdiom == .phone
        if phone { try tap(rotate) }
        else { XCUIDevice.shared.orientation = .landscapeLeft }
        defer { if !phone { XCUIDevice.shared.orientation = .portrait } }
        for _ in 0..<20 where self.app.frame.width <= self.app.frame.height {
            try await Task.sleep(for: .milliseconds(250))
        }
        guard app.frame.width > app.frame.height else { return XCTFail("Landscape request failed") }
        try await Task.sleep(for: .seconds(1))
        // Use the whole screen since XCTest can retain a stale portrait crop after rotation.
        guard app.state == .runningForeground, rotate.isHittable else { return XCTFail("No active landscape controls") }
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: root.appendingPathComponent("landscape.png"), options: .atomic)
        try tapScreen(0.64,0.5)
        try await waitFor("rotated-click", seconds: 12)
        if phone { try tap(rotate) }
        else { XCUIDevice.shared.orientation = .portrait }
        for _ in 0..<20 where self.app.frame.width > self.app.frame.height {
            try await Task.sleep(for: .milliseconds(250))
        }
        guard app.frame.width < app.frame.height else { return XCTFail("Portrait request failed") }
        // Do not dismiss the controller inside the return rotation transaction.
        try await Task.sleep(for: .seconds(1))
        try tap(app.buttons["断开"].firstMatch)
        let account = app.buttons["internet.account"].firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: 8))
        try signal("stop-record")
        try tap(app.buttons["internet.shelf.recent"].firstMatch)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format:"label CONTAINS %@", "Lab-Desktop")).firstMatch.waitForExistence(timeout:6))
        XCTAssertFalse(other.exists)
        try capture("recent")
        try tap(account)
        try tap(app.buttons["internet.manage"].firstMatch)
        let change = app.buttons["修改密码"].firstMatch
        XCTAssertTrue(change.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["退出其他设备"].firstMatch.exists)
        XCTAssertFalse(app.switches["直接点按远程画面"].firstMatch.exists)
        XCTAssertFalse(app.buttons["远程控制"].firstMatch.exists)
        try capture("account")
        change.tap()
        XCTAssertTrue(app.secureTextFields["当前密码"].firstMatch.waitForExistence(timeout: 6))
        try tap(app.buttons["取消"].firstMatch)
        try tap(app.buttons["管理 Lab-Viewer"].firstMatch)
        try tap(app.buttons["移除"].firstMatch)
        try tap(app.buttons["移除 Lab-Viewer"].firstMatch)
        XCTAssertTrue(app.buttons["管理 Lab-Viewer"].firstMatch.waitForNonExistence(timeout: 12))
        XCTAssertTrue(app.buttons["管理 Lab-Desktop"].firstMatch.exists)
        let signOut = app.buttons["退出登录并移除本机"].firstMatch
        if !signOut.isHittable { app.swipeUp() }
        try tap(signOut)
        try tap(app.buttons["退出登录"].firstMatch)
        XCTAssertTrue(name.waitForExistence(timeout: 12))
    }

    func testAccountPreset() async throws {
        try XCTSkipUnless(Bundle(for: LibraryUITests.self).bundleIdentifier?.hasPrefix("dev.pokyu.presetcheck.") == true)
        continueAfterFailure = false
        app.launch()
        let panel = app.buttons["account.devices"].firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 12))
        panel.tap()
        let edit = app.buttons["account.editServer"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 6))
        let address = app.textFields["账号服务地址"].firstMatch
        XCTAssertFalse(address.exists)
        edit.tap()
        XCTAssertTrue(address.waitForExistence(timeout: 4))
        XCTAssertEqual(address.value as? String, "https://sosoremote.tmuly.com")
        let password = app.secureTextFields.firstMatch
        let empty = password.value as? String
        password.tap()
        password.typeText("PresetTest123")
        XCTAssertNotEqual(password.value as? String, empty)
        address.tap()
        address.typeText("x")
        XCTAssertEqual(password.value as? String, empty)
        let reset = app.buttons["account.usePreset"].firstMatch
        if !reset.isHittable { app.swipeUp() }
        reset.tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 4))
        XCTAssertFalse(address.exists)
        let local = app.buttons["account.useLocal"].firstMatch
        XCTAssertTrue(local.waitForExistence(timeout: 4))
        local.tap()
        XCTAssertTrue(address.waitForExistence(timeout: 4))
        XCTAssertEqual(address.value as? String, "http://127.0.0.1:8787")
        let check = app.buttons["检查账号服务"].firstMatch
        if !check.isHittable { app.swipeUp() }
        check.tap()
        XCTAssertTrue(app.staticTexts["开放注册 · 服务端未开启中继"].firstMatch.waitForExistence(timeout: 6))
        let phone = UIDevice.current.userInterfaceIdiom == .phone
        if phone {
            _ = try await directoryRequest("register", ["email": "preset@example.org", "password": "TemporaryTest123",
                                                        "platform": "mac", "name": "PresetStudio"])
        }
        let email = app.textFields["用户名"].firstMatch
        email.tap()
        email.typeText("preset@example.org")
        password.tap()
        password.typeText("TemporaryTest123")
        let submit = app.buttons["登录"].firstMatch
        if !submit.isHittable { app.swipeUp() }
        submit.tap()
        XCTAssertTrue(deviceLabel(phone ? "iPhone" : "iPad").waitForExistence(timeout: 8))
        let recovering = app.descendants(matching: .any)["account.recovering"].firstMatch
        XCTAssertTrue(recovering.waitForExistence(timeout: 5))
        XCTAssertTrue(recovering.waitForNonExistence(timeout: 6))
        if !phone { XCTAssertTrue(deviceLabel("iPhone").waitForExistence(timeout: 6)) }
    }

    func testAccountDirectory() async throws {
        try XCTSkipUnless(Bundle(for: LibraryUITests.self).bundleIdentifier?.hasPrefix("dev.pokyu.accountcheck.") == true)
        continueAfterFailure = false
        let phone = UIDevice.current.userInterfaceIdiom == .phone
        let local = deviceLabel(phone ? "iPhone" : "iPad")
        let image = try XCTUnwrap(DemoDesktop.image(width: 800, height: 600))
        let server = RFBTestServer(image: image)
        let port = try await server.start()
        defer { server.stop() }
        app.launchEnvironment["OPENSCREENS_ACCOUNT_FIXTURE"] = String(port)
        func panel() {
            app.launch()
            let button = app.buttons["account.devices"].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 12))
            button.tap()
        }
        panel()
        let email = app.textFields["用户名"].firstMatch
        XCTAssertTrue(email.waitForExistence(timeout: 6))
        app.buttons["检查账号服务"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["账号服务可用"].firstMatch.waitForExistence(timeout: 6))
        if phone { app.buttons["创建账号"].firstMatch.tap() }
        email.tap()
        email.typeText("ui@example.org")
        let password = app.secureTextFields.firstMatch
        password.tap()
        password.typeText("TemporaryTest123")
        XCTAssertFalse(app.textFields["本机名称"].firstMatch.exists)
        let submit = app.buttons[phone ? "注册账号" : "登录"].firstMatch
        if !submit.isHittable { app.swipeUp() }
        submit.tap()
        XCTAssertTrue(local.waitForExistence(timeout: 8))
        app.terminate()
        panel()
        XCTAssertTrue(local.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["仅控制端"].firstMatch.waitForExistence(timeout: 5))
        let host = try await directoryRequest("login", ["email": "ui@example.org", "password": "TemporaryTest123",
                                                      "platform": "mac", "name": "TestStudio"])
        let token = try XCTUnwrap(host["token"] as? String)
        let id = try XCTUnwrap(host["deviceID"] as? String)
        XCTAssertTrue(app.staticTexts["未开启发现"].firstMatch.waitForExistence(timeout: 9))
        _ = try await directoryRequest("heartbeat", ["canHost": true, "hostname": "account-fixture.local", "responds": true], token: token)
        // No refresh tap: the open panel must notice a new publication.
        XCTAssertTrue(app.staticTexts["TestStudio"].firstMatch.waitForExistence(timeout: 9))
        XCTAssertTrue(app.staticTexts["已开启发现"].firstMatch.waitForExistence(timeout: 9))
        let panelConnect = app.buttons["连接"].firstMatch
        XCTAssertTrue(panelConnect.waitForExistence(timeout: 5))
        panelConnect.tap()
        let cancelLookup = app.buttons["account.cancelLookup"].firstMatch
        XCTAssertTrue(cancelLookup.waitForExistence(timeout: 4))
        cancelLookup.tap()
        XCTAssertTrue(cancelLookup.waitForNonExistence(timeout: 3))
        XCTAssertFalse(server.events.contains(.connected))
        app.buttons["完成"].firstMatch.tap()
        let connect = app.buttons["account.connect." + id.uppercased()].firstMatch
        XCTAssertTrue(connect.waitForExistence(timeout: 6))
        XCTAssertTrue(connect.label.contains("TestStudio"))
        XCTAssertTrue(connect.label.contains("局域网"))
        _ = try await directoryRequest("heartbeat", ["canHost": true, "hostname": "studio.example.ts.net", "responds": true], token: token)
        let privateCard = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Tailscale")).firstMatch
        XCTAssertTrue(privateCard.waitForExistence(timeout: 8))
        XCTAssertTrue(connect.label.contains("Tailscale"))
        // The library must notice both withdrawal and republication without opening the panel.
        _ = try await directoryRequest("heartbeat", ["canHost": false], token: token)
        XCTAssertTrue(connect.waitForNonExistence(timeout: 8))
        _ = try await directoryRequest("heartbeat", ["canHost": true, "hostname": "account-fixture.local", "responds": true], token: token)
        XCTAssertTrue(connect.waitForExistence(timeout: 8))
        connect.press(forDuration: 0.8)
        let pictureMenu = app.buttons["下次连接画质"].firstMatch
        XCTAssertTrue(pictureMenu.waitForExistence(timeout: 5))
        pictureMenu.tap()
        let economical = app.buttons["省流量 · 目标 30 fps"].firstMatch
        XCTAssertTrue(economical.waitForExistence(timeout: 5))
        economical.tap()
        XCTAssertTrue(economical.waitForNonExistence(timeout: 5))
        func listen() -> Task<Void, Error> {
            Task { @MainActor in
                let offer = try await self.directoryRequest("tickets/inbox", nil, token: token)
                let ticket = try XCTUnwrap(offer["ticket"] as? String)
                XCTAssertFalse(server.events.contains(.connected))
                let accepted = try await self.directoryRequest("tickets/redeem", ["ticket": ticket], token: token)
                XCTAssertEqual(accepted["hostID"] as? String, id)
            }
        }
        connect.tap()
        let retry = app.buttons["account.retryLookup"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["账号服务暂时未响应，请稍后重试。"].firstMatch.exists)
        XCTAssertFalse(server.events.contains(.connected))
        let listener = listen()
        retry.tap()
        try await listener.value
        let connected = await server.waitForEvents(timeout: .seconds(12)) { $0.contains(.connected) }
        guard connected else { return XCTFail("No RFB connection from account shortcut") }
        let canvas = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Screen of")).firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 6))
        server.clearEvents()
        let handle = app.buttons["Show Controls"].firstMatch
        if handle.waitForExistence(timeout: 1), handle.isHittable { handle.tap() }
        app.buttons["More"].firstMatch.tap()
        let reconnect = app.buttons["Reconnect"].firstMatch
        XCTAssertTrue(reconnect.waitForExistence(timeout: 5))
        let second = listen()
        reconnect.tap()
        // A tap during the menu entrance animation can leave the menu open.
        if !reconnect.waitForNonExistence(timeout: 1), reconnect.isHittable {
            reconnect.tap()
        }
        XCTAssertTrue(reconnect.waitForNonExistence(timeout: 3))
        try await second.value
        let reconnected = await server.waitForEvents(timeout: .seconds(15)) { $0.contains(.connected) }
        guard reconnected else { return XCTFail("Missing authorized reconnect") }
        XCTAssertTrue(canvas.waitForExistence(timeout: 6))
        try await Task.sleep(for: .seconds(1))
        // Lose the socket without a host logout. Recovery must obtain a fresh
        // ticket before opening another RFB connection, without a menu tap.
        server.clearEvents()
        let lostAt = ContinuousClock.now
        server.endSessions(announced: false)
        let lost = await server.waitForEvents(timeout: .seconds(3)) { $0.contains(.disconnected) }
        XCTAssertTrue(lost)
        // Change the framebuffer while disconnected so a stale canvas fails.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 800, height: 600)
        let updated = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            UIColor(red: 0.1, green: 0.85, blue: 0.35, alpha: 1).setFill()
            renderer.fill(CGRect(origin: .zero, size: size))
        }
        server.setImage(try XCTUnwrap(updated.cgImage))
        let recovery = listen()
        try await recovery.value
        let restored = await server.waitForEvents(timeout: .seconds(15)) { $0.contains(.authenticated) }
        XCTAssertTrue(restored, "Missing automatic recovery")
        print("Authorized transport recovery:", lostAt.duration(to: .now))
        XCTAssertEqual(server.events.filter { $0 == .connected }.count, 1)
        server.clearEvents()
        XCTAssertTrue(canvas.waitForExistence(timeout: 6))
        try await Task.sleep(for: .seconds(1))
        let pixels = try XCTUnwrap(canvas.screenshot().image.cgImage.flatMap(SessionUITests.Pixels.init))
        let color = try XCTUnwrap(pixels.colour(x: pixels.width * 2 / 5, y: pixels.height / 2, reach: 4))
        XCTAssertEqual(color.red, 0.1, accuracy: 0.1)
        XCTAssertEqual(color.green, 0.85, accuracy: 0.1)
        XCTAssertEqual(color.blue, 0.35, accuracy: 0.1)
        // An off-centre tap distinguishes direct touch from a trackpad click.
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).tap()
        let tapped = await server.waitForEvents(timeout: .seconds(4)) { events in
            events.contains {
                if case .pointer(let x, let y, 1) = $0 {
                    return (170...285).contains(x) && (210...390).contains(y)
                }
                return false
            }
        }
        XCTAssertTrue(tapped)
        // Type directly on the focused remote canvas. Check each edit before
        // the next action, without Return or an intermediate text field.
        XCTAssertFalse(app.textFields.firstMatch.exists)
        app.typeText("lin")
        let typed = await server.waitForEvents(timeout: .seconds(5)) {
            $0.contains(.key(keysym: 0x6e, isDown: false))
        }
        XCTAssertTrue(typed)
        app.typeText(XCUIKeyboardKey.delete.rawValue)
        let erased = await server.waitForEvents(timeout: .seconds(5)) {
            $0.contains(.key(keysym: 0xff08, isDown: false))
        }
        XCTAssertTrue(erased, "Events after delete: \(server.events)")
        app.typeText("u")
        let corrected = await server.waitForEvents(timeout: .seconds(5)) {
            $0.contains(.key(keysym: 0x75, isDown: false))
        }
        XCTAssertTrue(corrected)
        let strokes = server.events.compactMap { event -> String? in
            guard case .key(let code, let down) = event, !(0xffe1...0xffee).contains(code) else { return nil }
            return (down ? "+" : "-") + String(code, radix: 16)
        }
        XCTAssertEqual(strokes, ["+6c", "-6c", "+69", "-69", "+6e", "-6e", "+ff08", "-ff08", "+75", "-75"])
        XCTAssertFalse(server.events.contains(.disconnected))
        let revokedAt = ContinuousClock.now
        _ = try await directoryRequest("devices/" + id, nil, token: token)
        let closed = await server.waitForEvents(timeout: .seconds(3)) { $0.contains(.disconnected) }
        print("Desktop disconnect after removal request started:", revokedAt.duration(to: .now))
        XCTAssertTrue(closed)
        let account = app.buttons["account.devices"].firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: 6))
        XCTAssertTrue(connect.waitForNonExistence(timeout: 18))
        XCTAssertFalse(server.events.contains(.connected), "Reconnected after device removal")
        if !phone {
            account.tap()
            XCTAssertTrue(deviceLabel("iPhone").waitForExistence(timeout: 5))
            let phoneName = deviceLabel("iPhone").label
            app.buttons["管理 \(phoneName)"].firstMatch.tap()
            app.buttons["重命名"].firstMatch.tap()
            let field = app.textFields["account.rename"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
            field.typeText("Office")
            XCTAssertEqual(field.value as? String, "\(phoneName)Office")
            app.buttons["保存"].firstMatch.tap()
            let renamed = app.staticTexts["\(phoneName)Office"].firstMatch
            XCTAssertTrue(renamed.waitForExistence(timeout: 6))
            app.buttons["管理 \(phoneName)Office"].firstMatch.tap()
            app.buttons["移除"].firstMatch.tap()
            app.buttons["移除 \(phoneName)Office"].firstMatch.tap()
            XCTAssertTrue(renamed.waitForNonExistence(timeout: 6))
            for label in ["SecondPhone", "SecondMac"] {
                _ = try await directoryRequest("login", ["email": "ui@example.org", "password": "TemporaryTest123",
                    "platform": label == "SecondMac" ? "mac" : "iPhone", "name": label])
            }
            let second = app.staticTexts["SecondMac"].firstMatch
            XCTAssertTrue(second.waitForExistence(timeout: 10))
            let revoke = app.buttons["退出其他设备"].firstMatch
            // The compact iPad sheet loads the last form rows only after scrolling.
            if !revoke.waitForExistence(timeout: 2) || !revoke.isHittable {
                app.swipeUp()
            }
            XCTAssertTrue(revoke.waitForExistence(timeout: 6))
            revoke.tap()
            app.buttons["确认退出其他设备"].firstMatch.tap()
            XCTAssertTrue(second.waitForNonExistence(timeout: 6))
            XCTAssertFalse(app.staticTexts["SecondPhone"].firstMatch.exists)
            XCTAssertTrue(local.exists)
            app.buttons["退出登录并移除本机"].firstMatch.tap()
            XCTAssertTrue(email.waitForExistence(timeout: 6))
        }
    }
}
#endif

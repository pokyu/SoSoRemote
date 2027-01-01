#if os(macOS)
import AppKit
import OpenScreensCore
import Testing
@testable import OpenScreensUI

/// The Internet viewer is a different view from the VNC/RDP canvas. Keep
/// these tests off screen and never post events to the user's applications.
@Suite(.serialized)
struct DesktopTextInputTests {
    private final class TestWindow: NSWindow {
        var focused = true
        override var isKeyWindow: Bool { focused }
    }

    private struct Session {
        let window: TestWindow
        let canvas: NativeDesktopCanvas
        let client: any NSTextInputClient
        let implicit = NSRange(location: NSNotFound, length: 0)

        init(ready: Bool = true) throws {
            _ = NSApplication.shared
            let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 400),
                                    styleMask: .titled, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            let canvas = NativeDesktopCanvas(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
            window.contentView = canvas
            if ready { canvas.inputs.activate() }
            try #require(window.makeFirstResponder(canvas))
            self.window = window
            self.canvas = canvas
            let view: NSView = canvas
            client = try #require(view as? any NSTextInputClient)
            #expect(view.inputContext != nil)
        }

        func mark(_ text: String) {
            client.setMarkedText(NSAttributedString(string: text),
                                 selectedRange: NSRange(location: text.utf16.count, length: 0),
                                 replacementRange: implicit)
        }

        func event(_ kind: NSEvent.EventType, _ code: UInt16, _ string: String,
                   _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: string, charactersIgnoringModifiers: string, isARepeat: false, keyCode: code))
        }

        func finish() async throws -> [DesktopInput] {
            canvas.inputs.finish()
            defer { window.close() }
            var events = [DesktopInput]()
            for await item in canvas.inputs.stream {
                guard let input = canvas.inputs.next(item) else { continue }
                let data = try JSONEncoder().encode(input)
                let received = try JSONDecoder().decode(DesktopInput.self, from: data)
                events.append(received)
            }
            return events
        }
    }

    @Test func onlyChosenWordsReachTheRemoteMac() async throws {
        let s = try Session()
        s.mark("ni")
        s.mark("ni hao")
        #expect(s.client.hasMarkedText())
        #expect(s.client.markedRange() == NSRange(location: 0, length: 6))
        #expect(s.client.selectedRange() == NSRange(location: 6, length: 0))
        #expect(s.client.attributedSubstring(forProposedRange: NSRange(location: 3, length: 3),
                                             actualRange: nil)?.string == "hao")
        s.client.insertText(NSAttributedString(string: "你好"), replacementRange: s.client.markedRange())
        s.canvas.keyUp(with: try s.event(.keyUp, 49, " "))
        s.client.unmarkText()
        #expect(!s.client.hasMarkedText())
        #expect(s.client.markedRange().location == NSNotFound)
        s.client.insertText("，世界👩‍💻", replacementRange: s.implicit)
        let sent = try await s.finish()
        #expect(sent.compactMap(\.characters).joined() == "你好，世界👩‍💻")
        #expect(sent.allSatisfy { $0.kind == .keyDown && $0.code == 255 })
    }

    @Test func unconfirmedCompositionCannotCrossFocusOrViewingBoundaries() async throws {
        let s = try Session(ready: false)
        s.mark("before")
        s.client.insertText("之前", replacementRange: s.implicit)
        #expect(!s.client.hasMarkedText())
        s.canvas.inputs.activate()
        s.mark("first")
        s.canvas.inputs.setViewing(true)
        #expect(!s.client.hasMarkedText())
        s.client.insertText("只读", replacementRange: s.implicit)
        s.canvas.inputs.setViewing(false)
        s.mark("next")
        try #require(s.window.makeFirstResponder(nil))
        #expect(!s.client.hasMarkedText())
        s.client.insertText("失焦", replacementRange: s.implicit)
        try #require(s.window.makeFirstResponder(s.canvas))
        s.client.insertText("恢复", replacementRange: s.implicit)
        s.mark("end")
        s.canvas.inputs.finish()
        #expect(!s.client.hasMarkedText())
        let sent = try await s.finish()
        #expect(sent.compactMap(\.characters).joined() == "恢复")
    }

    @Test func navigationAndShortcutsStayPhysicalWithoutOrphanKeyUps() async throws {
        let s = try Session()
        for (code, text) in [(UInt16(51), "\u{7f}"), (36, "\r"), (48, "\t"), (123, "\u{f702}")] {
            s.canvas.keyDown(with: try s.event(.keyDown, code, text))
            s.canvas.keyUp(with: try s.event(.keyUp, code, text))
        }
        let save = try s.event(.keyDown, 1, "s", .command)
        #expect(s.canvas.performKeyEquivalent(with: save))
        s.canvas.keyUp(with: try s.event(.keyUp, 1, "s", .command))
        let sent = try await s.finish()
        #expect(sent.map(\.code) == [51, 51, 36, 36, 48, 48, 123, 123, 1, 1])
        #expect(sent.suffix(2).allSatisfy { $0.flags & 0x100000 != 0 })
        #expect(sent.filter { $0.kind == .keyDown }.count == 5)
    }

    @Test func aSingleLongPhraseCannotExhaustTheQueue() async throws {
        let s = try Session()
        let phrase = String(repeating: "中", count: 513) + "👨‍👩‍👧‍👦"
        s.client.insertText(phrase, replacementRange: s.implicit)
        s.client.insertText(String(repeating: "过", count: 1025), replacementRange: s.implicit)
        #expect(s.canvas.inputs.canOperate)
        s.client.insertText("继续", replacementRange: s.implicit)
        let sent = try await s.finish()
        #expect(sent.compactMap(\.characters).joined() == phrase + "继续")
        #expect(sent.allSatisfy { $0.code == 255 && ($0.characters?.utf16.count ?? 21) <= 20 })
        #expect(sent.count < 30)
    }

    @Test func aPhraseNeverPressesReturnTabOrOtherControlKeys() async throws {
        let s = try Session()
        for value in ["输入\n", "换\r行", "前\t后", "a\u{1b}", "a\u{7f}"] {
            s.client.insertText(value, replacementRange: s.implicit)
        }
        s.client.insertText("仍可输入", replacementRange: s.implicit)
        let sent = try await s.finish()
        #expect(sent.allSatisfy { $0.kind == .keyDown && $0.code == 255 })
        #expect(sent.compactMap(\.characters).joined() == "仍可输入")
    }

    @Test func anInactiveWindowCannotTypeOrReleaseAKeyFromAnEarlierFocus() async throws {
        let s = try Session()
        s.canvas.keyDown(with: try s.event(.keyDown, 123, "\u{f702}"))
        s.mark("before")
        s.window.focused = false
        s.canvas.emit(.init(.release))
        #expect(!s.client.hasMarkedText())
        s.client.insertText("不应上屏", replacementRange: s.implicit)
        s.canvas.keyDown(with: try s.event(.keyDown, 51, "\u{7f}"))
        s.window.focused = true
        s.canvas.keyUp(with: try s.event(.keyUp, 123, "\u{f702}"))
        s.client.insertText("恢复", replacementRange: s.implicit)
        let sent = try await s.finish()
        #expect(sent.first?.kind == .release)
        #expect(sent.dropFirst().allSatisfy { $0.kind == .keyDown && $0.code == 255 })
        #expect(sent.compactMap(\.characters).joined() == "恢复")
    }

    @Test func theCandidatePanelTracksTheLastClickInsideTheScaledPicture() async throws {
        let s = try Session()
        let context = try #require(CGContext(data:nil, width:800, height:400, bitsPerComponent:8, bytesPerRow:0,
            space:CGColorSpaceCreateDeviceRGB(), bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        s.canvas.displayJPEG(try #require(context.makeImage()))
        func localRect() -> CGRect {
            let screen = s.client.firstRect(forCharacterRange: s.client.selectedRange(), actualRange: nil)
            return s.canvas.convert(s.window.convertFromScreen(screen), from: nil)
        }
        s.canvas.focusText(at: CGPoint(x:0.25, y:0.5))
        s.mark("ni hao")
        #expect(abs(localRect().minX - 160) < 1)
        #expect(abs(localRect().minY - 200) < 1)
        s.canvas.focusText(at: CGPoint(x:1, y:1))
        #expect(!s.client.hasMarkedText())
        s.mark(String(repeating:"pin", count:100))
        #expect(CGRect(x:0, y:40, width:640, height:320).contains(localRect()))
        s.client.unmarkText()
        #expect(try await s.finish().isEmpty)
    }

    // Provide the same callbacks as a local input source without changing
    // the developer's selected keyboard or requiring a particular dictionary.
    private nonisolated final class TestContext: NSTextInputContext {
        override func handleEvent(_ event: NSEvent) -> Bool {
            let implicit = NSRange(location: NSNotFound, length: 0)
            switch event.keyCode {
            case 45, 34:
                let text = event.keyCode == 45 ? "n" : "ni"
                client.setMarkedText(text, selectedRange: NSRange(location: text.count, length: 0),
                                     replacementRange: implicit)
            case 49:
                client.insertText("你", replacementRange: implicit)
                return false  // a callback must suppress the raw fallback too
            case 53:
                client.unmarkText()
            case 123, 51: break
            default: return false
            }
            return true
        }
    }

    private final class TestView: DesktopKeyboardView {
        private lazy var context = TestContext(client: self)
        override var inputContext: NSTextInputContext? { context }
    }

    @Test func compositionGetsKeysBeforeTheHost() async throws {
        let window = TestWindow(contentRect: .init(x: 0, y: 0, width: 600, height: 400),
                                styleMask: .titled, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = TestView(frame: window.contentView!.bounds)
        window.contentView = view
        try #require(window.makeFirstResponder(view))
        view.inputs.activate()
        func press(_ code: UInt16, _ chars: String) throws {
            for kind in [NSEvent.EventType.keyDown, .keyUp] {
                let event = try #require(NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: chars,
                    charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
                if kind == .keyDown { view.keyDown(with: event) } else { view.keyUp(with: event) }
            }
        }
        try press(45, "n")
        try press(34, "i")
        try press(123, "\u{f702}")
        try press(51, "\u{7f}")
        #expect(view.hasMarkedText())
        try press(49, " ")
        #expect(!view.hasMarkedText())
        try press(45, "n")
        try press(53, "\u{1b}")
        #expect(!view.hasMarkedText())
        try press(11, "b")
        view.inputs.finish()
        var sent = [DesktopInput]()
        for await item in view.inputs.stream {
            if let event = view.inputs.next(item) { sent.append(event) }
        }
        #expect(sent.compactMap(\.characters) == ["你"])
        #expect(sent.map(\.code) == [255, 11, 11])
        #expect(sent.map(\.kind) == [.keyDown, .keyDown, .keyUp])
    }
}
#endif

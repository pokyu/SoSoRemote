#if os(macOS)
import AppKit
import QuartzCore
#if !SOSO_DESKTOP_LAB
import OpenScreensCore
#endif

/// The marked range belongs to the local input method. The remote document
/// has no addressable offsets here. Only explicit commits leave this view.
class DesktopKeyboardView: NSView, @MainActor NSTextInputClient {
    private(set) lazy var inputs: DesktopInputQueue = {
        let queue = DesktopInputQueue()
        queue.onInterrupt = { [weak self] in
            self?.forwarded.removeAll()
            self?.discardComposition()
        }
        return queue
    }()
    override var acceptsFirstResponder: Bool { true }
    var textArea: CGRect { bounds }
    private var ready: Bool {
        !discarding && inputs.canOperate && window?.isKeyWindow == true && window?.firstResponder === self
    }
    private var forwarded = Set<UInt16>()
    private var interpreting: NSEvent?
    private var handled = false
    private var discarding = false
    private var marked = ""
    private var selection = NSRange(location: 0, length: 0)
    private var anchor = CGPoint(x: 0.5, y: 0.5)
    private let preedit = CATextLayer()
    private let font = NSFont.systemFont(ofSize: 15)

    func emit(_ input: DesktopInput) { inputs.emit(input) }

    func focusText(at position: CGPoint) {
        guard inputs.canOperate else { return }
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
        discardComposition()
        anchor = position
        inputContext?.invalidateCharacterCoordinates()
    }

    override func resignFirstResponder() -> Bool {
        discardComposition()
        for code in forwarded { emit(.init(.keyUp, code: Int(code))) }
        forwarded.removeAll()
        return super.resignFirstResponder()
    }

    func discardComposition() {
        guard !discarding else { return }
        discarding = true
        defer { discarding = false }
        unmarkText()
        inputContext?.discardMarkedText()
    }

    override func keyDown(with event: NSEvent) {
        guard ready else { return }
        let flags = event.modifierFlags
        if !flags.intersection([.control, .command]).isEmpty {
            discardComposition()
            forward(event)
            return
        }
        // Once composing, even digits, Space, Return, Backspace, arrows and
        // Escape belong to the candidate window until the IME is finished.
        let composing = hasMarkedText()
        if !composing && (flags.contains(.function) || [36, 48, 51, 53, 76, 117].contains(event.keyCode)) {
            forward(event)
            return
        }
        interpreting = event
        handled = false
        defer { interpreting = nil }
        let consumed = inputContext?.handleEvent(event) == true
        if !consumed && !handled && !composing { forward(event) }
    }

    private func forward(_ event: NSEvent) {
        let flags = UInt64(event.modifierFlags.rawValue)
        if event.modifierFlags.contains(.command) {
            for key in DesktopInput.tap(Int(event.keyCode), flags: flags) { emit(key) }
        } else {
            forwarded.insert(event.keyCode)
            emit(.init(.keyDown, code: Int(event.keyCode), flags: flags))
        }
    }

    override func keyUp(with event: NSEvent) {
        guard forwarded.remove(event.keyCode) != nil else { return }
        emit(.init(.keyUp, code: Int(event.keyCode), flags: UInt64(event.modifierFlags.rawValue)))
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard ready, event.modifierFlags.contains(.command),
              ![12, 13, 46, 4].contains(event.keyCode) else { return false }
        discardComposition()
        forward(event)
        return true
    }

    override func doCommand(by selector: Selector) {
        if hasMarkedText() {
            if selector == #selector(cancelOperation(_:)) { discardComposition() }
        } else if ready, !handled, let event = interpreting {
            forward(event)
        }
        handled = true
    }

    private func plain(_ value: Any) -> String? {
        (value as? NSAttributedString)?.string ?? value as? String
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        guard ready, let value = plain(string) else { return }
        // A normal ASCII keystroke keeps its original down/up semantics.
        // This also allows using the host's IME when the viewer is in ABC.
        let direct = !handled && !hasMarkedText() && value.utf8.count == 1 &&
            value.utf8.first.map { (32...126).contains($0) } == true
        handled = true
        unmarkText()
        if direct, let event = interpreting, event.characters == value, !event.modifierFlags.contains(.capsLock) {
            forward(event)
            return
        }
        guard !value.isEmpty else { return }
        // A text service can insert a whole phrase in one callback. Validate
        // it before queuing anything. Newlines and tabs must never become
        // command keys, and a long phrase must not overrun the input queue.
        guard let packets = try? DesktopText.packets(value) else {
            if window?.isVisible == true { NSSound.beep() }
            return
        }
        for packet in packets { emit(packet) }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard ready, let value = plain(string) else { return }
        handled = true
        if value.isEmpty { unmarkText(); return }
        marked = value
        let length = value.utf16.count
        let start = min(selectedRange.location, length)
        selection = NSRange(location: start, length: min(selectedRange.length, length - start))
        updatePreedit()
    }

    func unmarkText() {
        marked = ""
        selection = NSRange(location: 0, length: 0)
        preedit.string = nil
        preedit.removeFromSuperlayer()
    }
    func hasMarkedText() -> Bool { !marked.isEmpty }
    func markedRange() -> NSRange {
        NSRange(location: hasMarkedText() ? 0 : NSNotFound, length: marked.utf16.count)
    }
    func selectedRange() -> NSRange { selection }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        let length = marked.utf16.count
        guard range.location < length else { return nil }
        let safe = NSRange(location: range.location, length: min(range.length, length - range.location))
        actualRange?.pointee = safe
        return NSAttributedString(string: (marked as NSString).substring(with: safe))
    }

    // Position the system candidate panel by the last click, independent of
    // letterboxing and window size. Never read text or cursor data from the host.
    private var compositionRect: CGRect {
        let area = textArea
        let width = min(area.width, max(2, ceil((marked as NSString).size(withAttributes: [.font: font]).width) + 6))
        let height = min(21, area.height)
        return CGRect(x: min(area.maxX - width, area.minX + anchor.x * area.width),
                      y: min(area.maxY - height, area.minY + anchor.y * area.height),
                      width: width, height: height)
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let window else { return .zero }
        actualRange?.pointee = hasMarkedText() ? markedRange() : selection
        return window.convertToScreen(convert(compositionRect, to: nil))
    }

    func characterIndex(for point: NSPoint) -> Int { selection.location }

    private func updatePreedit() {
        guard hasMarkedText() else { return }
        wantsLayer = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        preedit.contentsScale = window?.backingScaleFactor ?? 1
        preedit.zPosition = 1
        preedit.backgroundColor = NSColor.textBackgroundColor.cgColor
        preedit.cornerRadius = 3
        preedit.truncationMode = .start
        preedit.alignmentMode = .center
        preedit.string = NSAttributedString(string: marked, attributes: [
            .font: font, .foregroundColor: NSColor.textColor, .underlineStyle: NSUnderlineStyle.single.rawValue
        ])
        preedit.frame = compositionRect
        if preedit.superlayer == nil { layer?.addSublayer(preedit) }
    }

    override func layout() {
        super.layout()
        guard hasMarkedText() else { return }
        updatePreedit()
        inputContext?.invalidateCharacterCoordinates()
    }
}
#endif

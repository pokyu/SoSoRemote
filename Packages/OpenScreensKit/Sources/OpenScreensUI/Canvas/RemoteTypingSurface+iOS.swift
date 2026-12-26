#if os(iOS)
import UIKit

private final class CompositionPosition: UITextPosition {
    let index: Int
    init(_ index: Int) { self.index = index }
}

private final class CompositionRange: UITextRange {
    let span: NSRange
    init(_ span: NSRange) { self.span = span }
    override var start: UITextPosition { CompositionPosition(span.location) }
    override var end: UITextPosition { CompositionPosition(NSMaxRange(span)) }
    override var isEmpty: Bool { span.length == 0 }
}

/// UIKit's document is only the uncommitted IME composition. Neither a text
/// field nor a copy of the remote document is needed on the controller.
public class RemoteTypingSurface: UIView, UITextInput {
    var commit: (String) -> Void = { _ in }
    var remoteDelete: () -> Void = {}
    private var marked = ""
    private var selection = NSRange(location: 0, length: 0)
    private var length: Int { marked.utf16.count }
    public weak var inputDelegate: UITextInputDelegate?
    public lazy var tokenizer: UITextInputTokenizer = UITextInputStringTokenizer(textInput: self)
    public var markedTextStyle: [NSAttributedString.Key: Any]?
    public var autocorrectionType: UITextAutocorrectionType = .no
    public var autocapitalizationType: UITextAutocapitalizationType = .none
    public var spellCheckingType: UITextSpellCheckingType = .no
    public var smartQuotesType: UITextSmartQuotesType = .no
    public var smartDashesType: UITextSmartDashesType = .no
    public var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    public var keyboardAppearance: UIKeyboardAppearance = .dark
    public var hasText: Bool { true }

    public func insertText(_ text: String) {
        discardComposition()
        if !text.isEmpty { commit(text) }
    }

    public func deleteBackward() {
        guard !marked.isEmpty else { remoteDelete(); return }
        var deleted = selection
        if deleted.length == 0 {
            guard deleted.location > 0 else { return }
            deleted = (marked as NSString).rangeOfComposedCharacterSequence(at: deleted.location - 1)
        }
        marked = (marked as NSString).replacingCharacters(in: deleted, with: "")
        selection = NSRange(location: deleted.location, length: 0)
    }

    func discardComposition() {
        marked = ""
        selection = NSRange(location: 0, length: 0)
    }

    public override func resignFirstResponder() -> Bool {
        discardComposition()
        return super.resignFirstResponder()
    }

    public func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        marked = markedText ?? ""
        selection = clamped(selectedRange)
    }

    public func unmarkText() { insertText(marked) }

    private func clamped(_ span: NSRange) -> NSRange {
        let start = min(max(0, span.location), length)
        return NSRange(location: start, length: min(max(0, span.length), length - start))
    }

    private func index(_ position: UITextPosition) -> Int {
        min(max(0, (position as? CompositionPosition)?.index ?? length), length)
    }

    public var selectedTextRange: UITextRange? {
        get { CompositionRange(selection) }
        set { if let value = newValue as? CompositionRange { selection = clamped(value.span) } }
    }

    public var markedTextRange: UITextRange? {
        marked.isEmpty ? nil : CompositionRange(NSRange(location: 0, length: length))
    }

    public func text(in range: UITextRange) -> String? {
        guard let range = range as? CompositionRange else { return nil }
        return (marked as NSString).substring(with: clamped(range.span))
    }

    public func replace(_ range: UITextRange, withText text: String) {
        guard let range = range as? CompositionRange else { return }
        let span = clamped(range.span)
        if marked.isEmpty || span.length == length {
            insertText(text)
        } else {
            marked = (marked as NSString).replacingCharacters(in: span, with: text)
            selection = NSRange(location: span.location + text.utf16.count, length: 0)
        }
    }

    public var beginningOfDocument: UITextPosition { CompositionPosition(0) }
    public var endOfDocument: UITextPosition { CompositionPosition(length) }
    public func textRange(from: UITextPosition, to: UITextPosition) -> UITextRange? {
        let a = index(from), b = index(to)
        return CompositionRange(NSRange(location: min(a, b), length: abs(a - b)))
    }
    public func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
        let i = index(position)
        guard offset >= -i, offset <= length - i else { return nil }
        return CompositionPosition(i + offset)
    }
    public func position(from start: UITextPosition, in direction: UITextLayoutDirection, offset: Int) -> UITextPosition? {
        guard offset != Int.min else { return nil }
        return position(from: start, offset: direction == .left || direction == .up ? -offset : offset)
    }
    public func compare(_ a: UITextPosition, to b: UITextPosition) -> ComparisonResult {
        let amount = offset(from: a, to: b)
        return amount == 0 ? .orderedSame : amount > 0 ? .orderedAscending : .orderedDescending
    }
    public func offset(from: UITextPosition, to: UITextPosition) -> Int { index(to) - index(from) }
    public func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? {
        direction == .left || direction == .up ? range.start : range.end
    }
    public func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection) -> UITextRange? {
        let i = index(position) - (direction == .left || direction == .up ? 1 : 0)
        guard i >= 0, i < length else { return nil }
        return CompositionRange((marked as NSString).rangeOfComposedCharacterSequence(at: i))
    }
    public func baseWritingDirection(for position: UITextPosition, in direction: UITextStorageDirection) -> NSWritingDirection { .natural }
    public func setBaseWritingDirection(_ direction: NSWritingDirection, for range: UITextRange) {}
    public func firstRect(for range: UITextRange) -> CGRect { caretRect(for: range.start) }
    public func caretRect(for position: UITextPosition) -> CGRect { CGRect(x: bounds.midX, y: bounds.midY, width: 1, height: 20) }
    public func selectionRects(for range: UITextRange) -> [UITextSelectionRect] { [] }
    public func closestPosition(to point: CGPoint) -> UITextPosition? { selectedTextRange?.end }
    public func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? { range.end }
    public func characterRange(at point: CGPoint) -> UITextRange? { markedTextRange }
}
#endif

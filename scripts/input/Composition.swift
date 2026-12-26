import UIKit

@main struct Composition {
    @MainActor static func main() {
        let view = RemoteTypingSurface(frame: .zero)
        let input: any UITextInput = view
        var keys: [UInt32] = []
        view.commit = { keys.append(contentsOf: Keysym.keysyms(for: $0)) }
        view.remoteDelete = { keys.append(Keysym.backspace) }
        func mark(_ text: String) {
            input.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0))
        }
        mark("n")
        mark("nix")
        input.deleteBackward()
        precondition(input.text(in: input.markedTextRange!) == "ni" && keys.isEmpty)
        input.insertText("你")
        input.unmarkText()
        precondition(keys == [0x01004f60] && input.markedTextRange == nil)
        mark("hao")
        mark("好")
        input.unmarkText()
        input.unmarkText()
        input.insertText("！")
        precondition(keys == [0x01004f60, 0x0100597d, 0x0100ff01])
        keys.removeAll()
        mark("zhong")
        input.replace(input.markedTextRange!, withText: "中文")
        precondition(keys == [0x01004e2d, 0x01006587])
        keys.removeAll()
        mark("a👨‍👩‍👧‍👧")
        input.deleteBackward()
        precondition(input.text(in: input.markedTextRange!) == "a")
        input.deleteBackward()
        precondition(keys.isEmpty && input.markedTextRange == nil)
        input.deleteBackward()
        precondition(keys == [0xff08])
        mark("abc")
        let middle = input.position(from: input.beginningOfDocument, offset: 1)!
        let next = input.position(from: middle, offset: 1)!
        input.selectedTextRange = input.textRange(from: middle, to: next)
        input.deleteBackward()
        precondition(input.text(in: input.markedTextRange!) == "ac")
        precondition(input.offset(from: input.beginningOfDocument, to: input.selectedTextRange!.start) == 1)
        input.replace(input.selectedTextRange!, withText: "b")
        precondition(input.text(in: input.markedTextRange!) == "abc")
        precondition(input.position(from: input.endOfDocument, offset: 1) == nil)
        precondition(input.position(from: middle, offset: Int.max) == nil)
        mark("cancel")
        input.setMarkedText(nil, selectedRange: NSRange(location: NSNotFound, length: 0))
        input.unmarkText()
        mark("discard")
        view.discardComposition()
        input.unmarkText()
        input.insertText("lin")
        input.deleteBackward()
        input.insertText("u")
        precondition(keys == [0xff08, 108, 105, 110, 0xff08, 117])
        precondition(view.subviews.isEmpty)
        print("Composition, cancellation, Unicode keysyms and direct edits passed")
    }
}

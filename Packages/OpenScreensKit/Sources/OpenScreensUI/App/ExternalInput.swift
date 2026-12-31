#if os(iOS)
import UIKit
import UIKit.UIGestureRecognizerSubclass
import OpenScreensCore

// Translate USB HID usages only for non-text keys and shortcuts. UIKit
// retains printable keys and marked text, including IME candidate selection.
final class RemoteKeyboard: UITextView {
    var emit: ((DesktopInput)->Void)?
    // Local clipboard import is an explicit, bounded PasteButton action.
    // The invisible IME editor must not also paste through the system editing menu.
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)) { return false }
        return super.canPerformAction(action,withSender:sender)
    }
    override func paste(_ sender: Any?) {}
    private var held = MobileHeldKeys()
    static func macCode(_ hid:Int,flags:UIKeyModifierFlags,composing:Bool) -> Int? {
        guard !composing else { return nil }
        if (58...69).contains(hid) { return [122,120,99,118,96,97,98,100,101,109,103,111][hid-58] }
        if let special = [41:53,43:48,73:114,74:115,75:116,76:117,77:119,78:121,79:124,80:123,81:125,82:126][hid] { return special }
        guard !flags.intersection([.command,.control,.alternate]).isEmpty else { return nil }
        let codes = [0,11,8,2,14,3,5,4,34,38,40,37,46,45,31,35,12,15,1,17,32,9,13,7,16,6,
                     18,19,20,21,23,22,26,28,25,29,36,53,51,48,49,27,24,33,30,42,-1,41,39,50,43,47,44]
        guard codes.indices.contains(hid-4), codes[hid-4] >= 0 else { return nil }
        return codes[hid-4]
    }
    // UITextView normally consumes editing commands before pressesBegan.
    private static let shortcuts = ["a":0,"c":8,"v":9,"x":7,"s":1,"z":6,"f":3]
    override var keyCommands: [UIKeyCommand]? {
        guard markedTextRange == nil else { return super.keyCommands }
        return Self.shortcuts.keys.map { letter in
            let command = UIKeyCommand(input:letter,modifierFlags:.command,action:#selector(shortcut(_:)))
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
    }
    @objc private func shortcut(_ command:UIKeyCommand) {
        guard let letter = command.input, let code = Self.shortcuts[letter], !held.contains(code) else { return }
        for event in DesktopInput.tap(code,flags:0x100000) { emit?(event) }
    }

    override func pressesBegan(_ presses:Set<UIPress>,with event:UIPressesEvent?) {
        var local = presses
        for press in presses {
            guard let key = press.key else { continue }
            let hid = key.keyCode.rawValue
            guard let code = Self.macCode(hid,flags:key.modifierFlags,composing:markedTextRange != nil) else { continue }
            let down = held.press(hid:hid,code:code,flags:UInt64(key.modifierFlags.rawValue & 0x1e0000))
            emit?(down)
            local.remove(press)
        }
        if !local.isEmpty { super.pressesBegan(local,with:event) }
    }
    private func finish(_ presses:Set<UIPress>) -> Set<UIPress> {
        var local = presses
        for press in presses {
            guard let key = press.key,
                  let up = held.release(hid:key.keyCode.rawValue,flags:UInt64(key.modifierFlags.rawValue & 0x1e0000)) else { continue }
            emit?(up)
            local.remove(press)
        }
        return local
    }
    override func pressesEnded(_ presses:Set<UIPress>,with event:UIPressesEvent?) {
        let local = finish(presses)
        if !local.isEmpty { super.pressesEnded(local,with:event) }
    }
    override func pressesCancelled(_ presses:Set<UIPress>,with event:UIPressesEvent?) {
        let local = finish(presses)
        if !local.isEmpty { super.pressesCancelled(local,with:event) }
    }
    func finishTyping() {
        for up in held.endEditing() { emit?(up) }
    }
    func cancelInput() {
        let release = held.cancel()
        emit?(release)
    }
}

final class RemotePointer: UIGestureRecognizer {
    var button = 0
    var clicks = 1
    var point = CGPoint.zero
    override func touchesBegan(_ touches:Set<UITouch>,with event:UIEvent) {
        guard let touch = touches.first else { return }
        button = event.buttonMask.contains(.secondary) ? 1 : 0
        clicks = max(1,touch.tapCount)
        point = touch.location(in:view)
        state = .began
    }
    override func touchesMoved(_ touches:Set<UITouch>,with event:UIEvent) {
        if let touch = touches.first { point = touch.location(in:view); state = .changed }
    }
    override func touchesEnded(_ touches:Set<UITouch>,with event:UIEvent) {
        if let touch = touches.first { point = touch.location(in:view) }
        state = .ended
    }
    override func touchesCancelled(_ touches:Set<UITouch>,with event:UIEvent) { state = .cancelled }
}
#endif

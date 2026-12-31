#if os(iOS) || SOSO_DESKTOP_LAB
#if os(iOS)
import OpenScreensCore
#endif

/// Normal dismissal must preserve text already committed to a slow link.
/// A forced cancellation also retires the queue's unsent input.
struct MobileHeldKeys {
    private var codes = [Int:Int]()

    func contains(_ code: Int) -> Bool { codes.values.contains(code) }

    mutating func press(hid: Int, code: Int, flags: UInt64) -> DesktopInput {
        codes[hid] = code
        return DesktopInput(.keyDown,code:code,flags:flags)
    }

    mutating func release(hid: Int, flags: UInt64) -> DesktopInput? {
        guard let code = codes.removeValue(forKey:hid) else { return nil }
        return DesktopInput(.keyUp,code:code,flags:flags)
    }

    mutating func endEditing() -> [DesktopInput] {
        defer { codes.removeAll() }
        return codes.values.map { DesktopInput(.keyUp,code:$0) }
    }

    mutating func cancel() -> DesktopInput {
        codes.removeAll()
        return DesktopInput(.release)
    }
}
#endif

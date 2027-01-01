#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
src=Packages/OpenScreensKit/Sources
models="$src/OpenScreensCore/Models"
echo 'import Foundation
enum Lab { static func trace(_ value:String) {} }
struct DesktopVideoDecoder { static let capabilities = 0 }
struct SecureRelay: Sendable {
    func close() {}
    var legacy = false
    func read() async throws -> Data {
        guard legacy else { throw URLError(.networkConnectionLost) }
        try await Task.sleep(for: .seconds(2))
        return Data([41])
    }
    func write(_ data:Data, prefix:Data? = nil) async throws { fatalError("Unexpected live transport") }
}' >"$work/Types.swift"
sed -n '/^public struct DesktopInput:/,/^}/p' "$models/NativeDesktop.swift" >>"$work/Types.swift"
cp "$models/DesktopPath.swift" "$work/Path.swift"
cat >>"$work/Path.swift" <<'SWIFT'
extension DesktopPath {
    func rejectInvalidRecord() async {
        peer = DesktopOffer(ip:0,port:0,key:Data())
        do { try await fallback(Data([1])) }
        catch { stop(throwing:error) }
    }
}
SWIFT
cat >"$work/Tests.swift" <<'SWIFT'
import Foundation
@main enum InteractionTests {
    @MainActor static func main() async throws {
        let queue = DesktopInputQueue()
        queue.emit(.init(.keyDown,code:1)) // before first picture
        queue.activate()
        queue.emit(.init(.keyDown,code:2))
        queue.setViewing(true)
        for kind in [DesktopInput.Kind.move,.down,.drag,.up,.keyDown,.keyUp,.scroll] {
            queue.emit(.init(kind))
        }
        queue.setViewing(false)
        queue.emit(.init(.keyDown,code:3))
        queue.emit(.init(.move,x:0.1))
        queue.emit(.init(.move,x:0.6))
        queue.emit(.init(.scroll,y:2))
        queue.emit(.init(.move,x:0.2))
        queue.emit(.init(.down,x:0.8))
        queue.emit(.init(.move,x:0.9))
        queue.emit(.init(.move,x:1))
        queue.finish()
        var events:[DesktopInput] = []
        for await item in queue.stream {
            if let input = queue.next(item) { events.append(input) }
        }
        precondition(events.map(\.kind) == [.release,.keyDown,.move,.scroll,.down,.move])
        precondition(events[1].code == 3 && events[2].x == 0.6 && events[4].x == 0.8 && events[5].x == 1)
        let single = DesktopInputQueue()
        single.activate()
        single.emit(.init(.keyDown,code:4))
        single.emit(.init(.release))
        single.emit(.init(.keyDown,code:5))
        single.finish()
        var codes:[Int] = []
        for await item in single.stream {
            if let input = single.next(item) { codes.append(input.code) }
        }
        precondition(codes == [0,5])
        // Keep the writer paused while the user types, saves, then hides the keyboard.
        // Dropping the pending text at a normal end of editing fails this test.
        let slow = DesktopInputQueue()
        var external = MobileHeldKeys()
        slow.activate()
        for event in DesktopText.committed("编辑到末尾") { slow.emit(event) }
        for event in DesktopInput.tap(1,flags:0x100000) { slow.emit(event) }
        slow.emit(external.press(hid:80,code:123,flags:0))
        for event in external.endEditing() { slow.emit(event) }
        precondition(external.release(hid:80,flags:0) == nil)
        precondition(external.endEditing().isEmpty)
        slow.finish()
        var recorded = [DesktopInput]()
        for await item in slow.stream {
            if let input = slow.next(item) { recorded.append(input) }
        }
        precondition(recorded.compactMap(\.characters).joined() == "编辑到末尾")
        precondition(recorded.suffix(4).map(\.kind) == [.keyDown,.keyUp,.keyDown,.keyUp])
        precondition(recorded.suffix(4).map(\.code) == [1,1,123,123])
        precondition(recorded.suffix(4).first?.flags == 0x100000)
        let protected = DesktopInputQueue()
        protected.activate()
        protected.emit(external.press(hid:81,code:125,flags:0))
        protected.emit(external.cancel())
        protected.finish()
        precondition(external.endEditing().isEmpty)
        recorded.removeAll()
        for await item in protected.stream {
            if let input = protected.next(item) { recorded.append(input) }
        }
        precondition(recorded.map(\.kind) == [.release])
        print("PASS: slow writer preserves text, save and ordered key-up on dismissal; focus loss cancels pending input")
        let text = String(repeating:"输入文字👨‍👩‍👧‍👦 A🇨🇳 e\u{301}",count:20)
        let typed = DesktopText.committed("ready 中文 😀")
        precondition(typed.allSatisfy { $0.code == 255 && $0.kind == .keyDown })
        precondition(typed.compactMap(\.characters).joined() == "ready 中文 😀")
        var delivered = [DesktopInput]()
        for event in DesktopInput.tap(51) {
            let wire = try JSONEncoder().encode(event)
            let decoded = try JSONDecoder().decode(DesktopInput.self,from:wire)
            decoded.deliver { delivered.append($0) }
            // A single record already completes the tap before the next packet arrives.
            precondition(delivered.map(\.kind) == [.keyDown,.keyUp])
        }
        let oldPress = DesktopInput(.keyDown,code:8)
        oldPress.deliver { delivered.append($0) }
        precondition(delivered.map(\.kind) == [.keyDown,.keyUp,.keyDown])
        let packets = try DesktopText.packets(text)
        precondition(packets.compactMap(\.characters).joined() == text)
        precondition(packets.allSatisfy { $0.code == 255 && $0.kind == .keyDown && ($0.characters?.utf16.count ?? 100) <= 20 })
        precondition((try? DesktopText.packets(String(repeating:"a",count:1025))) == nil)
        precondition((try? DesktopText.packets("")) == nil)
        precondition((try? DesktopText.packets("control\u{1B}")) == nil)
        precondition((try? DesktopText.packets("a"+String(repeating:"\u{301}",count:20))) == nil)
        precondition((try? DesktopText.packets("a\nb")) == nil)
        for code in [400,401,403,404,409,429] {
            precondition(!DesktopRecovery.canRetry(DirectoryClient.Failure.status(code)))
        }
        for code in [URLError.Code.cancelled,.userAuthenticationRequired,.badServerResponse,.serverCertificateUntrusted] {
            precondition(!DesktopRecovery.canRetry(URLError(code)))
        }
        precondition(DesktopRecovery.canRetry(URLError(.timedOut)))
        precondition(DesktopRecovery.canRetry(URLError(.networkConnectionLost)))
        precondition(DesktopRecovery.canRetry(DirectoryClient.Failure.status(503)))
        let gone = DesktopPath(SecureRelay())
        do { try await gone.host(); fatalError("A closed connection must not advance to display wake") }
        catch { precondition((error as? URLError)?.code == .networkConnectionLost) }
        let legacy = DesktopPath(SecureRelay(legacy:true))
        try await legacy.host()
        let first = try await legacy.read()
        precondition(first == Data([41]))
        legacy.close()
        print("PASS: fail a disconnected handshake before display wake and preserve legacy input")
        let path = DesktopPath(SecureRelay())
        await path.rejectInvalidRecord()
        do { _ = try await path.read(); fatalError("Unexpected packet") }
        catch { precondition((error as? URLError)?.code == .badServerResponse && !DesktopRecovery.canRetry(error)) }
        print("PASS: first-frame gating, pause, focus loss, move coalescing, Unicode, paste limits and retry boundaries")
    }
}
SWIFT
xcrun swiftc -D SOSO_DESKTOP_LAB -swift-version 6 "$work"/*.swift "$models"/{AccountDirectory,DirectoryClient}.swift \
    "$src"/OpenScreensUI/Library/DesktopInteraction.swift "$src"/OpenScreensUI/App/MobileHeldKeys.swift -o "$work/test"
"$work/test"

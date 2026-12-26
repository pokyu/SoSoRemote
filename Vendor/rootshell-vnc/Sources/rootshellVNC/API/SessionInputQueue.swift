import Foundation
import RFBProtocol

/// Ordered UI input waiting for the RFB control channel.
///
/// Pointer and scroll callbacks can arrive faster than an encrypted TCP write
/// completes. Keeping every intermediate position creates an ever-growing
/// latency tail: the remote cursor faithfully replays where the pointer used to
/// be. This queue preserves transitions and total scroll displacement while
/// coalescing only redundant samples within one uninterrupted input run.
enum SessionInputEvent: Sendable, Equatable {
    case key(downFlag: Bool, keysym: UInt32)
    /// A key known by position: `keyCode` is the macOS virtual key code.
    case physicalKey(downFlag: Bool, keysym: UInt32, keyCode: UInt16)
    /// An ordering barrier used for input sequences that remote login fields
    /// can otherwise process too quickly. This never produces an RFB message.
    case pause(nanoseconds: UInt64)
    case pointer(buttonMask: UInt8, x: UInt16, y: UInt16)
    case scroll(AppleScrollEvent)
    case directTouch(AppleDirectTouch)
    case gesture(AppleGestureEvent)
    case trackpadGesture(AppleTrackpadGesture)
    case clipboard(ClipboardContent)
    /// A prebuilt file-transfer message kept in order with pointer input.
    case fileTransfer(Data)
    case clipboardRequest
    case sharedClipboard(Bool)
    case curtain(enabled: Bool, message: String)
    case keyboardInputSource(String)
}

struct SessionInputQueue: Sendable {
    // The consumed prefix contains nil so large clipboard/file payloads
    // are released immediately. Compact geometrically, never per keystroke.
    private var storage: [SessionInputEvent?] = []
    private var head = 0

    var count: Int { storage.count - head }
    var isEmpty: Bool { head == storage.count }
    var pending: [SessionInputEvent] { storage[head...].map { $0! } }

    mutating func enqueue(_ event: SessionInputEvent) {
        guard case let .some(.some(last)) = storage.last else {
            storage.append(event)
            return
        }

        switch (last, event) {
        case let (
            .pointer(lastMask, _, _),
            .pointer(newMask, newX, newY)
        ) where lastMask == newMask:
            // Retain the first sample after a button transition so a delayed
            // drag still presses on the intended control. Thereafter only the
            // newest absolute position matters.
            if count >= 2,
               case .pointer(let previousMask, _, _) = storage[storage.count - 2],
               previousMask == newMask {
                storage[storage.count - 1] = .pointer(
                    buttonMask: newMask,
                    x: newX,
                    y: newY)
            } else {
                storage.append(event)
            }

        case let (.directTouch(a), .directTouch(b))
            where b.continues(a):
            // Keep the original press and coalesce only later moves.
            if count >= 2, case .directTouch(let previous) = storage[storage.count - 2],
               a.continues(previous) {
                storage[storage.count - 1] = event
            } else {
                storage.append(event)
            }

        case let (.scroll(lastScroll), .scroll(newScroll)):
            if let merged = lastScroll.mergingQueuedContinuousSample(newScroll) {
                storage[storage.count - 1] = .scroll(merged)
            } else {
                storage.append(event)
            }

        default:
            // Key transitions, button transitions, scroll lifecycle boundaries,
            // and clipboard and curtain messages are ordering barriers and are
            // never merged.
            storage.append(event)
        }
    }

    mutating func dequeue() -> SessionInputEvent? {
        if storage.count == 1 { return storage.removeLast() }
        guard let event = peek() else { return nil }
        storage[head] = nil
        head += 1
        if isEmpty {
            removeAll()
        } else if head >= 64 && head >= count {
            storage.removeFirst(head)
            head = 0
        }
        return event
    }

    func peek() -> SessionInputEvent? {
        isEmpty ? nil : storage[head]
    }

    mutating func removeAll() {
        storage.removeAll(keepingCapacity: true)
        head = 0
    }
}

private extension AppleScrollEvent {
    func mergingQueuedContinuousSample(_ newer: AppleScrollEvent) -> AppleScrollEvent? {
        let changedScroll = scrollPhase == .changed
            && newer.scrollPhase == .changed
            && momentumPhase == .none
            && newer.momentumPhase == .none
        let changedMomentum = momentumPhase == .changed
            && newer.momentumPhase == .changed
            && scrollPhase == .none
            && newer.scrollPhase == .none
        // Reversals matter at a scroll boundary. Never cancel them out or
        // discard displacement when the combined sample exceeds a wire field.
        guard changedScroll || changedMomentum, flags == newer.flags,
              let deltaX = Self.combined(self.deltaX, newer.deltaX),
              let deltaY = Self.combined(self.deltaY, newer.deltaY),
              let deltaZ = Self.combined(self.deltaZ, newer.deltaZ),
              let fixedDeltaX = Self.combined(self.fixedDeltaX, newer.fixedDeltaX),
              let fixedDeltaY = Self.combined(self.fixedDeltaY, newer.fixedDeltaY),
              let fixedDeltaZ = Self.combined(self.fixedDeltaZ, newer.fixedDeltaZ),
              let pointDeltaX = Self.combined(self.pointDeltaX, newer.pointDeltaX),
              let pointDeltaY = Self.combined(self.pointDeltaY, newer.pointDeltaY),
              let pointDeltaZ = Self.combined(self.pointDeltaZ, newer.pointDeltaZ),
              let scrollCount = Self.combined(self.scrollCount, newer.scrollCount) else { return nil }

        return AppleScrollEvent(
            deltaX: deltaX, deltaY: deltaY, deltaZ: deltaZ,
            fixedDeltaX: fixedDeltaX, fixedDeltaY: fixedDeltaY, fixedDeltaZ: fixedDeltaZ,
            pointDeltaX: pointDeltaX, pointDeltaY: pointDeltaY, pointDeltaZ: pointDeltaZ,
            scrollPhase: newer.scrollPhase,
            momentumPhase: newer.momentumPhase,
            scrollCount: scrollCount,
            flags: flags,
            x: newer.x,
            y: newer.y)
    }

    static func combined<T: FixedWidthInteger>(_ lhs: T, _ rhs: T) -> T? {
        if (lhs < 0 && rhs > 0) || (lhs > 0 && rhs < 0) { return nil }
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? nil : sum
    }
}

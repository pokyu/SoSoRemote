import Foundation
import RFBProtocol

@main struct Compare {
    static func main() {
        var queue = SessionInputQueue()
        func scroll(_ y: Int32, coarse: Int16 = 0, fixed: Int32 = 0, count: UInt32 = 1,
                    flags: AppleScrollEvent.Flags = [.continuous]) -> SessionInputEvent {
            .scroll(AppleScrollEvent(deltaX: coarse, fixedDeltaZ: fixed, pointDeltaY: y,
                                     scrollPhase: .changed, scrollCount: count, flags: flags, x: 1, y: 2))
        }
        let click = SessionInputEvent.pointer(buttonMask: 1, x: 1, y: 2)
        for (first, second) in [
            (scroll(12), scroll(-12)),
            (scroll(1), scroll(1, flags: [.continuous, .directionInvertedFromDevice])),
            (scroll(.max), scroll(1)),
            (scroll(0, coarse: .min), scroll(0, coarse: -1)),
            (scroll(0, fixed: .max), scroll(0, fixed: 1)),
            (scroll(1, count: .max), scroll(1))
        ] {
            let sequence = [first, second, click]
            for sample in sequence { queue.enqueue(sample) }
            precondition(queue.pending == sequence, "Scroll boundary lost")
            queue.removeAll()
        }
        for _ in 0..<10000 { queue.enqueue(scroll(2)) }
        precondition(queue.dequeue() == scroll(20000, count: 10000) && queue.isEmpty)
        print("Scroll reversals, flags, overflow and 10,000 steady samples passed")
        var original = OriginalQueue()
        for i in 0..<50_000 {
            let x = UInt16(i)
            let event: SessionInputEvent
            switch i % 19 {
            case 0, 1: event = .key(downFlag: i % 19 == 0, keysym: 97)
            case 2: event = .pause(nanoseconds: 500)
            case 3...6: event = .pointer(buttonMask: 1, x: x, y: 42)
            case 7: event = .pointer(buttonMask: 0, x: x, y: 42)
            case 8...10: event = .scroll(AppleScrollEvent(pointDeltaY: 2, scrollPhase: .changed,
                                                          flags: [.continuous], x: x, y: 12))
            case 11: event = .gesture(AppleGestureEvent(kind: .ended, x: x, y: 42))
            case 12: event = .fileTransfer(Data([UInt8(truncatingIfNeeded: i)]))
            case 13: event = .clipboardRequest
            default:
                event = .directTouch(AppleDirectTouch(displayID: 7, contacts: [
                    .init(id: 0, x: Double(i % 19) / 19, y: 0.5,
                          phase: i % 19 == 18 ? .lifted : .touching)!
                ])!)
            }
            queue.enqueue(event)
            original.enqueue(event)
            if i % 3 == 0 { precondition(queue.dequeue() == original.dequeue()) }
            precondition(queue.count == original.count && queue.peek() == original.peek())
            if i % 521 == 520 {
                precondition(queue.pending == original.pending)
                if i % 2 == 0 {
                    queue.removeAll()
                    original.removeAll()
                } else {
                    while !original.isEmpty { precondition(queue.dequeue() == original.dequeue()) }
                }
                precondition(queue.isEmpty && queue.dequeue() == nil)
            }
        }
        print("50,000 mixed input events matched")
        queue.removeAll()
        original.removeAll()
        let start = ContinuousClock.now
        for i in 0..<100_000 {
            let e = SessionInputEvent.key(downFlag: true, keysym: UInt32(i))
            original.enqueue(e)
            precondition(original.dequeue() == e)
        }
        let split = ContinuousClock.now
        for i in 0..<100_000 {
            let e = SessionInputEvent.key(downFlag: true, keysym: UInt32(i))
            queue.enqueue(e)
            precondition(queue.dequeue() == e)
        }
        print("100,000 single events", start.duration(to: split), "->", split.duration(to: .now))
        for size in [64, 1024, 8192, 32768] {
            queue.removeAll()
            original.removeAll()
            for i in 0..<size {
                let event = SessionInputEvent.key(downFlag: i.isMultiple(of: 2), keysym: UInt32(i / 2))
                original.enqueue(event)
                queue.enqueue(event)
            }
            let base = ContinuousClock.now
            var expected = [SessionInputEvent]()
            while let event = original.dequeue() { expected.append(event) }
            let middle = ContinuousClock.now
            var actual = [SessionInputEvent]()
            while let event = queue.dequeue() { actual.append(event) }
            let end = ContinuousClock.now
            precondition(actual == expected && actual.count == size)
            print(size, base.duration(to: middle), "->", middle.duration(to: end))
        }
    }
}

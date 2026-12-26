import XCTest
@testable import rootshellVNC

final class AtomicBandFrameAccumulatorTests: XCTestCase {
    func testDecodedBandTrackerResetDropsRetiredGenerationSources() {
        let tracker = DecodedBandTracker()
        tracker.record(10)
        tracker.record(11)
        XCTAssertEqual(tracker.count, 2)

        tracker.reset()
        tracker.record(20)

        XCTAssertEqual(tracker.count, 1)
        XCTAssertEqual(tracker.frameCount, 1)
    }

    func testDoesNotPublishPartialCompoundFrame() {
        var accumulator = AtomicBandFrameAccumulator<String>(expectedSourceCount: 2)

        accumulator.submit(source: 10, value: "top")
        XCTAssertNil(accumulator.takeSynchronizedFrame())
        accumulator.submit(source: 11, value: "bottom")
        XCTAssertEqual(accumulator.takeSynchronizedFrame(), [10: "top", 11: "bottom"])
    }

    func testFourBandNativeProfilePublishesOnlyCompleteFrames() {
        var accumulator = AtomicBandFrameAccumulator<String>(expectedSourceCount: 4)

        accumulator.submit(source: 10, value: "one")
        accumulator.submit(source: 11, value: "two")
        accumulator.submit(source: 12, value: "three")
        XCTAssertNil(accumulator.takeSynchronizedFrame())

        accumulator.submit(source: 13, value: "four")
        XCTAssertEqual(accumulator.takeSynchronizedFrame(), [
            10: "one",
            11: "two",
            12: "three",
            13: "four",
        ])
    }

    func testNewestBandSupersedesOlderValueBeforeDrain() {
        var accumulator = AtomicBandFrameAccumulator<Int>(expectedSourceCount: 2)

        accumulator.submit(source: 1, value: 1)
        accumulator.submit(source: 1, value: 2)
        accumulator.submit(source: 2, value: 3)
        let frame = accumulator.takeSynchronizedFrame()

        XCTAssertEqual(frame?[1], 2)
        XCTAssertEqual(frame?[2], 3)
    }

    func testSingleDirtyBandWaitsForBoundedFallback() {
        var accumulator = AtomicBandFrameAccumulator<Int>(expectedSourceCount: 2)

        accumulator.submit(source: 1, value: 1)
        XCTAssertNil(accumulator.takeSynchronizedFrame())
        accumulator.submit(source: 2, value: 2)
        XCTAssertEqual(accumulator.takeSynchronizedFrame(), [1: 1, 2: 2])
        XCTAssertNil(accumulator.takeSynchronizedFrame())

        accumulator.submit(source: 2, value: 3)
        XCTAssertNil(accumulator.takeSynchronizedFrame())
        XCTAssertEqual(
            accumulator.takeLatestPendingSnapshot(),
            [1: 1, 2: 3])
    }

    func testReadyFrameCannotBeTornByNextBandCallback() {
        var accumulator = AtomicBandFrameAccumulator<Int>(expectedSourceCount: 2)

        accumulator.submit(source: 1, value: 10)
        accumulator.submit(source: 2, value: 20)
        accumulator.submit(source: 1, value: 11)

        XCTAssertEqual(
            accumulator.takeSynchronizedFrame(),
            [1: 10, 2: 20])
        XCTAssertNil(accumulator.takeSynchronizedFrame())

        accumulator.submit(source: 2, value: 21)
        XCTAssertEqual(
            accumulator.takeSynchronizedFrame(),
            [1: 11, 2: 21])
    }

    func testImmediateBurstKeepsLatestWholePictureAndPartialSuccessor() {
        var frames = AtomicBandFrameAccumulator<Int>(expectedSourceCount: 2)
        for frame in 1...4 {
            frames.submit(source: 1, value: frame, preferLatest: true)
            frames.submit(source: 2, value: frame, preferLatest: true)
        }
        frames.submit(source: 1, value: 5, preferLatest: true)
        XCTAssertEqual(frames.takeSynchronizedFrame(), [1: 4, 2: 4])
        XCTAssertNil(frames.takeSynchronizedFrame())
        XCTAssertEqual(frames.takeLatestPendingSnapshot(), [1: 5, 2: 4])
    }

    func testPacedBurstRetainsEarlierDeadline() {
        var frames = AtomicBandFrameAccumulator<Int>(expectedSourceCount: 1)
        frames.submit(source: 1, value: 1)
        frames.submit(source: 1, value: 2)
        XCTAssertEqual(frames.takeSynchronizedFrame(), [1: 1])
        XCTAssertEqual(frames.takeSynchronizedFrame(), [1: 2])
    }

    func testPacedSuccessorIsNotTornByPartialThirdFrame() {
        var frames = AtomicBandFrameAccumulator<Int>(expectedSourceCount: 2)
        for frame in 1...2 {
            frames.submit(source: 1, value: frame)
            frames.submit(source: 2, value: frame)
        }
        frames.submit(source: 1, value: 3)
        XCTAssertEqual(frames.takeSynchronizedFrame(), [1: 1, 2: 1])
        XCTAssertEqual(frames.takeSynchronizedFrame(), [1: 2, 2: 2])
        XCTAssertEqual(frames.takeLatestPendingSnapshot(), [1: 3, 2: 2])
    }

    func testStalledRendererSkipsOnlyWhenAllSuccessorBandsAreDue() {
        for now in [39, 40] {
            var frames = AtomicBandFrameAccumulator<Int>(expectedSourceCount: 2)
            for deadline in 1...40 {
                frames.submit(source: 1, value: deadline - 1)
                frames.submit(source: 2, value: deadline)
            }
            frames.submit(source: 1, value: 41)
            let first = frames.takeSynchronizedFrame { $0.values.allSatisfy { $0 <= now } }
            if now == 39 {
                XCTAssertEqual(first, [1: 0, 2: 1])
                XCTAssertEqual(frames.takeSynchronizedFrame(), [1: 39, 2: 40])
            } else {
                XCTAssertEqual(first, [1: 39, 2: 40])
            }
            XCTAssertNil(frames.takeSynchronizedFrame())
            XCTAssertEqual(frames.takeLatestPendingSnapshot(), [1: 41, 2: 40])
        }
    }
}

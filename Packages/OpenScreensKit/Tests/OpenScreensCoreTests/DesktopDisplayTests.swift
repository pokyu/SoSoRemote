#if os(macOS)
import Foundation
import Testing
@testable import OpenScreensCore

/// No hardware sleep, display power change, capture or event injection.
struct DesktopDisplayTests {
    @Test func readyDisplayDoesNotWake() async throws {
        try await DesktopDisplay.waitUntilReady(status: { .ready }, wake: {
            fatalError("An active display requires no user activity")
        })
    }

    @Test func sleepingDisplayWakesOnceAndReleases() async throws {
        var states: [DesktopDisplay.Status] = [.asleep, .asleep, .unavailable, .ready]
        var requests = 0
        var releases = [UInt32]()
        try await DesktopDisplay.waitUntilReady(
            status: { states.removeFirst() },
            wake: { requests += 1; return 123 },
            release: { releases.append($0) })
        #expect(requests == 1)
        #expect(releases == [123])
        #expect(states.isEmpty)
    }

    @Test func missingDisplayDoesNotTriggerWake() async {
        await #expect(throws: URLError(.resourceUnavailable)) {
            try await DesktopDisplay.waitUntilReady(status: { .unavailable },
                wake: { fatalError("No display to wake") }, retries: 1)
        }
    }

    @Test func unresponsiveDisplayTimesOutAndReleases() async {
        var releases = [UInt32]()
        await #expect(throws: URLError(.resourceUnavailable)) {
            try await DesktopDisplay.waitUntilReady(status: { .asleep },
                wake: { 57 }, release: { releases.append($0) }, retries: 1)
        }
        #expect(releases == [57])
    }

    @Test func cancelledSessionNeverWakesDisplay() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await DesktopDisplay.waitUntilReady(status: { .asleep }, wake: {
                fatalError("Cancelled connection must not wake the display")
            })
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
#endif

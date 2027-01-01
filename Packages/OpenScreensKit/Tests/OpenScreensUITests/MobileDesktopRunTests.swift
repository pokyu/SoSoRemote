import Foundation
import Testing
@testable import OpenScreensUI

@MainActor
@Suite struct MobileDesktopRunTests {
    @Test func suspendedSessionNeedsForegroundUnlockAndSameLogin() {
        let login = UUID()
        var run = MobileDesktopRun(directory:login)
        let first = run.token
        #expect(run.owns(first,current:login))
        run.suspend()
        let paused = run.token
        #expect(first != paused)
        #expect(!run.owns(first,current:login))
        #expect(!run.owns(paused,current:login))
        run.suspend()
        run.retry(active:false,unlocked:true,current:login)
        run.retry(active:true,unlocked:false,current:login)
        run.retry(active:true,unlocked:true,current:nil)
        run.retry(active:true,unlocked:true,current:UUID())
        #expect(run.suspended && run.token == paused)
        run.retry(active:true,unlocked:true,current:login)
        #expect(run.rechecking)
        #expect(run.owns(run.token,current:login))
        #expect(!run.owns(first,current:login))
        #expect(!run.owns(paused,current:login))
    }

    @Test func staleFramesAndReconnectsLoseOwnership() {
        let login = UUID()
        var run = MobileDesktopRun(directory:login)
        let old = run.token
        run.retry(active:true,unlocked:true,current:login)
        #expect(!run.owns(old,current:login))
        #expect(!run.owns(run.token,current:UUID()))
        #expect(!run.owns(run.token,current:nil))
        run.end()
        let ended = run.token
        run.retry(active:true,unlocked:true,current:login)
        #expect(run.token == ended)
        #expect(!run.owns(ended,current:login))
        let signedOut = MobileDesktopRun(directory:nil)
        #expect(!signedOut.owns(signedOut.token,current:nil))
    }
}

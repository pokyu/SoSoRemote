#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat >"$work/Check.swift" <<'SWIFT'
import AppKit
import IOKit.pwr_mgt

@main struct Test {
    static func held(_ kind:String) -> Bool {
        var result:Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&result) == kIOReturnSuccess,
              let all = result?.takeRetainedValue() as? [Int:[[String:Any]]] else { fatalError() }
        return (all[Int(getpid())] ?? []).contains { $0[kIOPMAssertionTypeKey] as? String == kind }
    }
    @MainActor static func main() async throws {
        let evaluate = HostWakefulness.evaluate
        precondition(evaluate(false,true,true,true) == .off)
        precondition(evaluate(true,false,true,true) == .needsPower)
        precondition(evaluate(true,true,false,true) == .needsDisplay)
        precondition(evaluate(true,true,true,false) == .ready)
        precondition(evaluate(true,true,true,true) == .connected)
        let host = HostWakefulness()
        host.update(enabled:true,connected:false)
        print("Power mode",host.state)
        guard host.state == .ready else { print("Hardware check skipped"); return }
        try await Task.sleep(for:.milliseconds(500))
        precondition(held(kIOPMAssertPreventUserIdleSystemSleep))
        precondition(!held(kIOPMAssertPreventUserIdleDisplaySleep))
        host.update(enabled:true,connected:true)
        try await Task.sleep(for:.milliseconds(500))
        precondition(held(kIOPMAssertPreventUserIdleDisplaySleep))
        host.update(enabled:false,connected:false)
        try await Task.sleep(for:.milliseconds(500))
        precondition(!held(kIOPMAssertPreventUserIdleSystemSleep))
        precondition(!held(kIOPMAssertPreventUserIdleDisplaySleep))
        print("PASS: idle system, session display and release")
    }
}
SWIFT
xcrun swiftc -swift-version 6 Packages/OpenScreensKit/Sources/OpenScreensUI/Library/HostWakefulness.swift "$work/Check.swift" -o "$work/check"
"$work/check"

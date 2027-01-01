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
    @MainActor static func expect(system:Bool, display:Bool = false) async throws {
        for _ in 0..<40 {
            try await Task.sleep(for:.milliseconds(50))
            if held(kIOPMAssertPreventUserIdleSystemSleep) == system &&
                held(kIOPMAssertPreventUserIdleDisplaySleep) == display { return }
        }
        fatalError("Unexpected idle sleep assertions. Expected system=\(system), display=\(display)")
    }
    @MainActor static func main() async throws {
        // The test must cover AC without an external display, even on a laptop
        // running on battery. Inspect actual macOS assertions for this PID.
        final class Supply { var pluggedIn = true }
        let supply = Supply()
        let host = HostWakefulness(onAC: { supply.pluggedIn })
        try await expect(system:false)
        host.update(enabled:true)
        precondition(host.state == .ready)
        try await expect(system:true)
        for _ in 0..<5 { host.update(enabled:true) }
        try await expect(system:true)
        supply.pluggedIn = false
        host.update(enabled:true)
        precondition(host.state == .needsPower)
        try await expect(system:false)
        supply.pluggedIn = true
        for _ in 0..<75 where host.state != .ready {
            try await Task.sleep(for:.milliseconds(100))
        }
        precondition(host.state == .ready, "Reconnect AC without reopening the window")
        try await expect(system:true)
        host.update(enabled:false)
        precondition(host.state == .off)
        try await expect(system:false)
        weak var released: HostWakefulness?
        do {
            let transient = HostWakefulness(onAC: { true })
            released = transient
            transient.update(enabled:true)
            try await expect(system:true)
            withExtendedLifetime(transient) {}
        }
        precondition(released == nil)
        try await expect(system:false)
        let local = HostWakefulness()
        local.update(enabled:true)
        print("Local supply:", local.state)
        try await expect(system: local.state == .ready)
        local.update(enabled:false)
        try await expect(system:false)
        print("PASS: no display dependency, AC, battery, replug, no idle display assertion, disable and deinit")
    }
}
SWIFT
xcrun swiftc -swift-version 6 Packages/OpenScreensKit/Sources/OpenScreensUI/Library/HostWakefulness.swift "$work/Check.swift" -o "$work/check"
"$work/check"

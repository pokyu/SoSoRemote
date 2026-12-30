#!/bin/bash
# The real internet bundle policy, with an isolated fake endpoint and no network.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
src=Packages/OpenScreensKit/Sources/OpenScreensCore/Models
bundle="$work/Setup.app/Contents"
mkdir -p "$bundle/MacOS"
cat > "$bundle/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Test</string>
<key>CFBundleIdentifier</key><string>dev.pokyu.sosoremote.internet</string>
<key>SoSoRemoteDirectoryURL</key><string>https://example.invalid</string>
</dict></plist>
PLIST
cat > "$work/Test.swift" <<'SWIFT'
import Foundation

@main enum SetupTest {
    static func main() throws {
        precondition(DirectoryClient.internetOnly)
        let preset = URL(string:"https://example.invalid")!
        precondition(DirectoryClient.internetPreset == preset)
        for address in ["https://example.invalid","https://EXAMPLE.invalid/","https://example.invalid:443/"] {
            precondition(DirectoryClient.restoredInternetEndpoint(URL(string:address)!) == preset)
        }
        for address in ["http://example.invalid","https://example.invalid:81","https://example.invalid/other",
                        "https://example.invalid//","https://example.invalid/%2f","https://a@example.invalid",
                        "https://example.invalid.evil.invalid","https://example.invalid?q","https://example.invalid#x"] {
            precondition(DirectoryClient.restoredInternetEndpoint(URL(string:address)!) == nil)
            precondition((try? DirectoryClient(endpoint:URL(string:address)!)) == nil)
        }
        precondition(DirectoryClient.canReuseInternetIdentity(preset))
        precondition(DirectoryClient.canReuseInternetIdentity(URL(string:"https://example.invalid/")!))
        precondition(!DirectoryClient.canReuseInternetIdentity(URL(string:"https://example.invalid:443/")!))
        precondition(!DirectoryClient.canReuseInternetIdentity(URL(string:"https://EXAMPLE.invalid/")!))
        print("PASS: old login accepts equivalent HTTPS origins and only reuses the exact identity scope")

        let now = Date(timeIntervalSince1970:100)
        let owner = UUID()
        func device(_ hint:String?,_ host:Bool = true,_ platform:String = "mac",until:Double = 510) throws -> AccountDevice {
            var dto:[String:Any] = ["id":UUID().uuidString,"name":"Studio","platform":platform,"canHost":host,"onlineUntil":until]
            dto["relayStatus"] = hint
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            return try decoder.decode(AccountDevice.self,from:JSONSerialization.data(withJSONObject:dto))
        }
        let local = try device("ready")
        let ready = try device("ready")
        let last = try device("ready")
        let busy = try device("busy")
        let off = try device("off")
        let phone = try device(nil,false,"iPhone")
        let disabled = try device("off",false)
        let stale = try device("ready",until:500)
        let others = [try device(nil),try device("unsupported"),try device("future")]
        let all = [local,busy,off,phone,ready,stale,disabled,last] + others
        var snapshot = AccountSnapshot(accountID:owner,revision:1,devices:all)
        var obj = try JSONSerialization.jsonObject(with:JSONEncoder().encode(snapshot)) as! [String:Any]
        obj["serverTime"] = Date(timeIntervalSince1970:500).timeIntervalSinceReferenceDate
        snapshot = try JSONDecoder().decode(AccountSnapshot.self,from:JSONSerialization.data(withJSONObject:obj))
        var directory = AccountDirectory(accountID:owner)
        precondition(directory.apply(snapshot,sessionID:directory.sessionID,receivedAt:now))
        func state(_ d:AccountDevice,_ confirmed:Bool = true) -> InternetDeviceState {
            directory.internetState(d,local:local.id,at:now,confirmed:confirmed)
        }
        precondition(state(local) == .local && state(ready) == .ready && state(last) == .ready)
        precondition(state(busy) == .busy && state(off) == .preparing && state(phone) == .controller)
        precondition(state(disabled) == .disabled && state(stale) == .offline)
        precondition(others.allSatisfy { state($0) == .unsupported })
        precondition(state(ready,false) == .unknown)
        precondition(directory.internetState(ready,local:local.id,at:now.addingTimeInterval(11),confirmed:true) == .offline)
        let order = directory.internetDevices(local:local.id,at:now,confirmed:true,recent:[busy.id,last.id])
        precondition(order.map(\.id) == [last.id,ready.id] + all.filter{ state($0) != .ready }.map(\.id))
        precondition(directory.internetDevices(local:local.id,at:now,confirmed:false,recent:[last.id]) == all)
        print("PASS: local, mobile, ready, busy, preparing, disabled, unsupported, stale, unconfirmed, recent-first")
    }
}
SWIFT
xcrun swiftc -swift-version 6 "$src"/{AccountDirectory,DirectoryClient}.swift "$work/Test.swift" -o "$bundle/MacOS/Test"
"$bundle/MacOS/Test"

#!/bin/bash
# Exercise the same directory filtering as the iPhone/iPad library without an account.
set -euo pipefail
cd "$(dirname "$0")/.."
src=Packages/OpenScreensKit/Sources
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat > "$work/Tests.swift" <<'SWIFT'
import Foundation

@main enum Tests {
    static func main() throws {
        func device(_ name:String, _ platform:String = "mac", _ ready:Bool = true, id:UUID = UUID()) throws -> AccountDevice {
            let item:[String:Any] = ["id":id.uuidString, "name":name, "platform":platform,
                "onlineUntil":100000.0, "canHost":ready, "relayStatus":ready ? "ready" : "off"]
            return try JSONDecoder().decode(AccountDevice.self, from:JSONSerialization.data(withJSONObject:item))
        }
        let local = try device("Phone","iPhone",false)
        let other = try device("Pad","iPad",false)
        let a = try device("Mac mini")
        let b = try device("Mac Studio")
        let c = try device("Studio","mac",false)
        let removed = UUID()
        let owner = UUID()
        var directory = AccountDirectory(accountID:owner)
        let snapshot = AccountSnapshot(accountID:owner,revision:1,devices:[c,a,b,other,local])
        precondition(directory.apply(snapshot,sessionID:directory.sessionID))
        func build(confirmed:Bool = true, now:Double = 8000) -> MobileInventory {
            MobileInventory(directory:directory, local:local.id, at:Date(timeIntervalSinceReferenceDate:now),
                            confirmed:confirmed, favorites:[c.id,b.id,other.id,removed],
                            recent:[removed,c.id,local.id,b.id,c.id,a.id], groups:["工作":[removed,a.id,c.id]])
        }
        let library = build()
        precondition(library.hosts(.all).map(\.id) == [b.id,a.id,c.id])
        precondition(library.hosts(.ready).map(\.id) == [b.id,a.id])
        precondition(library.hosts(.recent).map(\.id) == [c.id,b.id,a.id])
        precondition(library.hosts(.favorites).map(\.id) == [b.id,c.id])
        precondition(library.hosts(.group("工作")).map(\.id) == [a.id,c.id])
        precondition(library.hosts(.group("不存在")).isEmpty)
        precondition(library.hosts(.all,query:"   mAC    ").map(\.id) == [b.id,a.id])
        precondition(library.hosts(.all,query:c.displayCode.lowercased()).map(\.id) == [c.id])
        precondition(library.hosts(.favorites,query:"mini").isEmpty)
        precondition(library.controllers(query:"pad").map(\.id) == [other.id])
        precondition(library.controllers().first?.id == local.id)
        precondition(build(confirmed:false).hosts(.ready).isEmpty)
        precondition(build(now:100001).hosts(.ready).isEmpty)
        precondition(MobileShelf.newGroup(" Work ",existing:["work"]) == nil)
        precondition(MobileShelf.newGroup("  工作室  ",existing:[]) == "工作室")
        precondition(MobileShelf.newGroup(" ",existing:[]) == nil)
        precondition(MobileShelf.newGroup("a\nb",existing:[]) == nil)
        let now = Date(timeIntervalSinceReferenceDate:8000)
        let viewOnly = MobileTarget(device:a,viewing:true)
        let restored = try device("Renamed Mac",id:a.id)
        let unavailable = try device("Unavailable","mac",false,id:a.id)
        let revision = directory.sessionID
        precondition(directory.apply(.init(accountID:owner,revision:2,devices:[unavailable,local]),sessionID:revision))
        let paused = viewOnly.refreshed(in:directory,local:local.id,at:now,confirmed:true)!
        precondition(paused.target.viewing && paused.state == .disabled)
        precondition(directory.apply(.init(accountID:owner,revision:3,devices:[restored,local]),sessionID:revision))
        let ready = paused.target.refreshed(in:directory,local:local.id,at:now,confirmed:true)!
        precondition(ready.target.viewing && ready.state == .ready && ready.target.device.name == restored.name)
        precondition(ready.target.refreshed(in:directory,local:local.id,at:now,confirmed:false)?.state == .unknown)
        precondition(directory.apply(.init(accountID:owner,revision:4,devices:[local]),sessionID:revision))
        precondition(ready.target.refreshed(in:directory,local:local.id,at:now,confirmed:true) == nil)
        print("PASS: view-only request survives offline/ready, status recheck, rename and removal")
        print("PASS: reachable first, confirmed status, TTL, recent order, grouping, account membership and search")
    }
}
SWIFT
xcrun swiftc -swift-version 6 -D SOSO_MOBILE_CHECK "$src"/OpenScreensCore/Models/{AccountDirectory,DirectoryClient}.swift \
    "$src/OpenScreensUI/App/MobileInventory.swift" "$work/Tests.swift" -o "$work/check"
"$work/check"

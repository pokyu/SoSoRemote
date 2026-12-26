import Foundation
import Testing
@testable import OpenScreensCore

@Test func directoryRejectsStaleMembership() {
    let owner = UUID(), local = UUID(), remote = UUID()
    var directory = AccountDirectory(accountID: owner)
    let session = directory.sessionID
    let expiry = Date(timeIntervalSince1970: 100)
    func device(_ id: UUID, host: Bool = true) -> AccountDevice {
        AccountDevice(id: id, name: "Studio", platform: host ? .mac : .iPad,
                      canHost: host, onlineUntil: expiry)
    }
    func snapshot(_ revision: UInt64, _ devices: [AccountDevice], account: UUID = owner) -> AccountSnapshot {
        AccountSnapshot(accountID: account, revision: revision, devices: devices)
    }
    let original = snapshot(0, [device(local), device(remote), device(UUID(), host: false)])
    #expect(directory.apply(original, sessionID: session) == true)
    #expect(directory.devices.count == 3)
    #expect(directory.availableHosts(excluding: local, at: expiry.addingTimeInterval(-1)) == [device(remote)])
    #expect(directory.availableHosts(excluding: local, at: expiry).isEmpty)
    #expect(directory.apply(snapshot(2, [], account: UUID()), sessionID: session) == false)
    #expect(directory.apply(snapshot(2, [device(remote), device(remote)]), sessionID: session) == false)
    #expect(directory.devices.count == 3)
    #expect(directory.apply(snapshot(1, []), sessionID: session) == true)
    #expect(directory.apply(original, sessionID: session) == false)
    #expect(directory.devices.isEmpty)
    directory = AccountDirectory(accountID: owner)
    #expect(directory.apply(original, sessionID: session) == false)
    #expect(directory.devices.isEmpty)
}

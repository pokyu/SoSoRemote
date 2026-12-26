import Foundation

@main struct Check {
    static func main() async throws {
        let client = try DirectoryClient(endpoint: URL(string: CommandLine.arguments[1])!)
        if CommandLine.arguments.contains("--expect-untrusted") {
            do {
                _ = try await client.signIn(email: "tls@example.org", password: UUID().uuidString,
                                            name: "Test", platform: .iPhone)
                fatalError("Untrusted server accepted")
            } catch let error as URLError {
                guard [.serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
                       .secureConnectionFailed].contains(error.code) else { throw error }
            }
            print("Swift rejected test-only certificate")
            return
        }
        let password = UUID().uuidString
        func join(_ platform: AccountDevice.Platform) async throws -> DirectorySession {
            try await client.signIn(email: "test@example.org", password: password, name: platform.rawValue,
                                    platform: platform, register: platform == .mac)
        }
        let mac = try await join(.mac)
        let phone = try await join(.iPhone)
        let pad = try await join(.iPad)
        _ = try await client.snapshot(mac, heartbeat: true, hostname: "studio.local")
        let address = try await client.resolve(mac.deviceID, session: phone)
        precondition(address.hostname == "studio.local")
        _ = try await client.snapshot(mac, heartbeat: false)
        do {
            _ = try await client.resolve(mac.deviceID, session: phone)
            fatalError("Disabled publication still resolved")
        } catch DirectoryClient.Failure.status(404) {}
        _ = try await client.snapshot(mac, heartbeat: true, hostname: "studio.local")
        let resumed = try await client.resolve(mac.deviceID, session: phone)
        precondition(resumed != address)
        var directory = AccountDirectory(accountID: pad.accountID)
        let snapshot = try await client.snapshot(pad)
        precondition(directory.apply(snapshot, sessionID: directory.sessionID))
        precondition(directory.devices.count == 3)
        precondition(directory.availableHosts(excluding: pad.deviceID, at: Date()).map(\.id) == [mac.deviceID])
        let renamed = try await client.rename(mac.deviceID, name: "办公室 Mac", session: phone)
        let observed = try await client.snapshot(pad)
        precondition(renamed.revision == observed.revision)
        precondition(directory.apply(observed, sessionID: directory.sessionID))
        precondition(directory.devices.first(where: { $0.id == mac.deviceID })?.name == "办公室 Mac")
        let unchanged = try await client.resolve(mac.deviceID, session: phone)
        precondition(resumed == unchanged)
        let privateHost = "studio.tail-example.ts.net"
        for invalid in ["studio.ts.net", "a..ts.net", "a.b.ts.net.attacker.test", "a.b.ts.net:5900",
                        "a.b.c.ts.net", "a.-b.ts.net", "127.0.0.1", "a.b.ts.net/"] {
            precondition(!DirectoryClient.validPublicationHost(invalid))
            do {
                _ = try await client.snapshot(mac, heartbeat: true, hostname: invalid)
                fatalError("Invalid publication accepted")
            } catch DirectoryClient.Failure.status(400) {}
        }
        _ = try await client.snapshot(mac, heartbeat: true, hostname: privateHost)
        let route = try await client.resolve(mac.deviceID, session: pad)
        precondition(route.hostname == privateHost && route.generation != unchanged.generation)
        _ = try await client.snapshot(mac, heartbeat: true, hostname: privateHost)
        let renewed = try await client.resolve(mac.deviceID, session: phone)
        precondition(route == renewed)
        print("MagicDNS publication, rotation and refresh passed")
        try await client.remove(mac.deviceID, session: phone)
        do {
            _ = try await client.snapshot(mac)
            fatalError("Revoked session still accepted")
        } catch DirectoryClient.Failure.status(401) {}
        let updated = try await client.snapshot(pad)
        precondition(directory.apply(updated, sessionID: directory.sessionID))
        precondition(directory.devices.count == 2)
        print("Swift directory integration passed")
    }
}

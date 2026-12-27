import Foundation

@main struct CheckLAN {
    static func main() async throws {
        struct Bootstrap: Decodable {
            let profile: MacLANProfile
            let invitation: String?
        }
        let input = try JSONDecoder().decode(Bootstrap.self, from: Data(readLine()!.utf8))
        try JSONEncoder().encode(input.profile).write(to: MacLANProfile.file)
        let client = try DirectoryClient(endpoint: URL(string: input.profile.address)!)
        if CommandLine.arguments.contains("--reject") {
            do {
                try await client.checkService()
                fatalError("Unrelated certificate accepted")
            } catch { print("Unrelated certificate refused"); return }
        }
        let status = try await client.checkService()
        precondition(status.registration == "invite" && status.relay == false)
        let password = ProcessInfo.processInfo.environment["LAN_TEST_SECRET"]!
        let mac = try await client.signIn(email: "lan@example.org", password: password, name: "Studio",
            platform: .mac, register: input.invitation != nil, installation: UUID(uuidString: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"), invitation: input.invitation)
        let mobile = try await client.signIn(email: "lan@example.org", password: password, name: "Laptop",
            platform: .mac, installation: UUID(uuidString: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"))
        precondition(mac.deviceID != mobile.deviceID && mac.accountID == mobile.accountID)
        let snapshot = try await client.snapshot(mac, heartbeat: true, hostname: "studio.local", responds: true)
        precondition(snapshot.devices.count == 2 && snapshot.devices.allSatisfy { $0.platform == .mac })
        let target = try await client.resolve(mac.deviceID, session: mobile)
        async let answer = client.answerNextTicket(session: mac)
        try await client.authorizeDial(target, session: mobile)
        let accepted = try await answer
        precondition(accepted?.controllerID == mobile.deviceID)
        print("Two Mac records, TLS, discovery and ticket confirmation passed")
    }
}

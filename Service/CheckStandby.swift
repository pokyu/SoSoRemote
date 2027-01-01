import Foundation

/// Loopback-only check for a new connection after an unattended interval.
/// Display wake is opt-in. No screen capture or event posting in either mode.
@main enum CheckStandby {
    @MainActor final class Counts {
        var renewals = 0
        var polls = 0
    }

    static func log(_ line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }

    @MainActor static func main() async throws {
        alarm(100)
        let endpoint = URL(string: CommandLine.arguments[1])!
        precondition(endpoint.host == "127.0.0.1" && endpoint.scheme == "https")
        let client = try DirectoryClient(endpoint: endpoint)
        let password = UUID().uuidString
        let host = try await client.signIn(email: "standby@example.org", password: password,
            name: "Host", platform: .mac, register: true, invitation: readLine()!)
        let viewer = try await client.signIn(email: "standby@example.org", password: password,
            name: "Viewer", platform: .mac)
        let trust = RelayTrust(storage: InMemorySecretStorage(), reuse: true)
        _ = try await trust.verification(client, device: viewer.deviceID, session: host)
        let remote = try await trust.verification(client, device: host.deviceID, session: viewer)!
        let controller = try await trust.verification(client, device: viewer.deviceID, session: host)!
        try await trust.approve(controller, client: client, session: host)
        try await trust.approve(remote, client: client, session: viewer)
        let checkDisplay = ProcessInfo.processInfo.environment["SOSO_VERIFY_DISPLAY_WAKE"] == "1"
        let power = checkDisplay ? HostWakefulness() : HostWakefulness(onAC: { true })
        power.update(enabled: true)
        precondition(power.state == .ready, "Connect AC power before checking display wake")
        defer { power.update(enabled: false) }
        let name = host.deviceID.uuidString.lowercased() + ".relay.invalid"
        let published = try await client.snapshot(host, heartbeat: true, hostname: name, responds: true)
        let firstLease = published.devices.first { $0.id == host.deviceID }!.onlineUntil
        let counts = Counts()
        let heartbeat = MacPublicationHeartbeat()
        heartbeat.start {
            do {
                _ = try await client.snapshot(host, heartbeat: true, hostname: name, responds: true)
                counts.renewals += 1
            } catch { log("Renewal failed") }
        }
        defer { heartbeat.stop() }
        let inbox = Task {
            while !Task.isCancelled {
                counts.polls += 1
                let ticket = try await client.answerNextTicket(session: host) { $0 == viewer.deviceID }
                if let ticket { return ticket }
            }
            throw CancellationError()
        }
        defer { inbox.cancel() }
        let start = ContinuousClock.now
        log("Standby started, display \(DesktopDisplay.currentStatus())")
        var asleep = 0
        for tick in 1...55 {
            try await Task.sleep(until: start + .seconds(tick), clock: .continuous)
            let status = DesktopDisplay.currentStatus()
            if status == .asleep { asleep += 1 }
            if tick % 10 == 0 || tick == 55 {
                let snapshot = try await client.snapshot(viewer)
                let mac = snapshot.devices.first { $0.id == host.deviceID }!
                precondition(mac.canHost && mac.onlineUntil > snapshot.serverTime!)
                precondition(power.state == .ready)
                log("\(tick)s display \(status), renewals \(counts.renewals), inbox polls \(counts.polls), online")
            }
        }
        let latest = try await client.snapshot(viewer)
        precondition(firstLease < latest.serverTime! && counts.renewals >= 3 && counts.polls > 4)
        if checkDisplay {
            precondition(asleep > 45 && DesktopDisplay.currentStatus() == .asleep,
                         "The display must still be asleep past the original lease")
        }
        let publication = try await client.resolve(host.deviceID, session: viewer)
        let initiating = try await client.requestRelay(publication, session: viewer)
        let accepted = try await inbox.value
        async let incoming = trust.open(client, grant: accepted, session: host)
        async let outgoing = trust.open(client, grant: initiating, session: viewer)
        let (a, b) = try await (incoming, outgoing)
        defer { a.close(); b.close() }
        let hello = Data("SoSoDesktop/1".utf8)
        try await b.write(hello)
        let received = try await a.read()
        precondition(received == hello)
        try await a.write(received)
        let reply = try await b.read()
        precondition(reply == hello)
        // Exercise production path negotiation with no public UDP candidate.
        let path = DesktopPath(a)
        defer { path.close() }
        let welcome = try JSONEncoder().encode(DesktopInput.control("compact1"))
        try await b.write(welcome)
        try await path.host()
        let initial = try await path.read()
        precondition(initial == welcome)
        log("Connected after original lease expired, display \(DesktopDisplay.currentStatus()), asleep samples \(asleep)")
        if checkDisplay {
            precondition(DesktopDisplay.currentStatus() == .asleep, "Display woke before verification")
            let start = ContinuousClock.now
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleDisplaySleepDisabled], reason: "SoSoRemote isolated desktop test")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            try await DesktopDisplay.waitUntilReady()
            log("Display \(DesktopDisplay.currentStatus()) after \(start.duration(to: .now))")
            precondition(DesktopDisplay.currentStatus() == .ready)
        }
        let synthetic = Data(repeating: 0x55, count: 4096)
        try await NativeDesktop.sendFrame(synthetic, over: path)
        let header = try await b.read()
        let frame = try await b.read()
        precondition(header == Data([0, 0, 16, 0]) && frame == synthetic)
        let input = DesktopInput(.move, x: 0.25, y: 0.75)
        try await b.write(JSONEncoder().encode(input))
        let pointer = try await JSONDecoder().decode(DesktopInput.self, from: path.read())
        precondition(pointer.kind == .move && pointer.x == 0.25 && pointer.y == 0.75)
        log("PASS: encrypted synthetic desktop record and pointer returned without local input")
    }
}

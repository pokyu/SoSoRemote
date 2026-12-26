import Foundation

@main struct CheckHelper {
    @MainActor static func main() async throws {
        let bundle = Bundle(path: CommandLine.arguments[1])!
        let base = URL(fileURLWithPath: CommandLine.arguments[2])
        let helper = LocalDirectory(bundle: bundle, base: base)
        func wait(_ condition: () -> Bool) async throws {
            for _ in 0..<100 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            fatalError("Helper timeout: \(helper.status)")
        }
        helper.start()
        try await helper.requireReady()
        if CommandLine.arguments.contains("--exit") { return }
        let second = LocalDirectory(bundle: bundle, base: base.appendingPathComponent("other"))
        second.start()
        try await wait { second.status.contains("已占用") }
        let url = URL(string: "http://127.0.0.1:8787")!
        precondition(helper.manages(url))
        precondition(!helper.manages(URL(string: "https://example.org:8787")!))
        precondition(!helper.manages(URL(string: "http://127.0.0.1:8788")!))
        let blocked = try DirectoryClient(endpoint: url) { try await second.requireReady() }
        do {
            try await blocked.checkService()
            fatalError("Contacted another process on an occupied port")
        } catch LocalDirectory.Failure.unavailable {}
        let client = try DirectoryClient(endpoint: url) { try await helper.requireReady() }
        let session = try await client.signIn(email: "test@example.org", password: UUID().uuidString,
                                               name: "Local", platform: .mac, register: true)
        helper.stop()
        try await wait { !helper.running }
        do {
            _ = try await client.snapshot(session)
            fatalError("Stopped helper restarted during sync")
        } catch LocalDirectory.Failure.unavailable {}
        helper.start()
        let snapshot = try await client.snapshot(session)
        precondition(snapshot.devices.count == 1)
        helper.stop()
        try await wait { !helper.running }
        print("Local helper: launch, collision, restart, persistence, stop passed")
    }
}

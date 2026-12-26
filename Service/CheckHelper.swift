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
        try await wait { helper.status.contains("运行中") }
        if CommandLine.arguments.contains("--exit") { return }
        let second = LocalDirectory(bundle: bundle, base: base.appendingPathComponent("other"))
        second.start()
        try await wait { second.status.contains("已占用") }
        let client = try DirectoryClient(endpoint: URL(string: "http://127.0.0.1:8787")!)
        let session = try await client.signIn(email: "test@example.org", password: UUID().uuidString,
                                               name: "Local", platform: .mac, register: true)
        helper.stop()
        try await wait { !helper.running }
        helper.start()
        try await wait { helper.status.contains("运行中") }
        let snapshot = try await client.snapshot(session)
        precondition(snapshot.devices.count == 1)
        helper.stop()
        try await wait { !helper.running }
        print("Local helper: launch, collision, restart, persistence, stop passed")
    }
}

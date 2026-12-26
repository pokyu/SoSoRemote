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
        let password = UUID().uuidString
        let installation = UUID()
        let session = try await client.signIn(email: "test@example.org", password: password,
                                               name: "Local", platform: .mac, register: true, installation: installation)
        _ = try await client.rename(session.deviceID, name: "工作室", session: session)
        var mobile: [(AccountDevice.Platform, UUID, DirectorySession)] = []
        for platform in [AccountDevice.Platform.iPhone, .iPad] {
            let id = UUID()
            let login = try await client.signIn(email: "test@example.org", password: password,
                                        name: platform.rawValue, platform: platform, installation: id)
            mobile.append((platform, id, login))
        }
        helper.stop()
        try await wait { !helper.running }
        do {
            _ = try await client.snapshot(session)
            fatalError("Stopped helper restarted during sync")
        } catch LocalDirectory.Failure.unavailable {}
        helper.start()
        let snapshot = try await client.snapshot(session)
        precondition(snapshot.devices.count == 3)
        let renewed = try await client.signIn(email: "test@example.org", password: password,
                                              name: "Local", platform: .mac, installation: installation)
        precondition(renewed.deviceID != session.deviceID)
        for (platform, id, previous) in mobile {
            let login = try await client.signIn(email: "test@example.org", password: password,
                                                name: platform.rawValue, platform: platform, installation: id)
            precondition(login.deviceID != previous.deviceID)
            do {
                _ = try await client.snapshot(previous)
                fatalError("Previous mobile login remained valid")
            } catch DirectoryClient.Failure.status(401) {}
            let visible = try await client.snapshot(login).devices
            precondition(!visible.contains { $0.id == previous.deviceID || $0.id == session.deviceID })
            precondition(visible.contains { $0.id == login.deviceID && $0.platform == platform })
            precondition(visible.count == 3 && visible.contains { $0.id == renewed.deviceID && $0.name == "工作室" })
        }
        let devices = try await client.snapshot(renewed).devices
        precondition(devices.count == 3)
        precondition(devices.filter { $0.platform == .mac }.map(\.name) == ["工作室"])
        precondition(devices.contains { $0.platform == .iPhone } && devices.contains { $0.platform == .iPad })
        do {
            _ = try await client.snapshot(session)
            fatalError("Old login remained valid after reinstall login")
        } catch DirectoryClient.Failure.status(401) {}
        print("Mac, iPhone and iPad login rotation, deduplication and shared Mac alias passed")
        helper.stop()
        try await wait { !helper.running }
        print("Local helper: launch, collision, restart, persistence, stop passed")
    }
}

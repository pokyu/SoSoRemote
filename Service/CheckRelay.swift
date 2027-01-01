import CryptoKit
import Foundation
import Security
import Network
import os

private final class CountingSecrets: SecretStorage {
    private let backing = InMemorySecretStorage()
    private let reads = OSAllocatedUnfairLock(initialState: 0)
    var count: Int { reads.withLock { $0 } }
    func data(account: String) throws -> Data? {
        reads.withLock { $0 += 1 }
        return backing.data(account: account)
    }
    func set(_ data: Data?, account: String) throws { try backing.set(data, account:account) }
    func accounts() throws -> [String] { backing.accounts() }
}

enum RelayFixture {
    static let session = URLSession(configuration: .ephemeral, delegate: Trust(), delegateQueue: nil)

    static func trusted(_ trust: SecTrust) -> Bool {
        guard let bytes = try? Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])),
              let anchor = SecCertificateCreateWithData(nil, bytes as CFData) else { return false }
        return SecTrustSetAnchorCertificates(trust, [anchor] as CFArray) == errSecSuccess &&
               SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess &&
               SecTrustEvaluateWithError(trust, nil)
    }

    static func configure(_ tls: NWProtocolTLS.Options) {
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, reference, complete in
            let trust = sec_trust_copy_ref(reference).takeRetainedValue()
            complete(trusted(trust))
        }, .global())
    }

    private final class Trust: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            guard challenge.protectionSpace.host == "127.0.0.1",
                  let trust = challenge.protectionSpace.serverTrust,
                  trusted(trust)
            else { completionHandler(.cancelAuthenticationChallenge, nil); return }
            completionHandler(.useCredential, URLCredential(trust: trust))
        }
    }
}

#if !SOSO_STANDBY_TEST
@main struct CheckRelay {
    static func main() async throws {
        alarm(ProcessInfo.processInfo.environment["RELAY_IDLE_CHECK"] == "1" ? 120 : 35)
        let client = try DirectoryClient(endpoint: URL(string: CommandLine.arguments[1])!)
        let password = UUID().uuidString
        let mac = try await client.signIn(email: "test@example.org", password: password, name: "Mac",
                                          platform: .mac, register: true, invitation: readLine()!)
        let phone = try await client.signIn(email: "test@example.org", password: password, name: "Phone", platform: .iPhone)
        _ = try await client.snapshot(mac, heartbeat: true, hostname: "studio.local", responds: true)
        let host = try await client.resolve(mac.deviceID, session: phone)
        let initial = try await client.snapshot(phone)
        precondition(initial.devices.first { $0.id == mac.deviceID }?.relayStatus == .off)
        precondition(initial.devices.first { $0.id == phone.deviceID }?.relayStatus == nil)
        let direct = Task { try await client.answerNextTicket(session: mac) }
        do {
            _ = try await client.requestRelay(host, session: phone)
            fatalError("Implicit approval")
        } catch DirectoryClient.Failure.status(409) {}
        try await client.authorizeDial(host, session: phone)
        let receipt = try await direct.value
        precondition(receipt?.controllerID == phone.deviceID && receipt?.relayID == nil)

        let baseline = try await client.snapshot(phone)
        let waiting = Task { try await client.changes(phone, since: baseline.revision, wait: true) }
        let denied = Task {
            try await client.answerNextTicket(session: mac) { id in
                precondition(id == phone.deviceID)
                return false
            }
        }
        let listening = try await waiting.value
        precondition(listening?.devices.first { $0.id == mac.deviceID }?.relayStatus == .ready)
        do {
            _ = try await client.requestRelay(host, session: phone)
            fatalError("Denial ignored")
        } catch DirectoryClient.Failure.status(403) {}
        do {
            _ = try await denied.value
            fatalError("Unexpected grant")
        } catch DirectoryClient.Failure.status(403) {}

        let storage = InMemorySecretStorage()
        let trust = RelayTrust(storage: storage)
        let service = try await client.relayEndpoint()
        let macKey = try await trust.publicKey(service: service, session: mac)
        let phoneKey = try await trust.publicKey(service: service, session: phone)
        let restored = try await RelayTrust(storage: storage).publicKey(service: service, session: mac)
        precondition(macKey == restored && macKey != phoneKey)
        let counter = CountingSecrets()
        let cached = RelayTrust(storage:counter, reuse:true)
        let id = try await cached.publicKey(service:service, session:mac)
        try await cached.confirm(phoneKey,device:phone.deviceID,service:service,session:mac)
        let baselineReads = counter.count
        for _ in 0..<10 {
            let same = try await cached.publicKey(service:service, session:mac)
            precondition(id == same)
            try await cached.confirm(phoneKey,device:phone.deviceID,service:service,session:mac)
        }
        precondition(counter.count == baselineReads)
        await cached.clearSession()
        let reloaded = try await cached.publicKey(service:service, session:mac)
        try await cached.confirm(phoneKey,device:phone.deviceID,service:service,session:mac)
        precondition(reloaded == id && counter.count == baselineReads + 2)
        try await cached.retire(service:service, session:mac)
        let fresh = try await cached.publicKey(service:service, session:mac)
        precondition(fresh != id)
        print("Session cache passed: ten repeat checks, zero extra reads, reset and logout verified")
        let wrongKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        let missing = try await trust.verification(client, device: phone.deviceID, session: mac)
        precondition(missing == nil)
        let otherPassword = UUID().uuidString
        let outsider = try await client.signIn(email: "other@example.org", password: otherPassword, name: "Observer",
                                               platform: .mac, register: true, invitation: readLine()!)
        let suite = "SoSoRemote.mobile." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let firstURL = URL(string: CommandLine.arguments[1])!
        let secondURL = URL(string: CommandLine.arguments[1] + "/")!
        let otherClient = try DirectoryClient(endpoint: secondURL)
        for platform in [AccountDevice.Platform.iPhone, .iPad] {
            let old = try await client.signIn(email: "other@example.org", password: otherPassword,
                name: platform.rawValue, platform: platform,
                installation: DirectoryClient.installationID(for: firstURL, defaults: defaults))
            let name = "我的" + platform.rawValue
            _ = try await client.rename(old.deviceID, name: name, session: outsider)
            let current = try await otherClient.signIn(email: "other@example.org", password: otherPassword,
                name: "New", platform: platform,
                installation: DirectoryClient.installationID(for: secondURL, defaults: defaults))
            precondition(current.deviceID != old.deviceID)
            do {
                _ = try await client.snapshot(old)
                fatalError("Prior login still active")
            } catch DirectoryClient.Failure.status(401) {}
            let rows = try await client.snapshot(outsider).devices.filter { $0.platform == platform }
            precondition(rows.count == 1 && rows[0].id == current.deviceID && rows[0].name == name)
        }
        let registered = try await client.snapshot(outsider)
        precondition(registered.devices.count == 3)
        print("iPhone and iPad re-login retained names and replaced only the matching installation")
        do {
            _ = try await trust.verification(client, device: mac.deviceID, session: outsider)
            fatalError("Cross-account identity leak")
        } catch DirectoryClient.Failure.status(404) {}
        let fromPhone = try await trust.verification(client, device: mac.deviceID, session: phone)!
        let fromMac = try await trust.verification(client, device: phone.deviceID, session: mac)!
        precondition(fromMac.code == fromPhone.code && !fromPhone.trusted && !fromMac.trusted)
        try await trust.approve(fromMac, client: client, session: mac)
        do {
            _ = try await client.identity(wrongKey, for: mac.deviceID, session: mac)
            fatalError("Device replaced registered identity")
        } catch DirectoryClient.Failure.status(409) {}
        try await trust.confirm(wrongKey, device: mac.deviceID, service: service, session: phone)
        do {
            try await trust.confirm(macKey, device: mac.deviceID, service: service, session: phone)
            fatalError("Replaced an existing device identity")
        } catch SecureRelay.Failure.identity {}
        let mismatch = Task { try await client.answerNextTicket(session: mac) { $0 == phone.deviceID } }
        let badGrant = try await client.requestRelay(host, session: phone)
        let other = try await mismatch.value!
        let listener = Task {
            try await trust.open(client, grant: other, session: mac)
        }
        do {
            _ = try await trust.open(client, grant: badGrant, session: phone)
            fatalError("Mismatched host accepted")
        } catch SecureRelay.Failure.identity {}
        do {
            _ = try await listener.value
            fatalError("Unconfirmed viewer accepted")
        } catch {}
        try await trust.forget(device: mac.deviceID, service: service, session: phone)
        do {
            _ = try await trust.open(client, grant: badGrant, session: phone)
            fatalError("Forgotten pin accepted")
        } catch SecureRelay.Failure.identity {}
        try await trust.approve(fromPhone, client: client, session: phone)
        let trusted = try await trust.verification(client, device: mac.deviceID, session: phone)
        precondition(trusted?.trusted == true)
        print("Two-way comparison, local approval and key conflict passed")
        print("Untrusted peer rejected before desktop startup")

        #if SOSO_DESKTOP_TEST
        let offer = Task { try await client.answerNextTicket(session: mac) { $0 == phone.deviceID } }
        let request = try await client.requestRelay(host, session: phone)
        let accepted = try await offer.value!
        async let server = trust.open(client, grant: accepted, session: mac)
        async let viewer = trust.open(client, grant: request, session: phone)
        try await NativeDesktop.checkFrames(server, viewer)
        try await checkLoopback(client: client, trust: trust, mac: mac, phone: phone, host: host)
        #endif

        let approved = Task { try await client.answerNextTicket(session: mac) { $0 == phone.deviceID } }
        let grant = try await client.requestRelay(host, session: phone)
        let answer = try await approved.value
        precondition(grant.relayID != nil && grant.relayID == answer?.relayID)
        async let desktop = trust.open(client, grant: answer!, session: mac)
        async let mobile = trust.open(client, grant: grant, session: phone)
        let (a,b) = try await (desktop, mobile)
        defer { a.close(); b.close() }
        let inUse = try await client.snapshot(phone)
        precondition(inUse.devices.first { $0.id == mac.deviceID }?.relayStatus == .busy)
        print("Relay status off, ready notification and busy passed")
        do {
            _ = try await client.openRelay(grant, session: phone)
            fatalError("Replayed grant accepted")
        } catch URLError.badServerResponse {}
        let frame = Data((0..<262144).map { UInt8(truncatingIfNeeded: $0) })
        let input = Data("中文输入".utf8)
        async let sendFrame: Void = a.write(frame)
        try await b.write(input)
        var received = Data()
        while received.count < frame.count { received.append(try await b.read()) }
        try await sendFrame
        precondition(received == frame)
        received.removeAll()
        while received.count < input.count { received.append(try await a.read()) }
        precondition(received == input)
        #if SOSO_DESKTOP_TEST
        let buffered = RelayDesktopConnection(b)
        try await buffered.connect()
        if ProcessInfo.processInfo.environment["RELAY_LOAD_CHECK"] == "1" {
            for mode in [false, true, true, false, false, true] {
                try await checkRelayLoad(sender: a, viewer: buffered, probe: b.loadProbe, grouped: mode)
            }
        }
        let large = Data(repeating: 0x5a, count: 3 * 1024 * 1024) + frame
        async let transfer: Void = a.write(large)
        try await Task.sleep(for: .milliseconds(150))
        let drained = try await buffered.read(exactly: large.count)
        try await transfer
        precondition(drained == large)
        try await a.write(Data([1,2,3]))
        let partial = Task { try await buffered.read(exactly: 4) }
        #endif
        try await client.remove(phone.deviceID, session: mac)
        let start = ContinuousClock.now
        #if SOSO_DESKTOP_TEST
        try await checkTruncation(partial, buffered)
        let streams = [a]
        #else
        let streams = [a,b]
        #endif
        for stream in streams {
            do { _ = try await stream.read(); fatalError("Stream still active") }
            catch { precondition(start.duration(to: .now) < .seconds(3)) }
        }
        let afterRemoval = try await client.snapshot(mac)
        precondition(afterRemoval.devices.first { $0.id == mac.deviceID }?.relayStatus == .off)
        print("Native duplex bytes and live disconnect passed")
        do {
            _ = try await client.snapshot(phone)
            fatalError("Removed phone retained access")
        } catch DirectoryClient.Failure.status(401) {}
        do {
            _ = try await trust.verification(client, device: phone.deviceID, session: mac)
            fatalError("Removed device identity available")
        } catch DirectoryClient.Failure.status(404) {}
        let count = storage.accounts().count
        try await trust.retire(service: service, session: phone)
        precondition(storage.accounts().count == count - 2)
        let preserved = try await trust.publicKey(service: service, session: mac)
        precondition(preserved == macKey)
        try await trust.forget(device: phone.deviceID, service: service, session: mac)
        precondition(storage.accounts().count == count - 3)
        print("Scoped local identity and removed peer cleanup passed")
        print("Native relay opt-in, direct fallback, denial, approval and revocation passed")
    }
}
#endif

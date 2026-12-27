import CryptoKit
import Foundation

extension DirectoryClient {
    /// Both identity keys must come from local trust state, never from the relay handshake.
    fileprivate func openSecureRelay(_ grant: AcceptedConnection, session: DirectorySession,
                         identity: Curve25519.Signing.PrivateKey,
                         trustedPeer: Curve25519.Signing.PublicKey) async throws -> SecureRelay {
        let raw = try await openRelay(grant, session: session)
        let timer = Task {
            try await Task.sleep(for: .seconds(10))
            try Task.checkCancellation()
            raw.close()
        }
        defer { timer.cancel() }
        do {
            return try await SecureRelay.authenticate(raw, grant, session, identity, trustedPeer)
        } catch {
            raw.close()
            throw error
        }
    }
}

actor SecureRelay {
    enum Failure: Error { case identity, invalidRecord, closed }
    #if SOSO_DESKTOP_TEST
    nonisolated var loadProbe: RelayStream { raw }
    #endif
    private let raw: RelayStream
    private let outbound: SymmetricKey
    private let inbound: SymmetricKey
    private var sent: UInt64 = 0
    private var received: UInt64 = 0
    private var pending: Data
    private var reading = false
    private var failed = false
    private var keepalive: Task<Void, Never>?
    private var lastWrite = ContinuousClock.now
    private var lastRead = ContinuousClock.now
    #if SOSO_RELAY_TEST
    private(set) var idleRecords = 0
    #endif
    private static let maxPayload = 64 * 1024
    private static let ready = Data("SoSoRemote ready v1".utf8)

    private init(_ raw: RelayStream, outbound: SymmetricKey, inbound: SymmetricKey, pending: Data) {
        self.raw = raw
        self.outbound = outbound
        self.inbound = inbound
        self.pending = pending
    }

    fileprivate static func authenticate(_ raw: RelayStream, _ grant: DirectoryClient.AcceptedConnection,
                                         _ session: DirectorySession, _ identity: Curve25519.Signing.PrivateKey,
                                         _ peer: Curve25519.Signing.PublicKey) async throws -> SecureRelay {
        guard let id = grant.relayID, peer.rawRepresentation != identity.publicKey.rawRepresentation
        else { throw Failure.identity }
        let host = session.deviceID == grant.hostID
        let local = Curve25519.KeyAgreement.PrivateKey()
        let own = local.publicKey.rawRepresentation
        try await raw.write(own)
        var buffer = Data()
        while buffer.count < 32 { buffer.append(try await raw.read()) }
        let remote = Data(buffer.prefix(32))
        buffer.removeFirst(32)
        let context = [session.accountID, id, grant.generation, grant.hostID, grant.controllerID]
            .map(\.uuidString).joined(separator: "/")
        var transcript = Data("SoSoRemote/1/\(context)".utf8)
        let me = identity.publicKey.rawRepresentation
        transcript.append(host ? me : peer.rawRepresentation)
        transcript.append(host ? peer.rawRepresentation : me)
        transcript.append(host ? own : remote)
        transcript.append(host ? remote : own)
        try await raw.write(identity.signature(for: transcript + [host ? 0 : 1]))
        while buffer.count < 64 { buffer.append(try await raw.read()) }
        guard peer.isValidSignature(buffer.prefix(64), for: transcript + [host ? 1 : 0])
        else { throw Failure.identity }
        buffer.removeFirst(64)
        let secret = try local.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: remote))
        let salt = Data(SHA256.hash(data: transcript))
        func key(fromHost: Bool) -> SymmetricKey {
            secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt,
                sharedInfo: Data((fromHost ? "host-to-viewer" : "viewer-to-host").utf8), outputByteCount: 32)
        }
        let secure = SecureRelay(raw, outbound: key(fromHost: host), inbound: key(fromHost: !host),
                                 pending: Data(buffer))
        try await secure.write(ready)
        guard try await secure.read() == ready else { throw Failure.invalidRecord }
        if await raw.supportsKeepalive { await secure.startKeepalive() }
        return secure
    }

    // Both TLS legs need traffic, including when only one peer is sending
    // real data. Never pass an authenticated empty record to the RFB parser.
    private func startKeepalive() {
        keepalive = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(15))
                    guard let self, try await self.tick() else { return }
                }
            } catch { return }
        }
    }

    private func tick() async throws -> Bool {
        guard !failed else { return false }
        let now = ContinuousClock.now
        guard now - lastRead < .seconds(60) else {
            failed = true
            close()
            return false
        }
        if now - lastWrite >= .seconds(15) {
            try await transmit(Data())
        }
        return true
    }

    nonisolated func close() { raw.close() }
    deinit { keepalive?.cancel(); raw.close() }

    private func nonce(_ index: UInt64) throws -> ChaChaPoly.Nonce {
        guard index < UInt64.max else { throw Failure.invalidRecord }
        var bytes = Data(repeating: 0, count: 4)
        withUnsafeBytes(of: index.bigEndian) { bytes.append(contentsOf: $0) }
        return try ChaChaPoly.Nonce(data: bytes)
    }

    func write(_ data: Data, prefix: Data? = nil) async throws {
        guard !data.isEmpty else { return }
        try await transmit(data, prefix: prefix)
    }

    private func transmit(_ data: Data, prefix: Data? = nil) async throws {
        guard !failed else { throw Failure.closed }
        do {
            // Four length bytes and a 16-byte tag per record, including idle records.
            let records = max(1, (data.count + Self.maxPayload - 1) / Self.maxPayload)
            var packet = Data(capacity: data.count + records * 20)
            func appendRecord(_ part: Data) throws {
                let header = withUnsafeBytes(of: UInt32(part.count).bigEndian) { Data($0) }
                let sealed = try ChaChaPoly.seal(part, using: outbound, nonce: nonce(sent), authenticating: header)
                sent += 1
                packet.append(header)
                // The receiver derives the 12-byte nonce from its record counter.
                packet.append(sealed.combined.dropFirst(12))
            }
            if let prefix { try appendRecord(prefix) }
            var rest = data[...]
            repeat {
                let part = rest.prefix(Self.maxPayload)
                try appendRecord(part)
                rest = rest.dropFirst(part.count)
            } while !rest.isEmpty
            lastWrite = .now
            try await raw.write(packet)
        } catch {
            failed = true
            close()
            throw error
        }
    }

    func read() async throws -> Data {
        guard !failed, !reading else { throw Failure.closed }
        reading = true
        defer { reading = false }
        do {
            while true {
                try Task.checkCancellation()
                if pending.isEmpty { pending = try await raw.read() }
                while pending.count < 4 { pending.append(try await raw.read()) }
                let length = pending.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
                guard (0...Self.maxPayload).contains(length) else { throw Failure.invalidRecord }
                let size = 4 + length + 16
                // Wait only for the remainder of this record. Small input events
                // never wait for the next record or a full video-sized buffer.
                while pending.count < size { pending.append(try await raw.read()) }
                let record = pending.prefix(size)
                let header = record.prefix(4)
                let sealed = try ChaChaPoly.SealedBox(nonce: nonce(received),
                    ciphertext: record.dropFirst(4).prefix(length), tag: record.suffix(16))
                let clear = try ChaChaPoly.open(sealed, using: inbound, authenticating: header)
                received += 1
                pending.removeFirst(size)
                lastRead = .now
                if !clear.isEmpty { return clear }
                #if SOSO_RELAY_TEST
                idleRecords += 1
                #endif
            }
        } catch {
            failed = true
            close()
            throw error
        }
    }
}

/// Local pins are scoped to a service, account and installation. Never replace a changed key.
actor RelayTrust {
    #if SOSO_DESKTOP_LAB
    static let shared = RelayTrust(storage: InMemorySecretStorage())
    #else
    static let shared = RelayTrust(storage: KeychainStorage(service: "dev.pokyu.sosoremote.relay.v1",
                                                          synchronizes: false, accessibility: .whenUnlocked))
    #endif
    private let storage: any SecretStorage
    // This actor owns all mutations. Cache only successful reads for the
    // Internet app. Account, installation and service are part of each name.
    private let reuse: Bool
    private var identities = [String: Curve25519.Signing.PrivateKey]()
    private var pins = [String: Data]()
    init(storage: any SecretStorage, reuse: Bool = DirectoryClient.internetOnly) {
        self.storage = storage
        self.reuse = reuse
    }

    func clearSession() {
        identities.removeAll()
        pins.removeAll()
    }

    private func savedPin(_ name: String) throws -> Data? {
        if let value = pins[name] { return value }
        let value = try storage.data(account: name)
        if reuse, let value { pins[name] = value }
        return value
    }

    private func scope(_ service: URL, _ session: DirectorySession) -> String {
        "\(service.absoluteString)/\(session.accountID)/\(session.deviceID)"
    }

    private func key(_ scope: String) throws -> Curve25519.Signing.PrivateKey {
        if let cached = identities[scope] { return cached }
        if let saved = try storage.data(account: scope) {
            let loaded = try Curve25519.Signing.PrivateKey(rawRepresentation: saved)
            if reuse { identities[scope] = loaded }
            return loaded
        }
        let created = Curve25519.Signing.PrivateKey()
        try storage.set(created.rawRepresentation, account: scope)
        if reuse { identities[scope] = created }
        return created
    }

    func publicKey(service: URL, session: DirectorySession) throws -> Data {
        try key(scope(service, session)).publicKey.rawRepresentation
    }

    func confirm(_ verifiedKey: Data, device: UUID, service: URL, session: DirectorySession) throws {
        let name = scope(service, session)
        _ = try Curve25519.Signing.PublicKey(rawRepresentation: verifiedKey)
        guard device != session.deviceID, try key(name).publicKey.rawRepresentation != verifiedKey
        else { throw SecureRelay.Failure.identity }
        let pin = "\(name)/\(device)"
        if let saved = try savedPin(pin) {
            guard saved == verifiedKey else { throw SecureRelay.Failure.identity }
            return
        }
        try storage.set(verifiedKey, account: pin)
        if reuse { pins[pin] = verifiedKey }
    }

    // The account service only returns active device keys owned by this account.
    // Pin on first use for the Internet app. A user block survives reconnects.
    func allowDesktop(_ client: DirectoryClient, device: UUID, session: DirectorySession) async throws -> Bool {
        guard let check = try await verification(client, device:device, session:session) else { return false }
        if check.trusted { return true }
        guard DirectoryClient.internetOnly else { return false }
        try Task.checkCancellation()
        let name = scope(check.service, session)
        guard try storage.data(account: "\(name)/blocked/\(device)") == nil else { return false }
        try confirm(check.key, device:device, service:check.service, session:session)
        return true
    }

    func block(device: UUID, service: URL, session: DirectorySession) throws {
        try storage.set(Data([1]), account: "\(scope(service,session))/blocked/\(device)")
        try forget(device:device, service:service, session:session)
    }

    func forget(device: UUID, service: URL, session: DirectorySession) throws {
        let pin = "\(scope(service, session))/\(device)"
        pins[pin] = nil
        try storage.set(nil, account: pin)
    }

    func retire(service: URL, session: DirectorySession) throws {
        let name = scope(service, session)
        identities[name] = nil
        pins = pins.filter { !$0.key.hasPrefix(name + "/") }
        try storage.set(nil, account: name)
        for item in try storage.accounts() where item.hasPrefix(name + "/") {
            try storage.set(nil, account: item)
        }
    }

    func open(_ client: DirectoryClient, grant: DirectoryClient.AcceptedConnection,
              session: DirectorySession) async throws -> SecureRelay {
        let name = scope(try await client.relayEndpoint(), session)
        let device = grant.hostID == session.deviceID ? grant.controllerID : grant.hostID
        let pin = "\(name)/\(device)"
        guard let saved = try savedPin(pin) else { throw SecureRelay.Failure.identity }
        let stream = try await client.openSecureRelay(grant, session: session, identity: key(name),
                                                      trustedPeer: .init(rawRepresentation: saved))
        do {
            guard try savedPin(pin) == saved else { throw SecureRelay.Failure.identity }
            return stream
        } catch {
            stream.close()
            throw error
        }
    }
}

public struct DeviceVerification: Sendable, Equatable {
    public let code: String
    public let trusted: Bool
    fileprivate let account: UUID
    fileprivate let local: UUID
    fileprivate let peer: UUID
    fileprivate let service: URL
    fileprivate let key: Data
}

extension RelayTrust {
    func verification(_ client: DirectoryClient, device: UUID, session: DirectorySession) async throws -> DeviceVerification? {
        let service = try await client.relayEndpoint()
        let local = try publicKey(service: service, session: session)
        guard let remote = try await client.identity(local, for: device, session: session) else { return nil }
        guard local != remote, session.deviceID != device else { throw SecureRelay.Failure.identity }
        let pin = try savedPin("\(scope(service, session))/\(device)")
        guard pin == nil || pin == remote else { throw SecureRelay.Failure.identity }
        var input = Data("SoSoRemote/verify/1/\(session.accountID)".utf8)
        for (id, bytes) in [(session.deviceID, local), (device, remote)].sorted(by: { $0.0.uuidString < $1.0.uuidString }) {
            input.append(Data(id.uuidString.utf8))
            input.append(bytes)
        }
        let digest = SHA256.hash(data: input).prefix(10).map { String(format: "%02X", $0) }
        let code = stride(from: 0, to: 10, by: 2).map { digest[$0] + digest[$0 + 1] }.joined(separator: " ")
        return DeviceVerification(code: code, trusted: pin != nil, account: session.accountID,
                                  local: session.deviceID, peer: device, service: service, key: remote)
    }

    func approve(_ check: DeviceVerification, client: DirectoryClient, session: DirectorySession) async throws {
        guard check.account == session.accountID, check.local == session.deviceID,
              try await verification(client, device: check.peer, session: session) == check
        else { throw SecureRelay.Failure.identity }
        try Task.checkCancellation()
        try confirm(check.key, device: check.peer, service: check.service, session: session)
        try storage.set(nil, account: "\(scope(check.service,session))/blocked/\(check.peer)")
    }
}

extension DirectoryClient {
    public static func clearRelaySessionCache() async {
        await RelayTrust.shared.clearSession()
    }

    public func publishIdentity(session: DirectorySession) async throws {
        let local = try await RelayTrust.shared.publicKey(service: relayEndpoint(), session: session)
        guard try await identity(local, for: session.deviceID, session: session) == local
        else { throw SecureRelay.Failure.identity }
    }

    public func allowDesktop(_ device: UUID, session: DirectorySession) async throws -> Bool {
        try await RelayTrust.shared.allowDesktop(self, device:device, session:session)
    }

    public func blockDesktop(_ device: UUID, session: DirectorySession) async throws {
        try await RelayTrust.shared.block(device:device, service:relayEndpoint(), session:session)
    }

    public func verifyDevice(_ device: UUID, session: DirectorySession) async throws -> DeviceVerification? {
        try await RelayTrust.shared.verification(self, device: device, session: session)
    }

    public func trustDevice(_ check: DeviceVerification, session: DirectorySession) async throws {
        try await RelayTrust.shared.approve(check, client: self, session: session)
    }

    public func retireRelayIdentity(session: DirectorySession) async throws {
        try await RelayTrust.shared.retire(service: relayEndpoint(), session: session)
    }

    public func forgetDeviceTrust(_ device: UUID, session: DirectorySession) async throws {
        try await RelayTrust.shared.forget(device: device, service: relayEndpoint(), session: session)
    }
}

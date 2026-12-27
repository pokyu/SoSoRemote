import Foundation
import Network
import Security
import CryptoKit

#if os(macOS)
enum LocalRelayOrigin {
    static func configuration(root: URL) -> (NWEndpoint.Port,Data)? {
        func read(_ file: String) -> Data? {
            let url = root.appendingPathComponent(file)
            guard let attributes = try? FileManager.default.attributesOfItem(atPath:url.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
                  let mode = attributes[.posixPermissions] as? NSNumber, mode.intValue & 0o077 == 0,
                  let size = attributes[.size] as? NSNumber, size.intValue < 16384 else { return nil }
            return try? Data(contentsOf:url)
        }
        guard let bytes = read("origin-port"), let text = String(data:bytes,encoding:.utf8),
              let number = UInt16(text), number > 1023, let port = NWEndpoint.Port(rawValue:number),
              let pem = read("origin-cert.pem"), let string = String(data:pem,encoding:.utf8),
              let cert = Data(base64Encoded:string.split(separator:"\n").filter { !$0.hasPrefix("---") }.joined()),
              SecCertificateCreateWithData(nil,cert as CFData) != nil else { return nil }
        return (port,cert)
    }

    static func connect(port: NWEndpoint.Port, certificate: Data) async throws -> NWConnection {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions,"localhost")
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions,{ _,ref,finish in
            let trust = sec_trust_copy_ref(ref).takeRetainedValue()
            guard let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first,
                  SecCertificateCopyData(leaf) as Data == certificate,
                  SecTrustSetPolicies(trust,SecPolicyCreateSSL(true,"localhost" as CFString)) == errSecSuccess,
                  SecTrustSetAnchorCertificates(trust,[leaf] as CFArray) == errSecSuccess,
                  SecTrustSetAnchorCertificatesOnly(trust,true) == errSecSuccess else { finish(false); return }
            finish(SecTrustEvaluateWithError(trust,nil))
        },.global())
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let connection = NWConnection(host:"127.0.0.1",port:port,using:NWParameters(tls:tls,tcp:tcp))
        let (events,sender) = AsyncStream<Bool>.makeStream()
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: sender.yield(true)
            case .failed,.cancelled,.waiting: sender.yield(false)
            default: return
            }
            sender.finish()
        }
        connection.start(queue:.global(qos:.userInitiated))
        let timeout = Task {
            try await Task.sleep(for:.milliseconds(900))
            sender.finish()
        }
        defer { timeout.cancel(); connection.stateUpdateHandler = nil }
        var states = events.makeAsyncIterator()
        guard await states.next() == true, !Task.isCancelled else {
            connection.cancel()
            throw URLError(.cannotConnectToHost)
        }
        return connection
    }
}
#endif

extension DirectoryClient {
    func openRelay(_ grant: AcceptedConnection, session: DirectorySession) async throws -> RelayStream {
        let url = try await relayEndpoint()
        guard let id = grant.relayID, grant.controllerID != grant.hostID,
              [grant.controllerID, grant.hostID].contains(session.deviceID),
              session.token.wholeMatch(of: /[A-Za-z0-9_-]{43}/) != nil,
              let host = url.host, host.wholeMatch(of: /[A-Za-z0-9.-]+/) != nil,
              let number = UInt16(exactly: url.port ?? 443), number > 0,
              let port = NWEndpoint.Port(rawValue: number)
        else { throw URLError(.badURL) }

        #if os(macOS)
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/SoSoRemoteServer")
        #if SOSO_DESKTOP_LAB
        // Only one side of the fixture may take the short path.
        let useOrigin = grant.controllerID == session.deviceID && ProcessInfo.processInfo.environment["LAB_PUBLIC_ONLY"] != "1"
        #else
        let useOrigin = true
        #endif
        if Self.internetOnly, useOrigin, host == "remote.sosobase.com", number == 443,
           let digest = grant.originCertificateSHA256,
           let (localPort, cert) = LocalRelayOrigin.configuration(root:root),
           Data(SHA256.hash(data:cert)).base64EncodedString() == digest,
           let connected = try? await LocalRelayOrigin.connect(port:localPort,certificate:cert) {
            #if SOSO_DESKTOP_LAB
            print("Controller connected to authenticated local relay origin")
            #endif
            return try await upgradeRelay(connected,authority:"localhost",token:session.token,id:id)
        }
        #endif
        try Task.checkCancellation()
        if Self.internetOnly {
            var request = URLRequest(url: URL(string: "wss://" + host + "/v1/relay")!)
            request.setValue("Bearer " + session.token, forHTTPHeaderField: "Authorization")
            request.setValue(id.uuidString.lowercased(), forHTTPHeaderField: "X-Relay-ID")
            let socket = Self.transport.webSocketTask(with: request)
            socket.maximumMessageSize = 262144
            socket.resume()
            let stream = RelayStream(socket)
            let timeout = Task {
                try await Task.sleep(for: .seconds(14))
                stream.close()
            }
            defer { timeout.cancel() }
            do {
                guard try await stream.read() == Data([1]) else { throw URLError(.badServerResponse) }
                return stream
            } catch {
                stream.close()
                throw error
            }
        }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let tls = NWProtocolTLS.Options()
        #if SOSO_RELAY_TEST
        RelayFixture.configure(tls)
        #endif
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: NWParameters(tls: tls, tcp: tcp))
        connection.start(queue: .global(qos: .userInitiated))
        let authority = number == 443 ? host : "\(host):\(number)"
        return try await upgradeRelay(connection,authority:authority,token:session.token,id:id)
    }

    private func upgradeRelay(_ connection: NWConnection, authority: String, token: String, id: UUID) async throws -> RelayStream {
        let stream = RelayStream(connection)
        let request = ["GET /v1/relay HTTP/1.1", "Host: \(authority)", "Connection: Upgrade",
                       "Upgrade: sosoremote-v1", "X-Relay-Keepalive: 1", "Authorization: Bearer \(token)",
                       "X-Relay-ID: \(id.uuidString.lowercased())", "", ""].joined(separator: "\r\n")
        let timer = Task {
            try await Task.sleep(for: .seconds(14))
            try Task.checkCancellation()
            connection.cancel()
        }
        defer { timer.cancel() }
        do {
            try await stream.write(Data(request.utf8))
            try await stream.upgrade()
            try Task.checkCancellation()
            return stream
        } catch {
            connection.cancel()
            throw error
        }
    }
}

/// Ordered bytes with one reader. Network.framework queues sends in submission order. Cancellation closes both directions.
actor RelayStream {
    private let connection: NWConnection?
    private let socket: URLSessionWebSocketTask?
    private(set) var supportsKeepalive = false
    private var pending = Data()
    private var reading = false

    init(_ connection: NWConnection) {
        self.connection = connection
        socket = nil
    }
    fileprivate init(_ socket: URLSessionWebSocketTask) {
        self.socket = socket
        connection = nil
        supportsKeepalive = true
    }
    deinit { connection?.cancel(); socket?.cancel() }
    public nonisolated func close() { connection?.cancel(); socket?.cancel() }

    func upgrade() async throws {
        var data = Data()
        while true {
            data.append(try await read())
            guard let boundary = data.range(of: Data("\r\n\r\n".utf8)) else {
                guard data.count < 8192 else { throw URLError(.badServerResponse) }
                continue
            }
            guard boundary.upperBound <= 8192,
                  let header = String(data: data[..<boundary.lowerBound], encoding: .ascii)
            else { throw URLError(.badServerResponse) }
            let lines = header.lowercased().components(separatedBy: "\r\n")
            let fields = lines.dropFirst().map { $0.split(separator: ":", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespaces)
            }}
            guard lines.first?.split(separator: " ").prefix(2) == ["http/1.1", "101"],
                  fields.contains(["connection", "upgrade"]), fields.contains(["upgrade", "sosoremote-v1"])
            else { throw URLError(.badServerResponse) }
            supportsKeepalive = fields.contains(["x-relay-keepalive", "1"])
            pending = Data(data[boundary.upperBound...])
            return
        }
    }

    #if SOSO_DESKTOP_TEST
    private(set) var receiveCount = 0
    private var expandedReads = false
    func setExpandedReads(_ enabled: Bool) { expandedReads = enabled }
    #endif

    func read() async throws -> Data {
        guard !reading else { throw URLError(.cannotLoadFromNetwork) }
        reading = true
        defer { reading = false }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            if let socket {
                guard case let .data(bytes) = try await socket.receive(), !bytes.isEmpty
                else { throw URLError(.badServerResponse) }
                return bytes
            }
            guard let connection else { throw URLError(.networkConnectionLost) }
            if !pending.isEmpty {
                defer { pending = Data() }
                return pending
            }
            #if SOSO_DESKTOP_TEST
            receiveCount += 1
            let size = expandedReads ? 65556 : 65536
            #else
            let size = 65536
            #endif
            return try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: size) { data, _, _, error in
                    if let data, !data.isEmpty { continuation.resume(returning: data) }
                    else if let error { continuation.resume(throwing: error) }
                    else { continuation.resume(throwing: URLError(.networkConnectionLost)) }
                }
            }
        } onCancel: { close() }
    }

    public func write(_ data: Data) async throws {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            if let socket {
                try await socket.send(.data(data))
                return
            }
            guard let connection else { throw URLError(.networkConnectionLost) }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connection.send(content: data, completion: .contentProcessed { error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume() }
                })
            }
        } onCancel: { close() }
    }
}

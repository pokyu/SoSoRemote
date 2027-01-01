import Foundation
#if os(macOS)
import Security

// A local profile pins a single self-signed leaf only inside the LAN edition.
public struct MacLANProfile: Codable, Sendable {
    public let host: String
    public let certificate: Data
    public var address: String { "https://" + host + ":47871" }
    public static var enabled: Bool {
        #if SOSO_LAN_TEST
        true
        #else
        Bundle.main.bundleIdentifier == "dev.pokyu.sosoremote.lan"
        #endif
    }
    public static var root: URL {
        #if SOSO_LAN_TEST
        return URL(fileURLWithPath: ProcessInfo.processInfo.environment["LAN_CHECK_ROOT"]!)
        #else
        return URL.applicationSupportDirectory.appendingPathComponent("dev.pokyu.sosoremote.lan")
        #endif
    }
    public static var file: URL { root.appendingPathComponent("SoSoRemote-LAN.json") }
    public static var current: Self? {
        guard enabled, let data = try? Data(contentsOf: file) else { return nil }
        return try? validated(data)
    }
    public static func validated(_ data: Data) throws -> Self {
        guard data.count < 16384 else { throw DirectoryClient.Failure.invalidEndpoint }
        let profile = try JSONDecoder().decode(Self.self, from: data)
        let localName = profile.host.wholeMatch(of: /[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.local/) != nil
        #if SOSO_LAN_TEST
        let valid = localName || profile.host == "127.0.0.1"
        #else
        let valid = localName
        #endif
        guard valid, SecCertificateCreateWithData(nil, profile.certificate as CFData) != nil
        else { throw DirectoryClient.Failure.invalidEndpoint }
        return profile
    }
}
#endif

public struct DirectorySession: Codable, Sendable {
    public let accountID: UUID
    public let deviceID: UUID
    public let token: String
}

public struct DirectoryClient: Sendable {
    public enum Failure: Error { case invalidEndpoint, status(Int), wrongAccount }
    private let endpoint: URL

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        #if os(macOS)
        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let space = challenge.protectionSpace
            guard MacLANProfile.enabled, space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  space.port == 47871 else { return completionHandler(.performDefaultHandling, nil) }
            guard let profile = MacLANProfile.current, space.host.lowercased() == profile.host,
                  let trust = space.serverTrust,
                  let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first,
                  SecCertificateCopyData(leaf) as Data == profile.certificate,
                  SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, profile.host as CFString)) == errSecSuccess,
                  SecTrustSetAnchorCertificates(trust, [leaf] as CFArray) == errSecSuccess,
                  SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
                  SecTrustEvaluateWithError(trust, nil)
            else { return completionHandler(.cancelAuthenticationChallenge, nil) }
            completionHandler(.useCredential, URLCredential(trust: trust))
        }
        #endif

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    public static func loginEndpoint(_ address: String) throws -> URL {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw Failure.invalidEndpoint
        }
        #if os(iOS) && !targetEnvironment(simulator)
        guard url.scheme == "https" else { throw Failure.invalidEndpoint }
        #endif
        return url
    }

    /// The request URL stays untouched. Only equivalent service spellings
    /// share the random registration identifier. Paths remain case sensitive.
    @MainActor
    public static func installationID(for service: URL, defaults: UserDefaults = .standard) throws -> UUID {
        let normalized = try normalizedInstallationService(service)
        let prefix = "directory.installation."
        let key = prefix + normalized
        if let existing = defaults.string(forKey: key).flatMap(UUID.init(uuidString:)) { return existing }

        // Older releases used the literal address. Prefer the exact previous
        // spelling when multiple legacy entries refer to one service.
        let literal = prefix + service.absoluteString
        let legacy = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) }
        for candidate in [literal] + legacy.sorted() {
            guard let value = defaults.string(forKey: candidate).flatMap(UUID.init(uuidString:)),
                  let previous = URL(string: String(candidate.dropFirst(prefix.count))),
                  let previousKey = try? normalizedInstallationService(previous),
                  previousKey == normalized else { continue }
            defaults.set(value.uuidString, forKey: key)
            return value
        }
        let fresh = UUID()
        defaults.set(fresh.uuidString, forKey: key)
        return fresh
    }

    private static func normalizedInstallationService(_ service: URL) throws -> String {
        _ = try DirectoryClient(endpoint: service)
        guard var parts = URLComponents(url: service, resolvingAgainstBaseURL: false),
              let host = parts.host else { throw Failure.invalidEndpoint }
        parts.host = host.lowercased()
        if (parts.scheme == "https" && parts.port == 443) || (parts.scheme == "http" && parts.port == 80) {
            parts.port = nil
        }
        if parts.percentEncodedPath.hasSuffix("/") && !parts.percentEncodedPath.hasSuffix("//") {
            parts.percentEncodedPath.removeLast()
        }
        guard let normalized = parts.string else { throw Failure.invalidEndpoint }
        return normalized
    }

    private let beforeRequest: (@Sendable () async throws -> Void)?

    public static var internetOnly: Bool {
        #if os(iOS)
        Bundle.main.object(forInfoDictionaryKey:"SoSoRemoteDirectoryURL") as? String == "https://remote.sosobase.com"
        #else
        Bundle.main.bundleIdentifier == "dev.pokyu.sosoremote.internet"
        #endif
    }

    public static var internetPreset: URL? {
        guard internetOnly,
              let value = Bundle.main.object(forInfoDictionaryKey: "SoSoRemoteDirectoryURL") as? String,
              let url = URL(string: value), (try? Self(endpoint: url)) != nil else { return nil }
        return url
    }

    /// Restore a legacy spelling of this exact service, never migrate a login to another origin.
    public static func restoredInternetEndpoint(_ saved: URL) -> URL? {
        guard let preset = internetPreset,
              let parts = URLComponents(url: saved, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              parts.percentEncodedPath.isEmpty || parts.percentEncodedPath == "/",
              parts.percentEncodedHost?.lowercased() == preset.host?.lowercased(),
              (parts.port ?? 443) == (preset.port ?? 443) else { return nil }
        return preset
    }

    /// Relay identities and device blocks are scoped to the literal API URL.
    /// A leading case or explicit port change must never silently start a fresh identity.
    public static func canReuseInternetIdentity(_ previous:URL) -> Bool {
        guard let current = restoredInternetEndpoint(previous) else { return false }
        return current.appendingPathComponent("v1").absoluteString == previous.appendingPathComponent("v1").absoluteString
    }

    public init(endpoint: URL, beforeRequest: (@Sendable () async throws -> Void)? = nil) throws {
        #if os(macOS)
        if MacLANProfile.enabled {
            guard let profile = MacLANProfile.current, endpoint.absoluteString == profile.address
            else { throw Failure.invalidEndpoint }
        }
        #endif
        if Self.internetOnly {
            guard let preset = Bundle.main.object(forInfoDictionaryKey: "SoSoRemoteDirectoryURL") as? String,
                  endpoint.absoluteString == preset, endpoint.scheme == "https", endpoint.path.isEmpty else { throw Failure.invalidEndpoint }
        }
        self.beforeRequest = beforeRequest
        guard let host = endpoint.host, !host.isEmpty, endpoint.user == nil, endpoint.password == nil,
              endpoint.query == nil, endpoint.fragment == nil,
              endpoint.scheme == "https" || (endpoint.scheme == "http" && host == "127.0.0.1")
        else { throw Failure.invalidEndpoint }
        self.endpoint = endpoint.appendingPathComponent("v1")
    }

    #if SOSO_RELAY_TEST
    static let transport = RelayFixture.session
    #else
    static let transport: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    #endif

    func relayEndpoint() async throws -> URL {
        try await beforeRequest?()
        try Task.checkCancellation()
        guard endpoint.scheme == "https", endpoint.path == "/v1" else { throw Failure.invalidEndpoint }
        return endpoint
    }

    private func request<T: Decodable>(_ path: String, method: String, session: DirectorySession? = nil,
                                       body: Data? = nil, revision: UInt64? = nil, wait: Bool = false, allowRelay: Bool = false) async throws -> T {
        try await beforeRequest?()
        try Task.checkCancellation()
        var req = URLRequest(url: endpoint.appendingPathComponent(path))
        req.httpMethod = method
        req.httpBody = body
        if let revision { req.setValue(String(revision), forHTTPHeaderField: "X-Directory-Revision") }
        if wait, revision != nil { req.setValue("wait=8", forHTTPHeaderField: "Prefer") }
        if allowRelay { req.setValue("relay", forHTTPHeaderField: "Prefer") }
        if body != nil { req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let session { req.setValue("Bearer " + session.token, forHTTPHeaderField: "Authorization") }
        let (data, response) = try await Self.transport.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw Failure.status(code) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(T.self, from: data)
    }

    /// Check the directory protocol without submitting any account data.
    func identity(_ publicKey: Data, for deviceID: UUID, session: DirectorySession) async throws -> Data? {
        guard endpoint.scheme == "https", publicKey.count == 32 else { throw Failure.invalidEndpoint }
        struct Reply: Decodable { let deviceID: UUID; let publicKey: Data? }
        let data = try JSONEncoder().encode(["publicKey": publicKey.base64EncodedString(), "deviceID": deviceID.uuidString])
        let reply: Reply = try await request("identity", method: "POST", session: session, body: data)
        guard reply.deviceID == deviceID, reply.publicKey.map({ $0.count == 32 }) ?? true
        else { throw URLError(.badServerResponse) }
        return reply.publicKey
    }

    public struct ServiceStatus: Decodable, Sendable {
        let service: String
        let api: Int
        public let registration: String?
        public let relay: Bool?
        public let macViewer: Bool?
    }

    @discardableResult
    public func checkService() async throws -> ServiceStatus {
        let result: ServiceStatus = try await request("status", method: "GET")
        guard result.service == "SoSoRemote-Directory", result.api == 1 else {
            throw URLError(.badServerResponse)
        }
        return result
    }

    public func signIn(email: String, password: String, name: String, platform: AccountDevice.Platform,
                       register: Bool = false, installation: UUID? = nil, invitation: String? = nil) async throws -> DirectorySession {
        var fields = ["email": email, "password": password, "name": name, "platform": platform.rawValue]
        fields["installation"] = installation?.uuidString
        if register { fields["invitation"] = invitation }
        let body = try JSONEncoder().encode(fields)
        return try await request(register ? "register" : "login", method: "POST", body: body)
    }

    /// An older server ignores the revision header and returns a full snapshot.
    public func changes(_ session: DirectorySession, since revision: UInt64?, wait: Bool = false) async throws -> AccountSnapshot? {
        do {
            let result: AccountSnapshot = try await request("devices", method: "GET", session: session,
                                                            revision: revision, wait: wait)
            guard result.accountID == session.accountID else { throw Failure.wrongAccount }
            return result
        } catch Failure.status(204) where revision != nil {
            return nil
        }
    }

    public func snapshot(_ session: DirectorySession, heartbeat: Bool? = nil, hostname: String? = nil, responds: Bool = false, machineName: String? = nil) async throws -> AccountSnapshot {
        struct Presence: Encodable { let canHost: Bool; let hostname: String?; let responds: Bool; let machineName: String? }
        let body = try heartbeat.map { try JSONEncoder().encode(Presence(canHost: $0, hostname: $0 ? hostname : nil, responds: $0 && responds, machineName: machineName)) }
        let result: AccountSnapshot = try await request(body == nil ? "devices" : "heartbeat",
            method: body == nil ? "GET" : "POST", session: session, body: body)
        guard result.accountID == session.accountID else { throw Failure.wrongAccount }
        return result
    }

    public struct Publication: Decodable, Sendable, Equatable {
        public let id: UUID
        public let hostname: String
        public let responds: Bool?
        public let generation: UUID
    }

    public static func validPublicationHost(_ host: String) -> Bool {
        if host.hasSuffix(".relay.invalid") {
            return UUID(uuidString: String(host.dropLast(".relay.invalid".count))) != nil
        }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        let labels: Int
        if parts.count == 2 && parts[1] == "local" { labels = 1 }
        else if parts.count == 4 && parts[2] == "ts" && parts[3] == "net" { labels = 2 }
        else { return false }
        return parts.prefix(labels).allSatisfy {
            $0.wholeMatch(of: /[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?/) != nil
        }
    }

    public func resolve(_ device: UUID, session: DirectorySession) async throws -> Publication {
        try await resolve(device, session: session, watching: nil)
    }

    private func resolve(_ device: UUID, session: DirectorySession, watching generation: UUID?) async throws -> Publication {
        var fields = ["deviceID": device]
        fields["watchGeneration"] = generation
        let body = try JSONEncoder().encode(fields)
        let address: Publication = try await request("resolve", method: "POST", session: session, body: body)
        guard address.id == device, device != session.deviceID,
              Self.validPublicationHost(address.hostname)
        else { throw URLError(.badServerResponse) }
        return address
    }

    public struct ConnectionTicket: Decodable, Sendable {
        public let ticket: String
        public let hostID: UUID
        public let controllerID: UUID
        public let generation: UUID
    }

    public struct AcceptedConnection: Decodable, Sendable {
        let originCertificateSHA256: String?
        public let relayID: UUID?
        public let hostID: UUID
        public let controllerID: UUID
        public let generation: UUID
    }

    public func issueTicket(for host: Publication, session: DirectorySession) async throws -> ConnectionTicket {
        let data = try JSONEncoder().encode(["deviceID": host.id, "generation": host.generation])
        let result: ConnectionTicket = try await request("tickets", method: "POST", session: session, body: data)
        guard result.hostID == host.id, result.controllerID == session.deviceID,
              result.hostID != result.controllerID, result.generation == host.generation,
              result.ticket.wholeMatch(of: /[A-Za-z0-9_-]{43}/) != nil else { throw URLError(.badServerResponse) }
        return result
    }

    // Called by the published host. Never retry a one-time redemption.
    public func redeemTicket(_ ticket: String, session: DirectorySession) async throws -> AcceptedConnection {
        guard ticket.wholeMatch(of: /[A-Za-z0-9_-]{43}/) != nil else { throw URLError(.badURL) }
        let data = try JSONEncoder().encode(["ticket": ticket])
        let result: AcceptedConnection = try await request("tickets/redeem", method: "POST", session: session, body: data)
        guard result.hostID == session.deviceID, result.controllerID != result.hostID, result.relayID == nil
        else { throw URLError(.badServerResponse) }
        return result
    }

    public func answerNextTicket(session: DirectorySession,
                                 acceptRelay: (@Sendable (UUID) async -> Bool)? = nil) async throws -> AcceptedConnection? {
        struct Inbox: Decodable {
            let ticket: String?
            let controllerID: UUID?
            let generation: UUID?
            let relay: Bool?
        }
        let enabled = acceptRelay != nil && endpoint.scheme == "https"
        let offer: Inbox = try await request("tickets/inbox", method: "GET", session: session, allowRelay: enabled)
        try Task.checkCancellation()
        guard let ticket = offer.ticket else { return nil }
        guard offer.relay == true else { return try await redeemTicket(ticket, session: session) }
        guard enabled, let acceptRelay, let controller = offer.controllerID, controller != session.deviceID,
              let generation = offer.generation, ticket.wholeMatch(of: /[A-Za-z0-9_-]{43}/) != nil
        else { throw URLError(.badServerResponse) }
        let approved = await acceptRelay(controller)
        try Task.checkCancellation()
        struct Reply: Encodable { let ticket: String; let relay: Bool }
        let data = try JSONEncoder().encode(Reply(ticket: ticket, relay: approved))
        let result: AcceptedConnection = try await request("tickets/redeem", method: "POST", session: session, body: data)
        guard approved, result.relayID != nil, result.controllerID == controller,
              result.hostID == session.deviceID, result.generation == generation
        else { throw URLError(.badServerResponse) }
        return result
    }

    public func requestRelay(_ host: Publication, session: DirectorySession) async throws -> AcceptedConnection {
        guard endpoint.scheme == "https", host.responds == true, host.id != session.deviceID else {
            throw URLError(.unsupportedURL)
        }
        return try await confirmHost(host, session: session, relay: true)
    }

    public func authorizeDial(_ host: Publication, session: DirectorySession) async throws {
        let live = try await resolve(host.id, session: session)
        guard live == host else { throw URLError(.resourceUnavailable) }
        if live.responds == true { _ = try await confirmHost(live, session: session, relay: false) }
    }

    private func confirmHost(_ host: Publication, session: DirectorySession, relay: Bool) async throws -> AcceptedConnection {
        struct Confirmation: Encodable { let deviceID: UUID; let generation: UUID; let relay: Bool? }
        let data = try JSONEncoder().encode(Confirmation(deviceID: host.id, generation: host.generation, relay: relay ? true : nil))
        // During long-poll renewal only, allow time for the next listener.
        for attempt in 0...4 {
            try Task.checkCancellation()
            do {
                let result: AcceptedConnection = try await request("tickets/confirm", method: "POST",
                                                                   session: session, body: data)
                guard result.hostID == host.id, result.controllerID == session.deviceID,
                      result.generation == host.generation, (result.relayID != nil) == relay
                else { throw URLError(.badServerResponse) }
                return result
            } catch Failure.status(409) where attempt < 4 {
                try await Task.sleep(for: .milliseconds(250))
            }
        }
        throw URLError(.cannotConnectToHost)
    }

    // Only an already established session may retry its read-only check.
    // The deadline covers all attempts, including any backoff.
    public func revalidate(_ publication: Publication, session: DirectorySession) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                try? await Task.sleep(for: .seconds(8))
                return false
            }
            group.addTask {
                for pause in [Duration.zero, .milliseconds(250), .milliseconds(750)] {
                    do {
                        try await Task.sleep(for: pause)
                        try Task.checkCancellation()
                        // Retry immediately without a server-side wait inside the same deadline.
                        let watch = pause == .zero ? publication.generation : nil
                        return try await resolve(publication.id, session: session, watching: watch) == publication
                    } catch {
                        guard !Task.isCancelled, Self.isTemporary(error) else { return false }
                    }
                }
                return false
            }
            let accepted = await group.next() ?? false
            group.cancelAll()
            return accepted && !Task.isCancelled
        }
    }

    private static func isTemporary(_ error: Error) -> Bool {
        switch error {
        case Failure.status(let code): return [502, 503, 504].contains(code)
        case let network as URLError:
            return [.networkConnectionLost, .notConnectedToInternet, .timedOut,
                    .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed].contains(network.code)
        default: return false
        }
    }

    public func rename(_ device: UUID, name: String, session: DirectorySession) async throws -> AccountSnapshot {
        let body = try JSONEncoder().encode(["name": name])
        let snapshot: AccountSnapshot = try await request("devices/" + device.uuidString, method: "PATCH",
                                                         session: session, body: body)
        guard snapshot.accountID == session.accountID else { throw Failure.wrongAccount }
        return snapshot
    }

    public func changePassword(current: String, replacement: String, session: DirectorySession) async throws -> AccountSnapshot {
        let body = try JSONEncoder().encode(["current": current, "replacement": replacement])
        let result: AccountSnapshot = try await request("password", method: "POST", session: session, body: body)
        guard result.accountID == session.accountID, result.devices.map(\.id) == [session.deviceID]
        else { throw URLError(.badServerResponse) }
        return result
    }

    public func revokeOthers(membership: String, session: DirectorySession) async throws -> AccountSnapshot {
        let body = try JSONEncoder().encode(["membership": membership, "keep": session.deviceID.uuidString])
        let result: AccountSnapshot = try await request("devices/revoke-others", method: "POST",
                                                        session: session, body: body)
        guard result.accountID == session.accountID, result.devices.map(\.id) == [session.deviceID]
        else { throw URLError(.badServerResponse) }
        return result
    }

    public func remove(_ device: UUID, session: DirectorySession) async throws {
        struct Receipt: Decodable { let removed: UUID }
        let receipt: Receipt = try await request("devices/" + device.uuidString, method: "DELETE", session: session)
        guard receipt.removed == device else { throw URLError(.badServerResponse) }
    }
}

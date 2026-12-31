import Foundation
import os

public struct AssistPeer: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let name: String
    public let platform: String
    public let busy: Bool?
    public let acceptsMac: Bool?
    public var isMac: Bool { platform == "mac" }
    public var isViewer: Bool { isMac || isPhone }
    public var isAndroid: Bool { platform == "android" }
    public var isPhone: Bool { isAndroid || platform == "iPhone" || platform == "iPad" }
    public var label: String { isAndroid ? "Android" : isMac ? "Mac" : platform }
    public var code: String { String(id.uuidString.prefix(6)) }
    public var displayName: String {
        let clean = name.unicodeScalars.filter {
            !CharacterSet.controlCharacters.union(.newlines).contains($0)
        }.map(String.init).joined().trimmingCharacters(in:.whitespacesAndNewlines)
        return clean.isEmpty ? label : String(clean.prefix(80))
    }
}

public struct AssistSignal: Decodable, Sendable {
    public let type: String
    public let id: UUID?
    public let key: String?
    public let mode: String?
    public let reason: String?
    public let peer: AssistPeer?
    public let peers: [AssistPeer]?
    public let ticket: String?
    public let ttl: Int?
    public let frame: UInt64?
    public let hint: String?
}

public enum AssistMessage: Sendable {
    case signal(AssistSignal)
    case record(Data)
    case route(UUID,Bool), delivered(UUID,UInt64), peerEnded(UUID)
}

private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Single-use WebSocket. Never retry a session or forward credentials on redirects.
public final class AssistConnection: Sendable {
    private let transport: URLSession
    private let task: URLSessionWebSocketTask
    private let messages: AsyncThrowingStream<AssistMessage,Error>
    private let continuation: AsyncThrowingStream<AssistMessage,Error>.Continuation
    private let path = OSAllocatedUnfairLock<(UUID,AssistPath)?>(initialState:nil)

    public enum Credential: Sendable { case account(String), broadcast(String) }
    public init(endpoint: URL, credential: Credential) throws {
        guard var url = URLComponents(url:endpoint,resolvingAgainstBaseURL:false),
              url.scheme == "https", let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.fragment == nil, url.query == nil, url.path.isEmpty || url.path == "/" else {
            throw AssistError.credentials
        }
        url.scheme = "wss"
        url.path = "/v1/assist"
        guard let target = url.url else { throw AssistError.credentials }
        var req = URLRequest(url:target,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:18)
        let scheme: String, value: String
        switch credential {
        case .account(let token):
            scheme = "Bearer"
            value = token
            req.setValue("mac-viewer",forHTTPHeaderField:"X-SoSoRemote-Assist")
        case .broadcast(let ticket): scheme = "Broadcast"; value = ticket
        }
        guard value.wholeMatch(of:/[A-Za-z0-9_-]{43}/) != nil else { throw AssistError.credentials }
        req.setValue(scheme+" "+value,forHTTPHeaderField:"Authorization")
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.waitsForConnectivity = false
        transport = URLSession(configuration:config,delegate:RejectRedirects(),delegateQueue:nil)
        let pair = AsyncThrowingStream<AssistMessage,Error>.makeStream(bufferingPolicy:.bufferingOldest(12))
        messages = pair.stream
        continuation = pair.continuation
        task = transport.webSocketTask(with:req)
        task.maximumMessageSize = AssistCipher.frameLimit
        task.resume()
        Task { [task,continuation] in
            do {
                while !Task.isCancelled {
                    let value: AssistMessage
                    switch try await task.receive() {
                    case .string(let text):
                        guard text.utf8.count <= 128*1024 else { throw AssistError.size }
                        value = .signal(try JSONDecoder().decode(AssistSignal.self,from:Data(text.utf8)))
                    case .data(let data): value = .record(data)
                    @unknown default: throw AssistError.protocolViolation
                    }
                    switch continuation.yield(value) {
                    case .enqueued: continue
                    case .terminated: return
                    default: throw AssistError.size
                    }
                }
            } catch {
                continuation.finish(throwing:error)
                task.cancel(with:.goingAway,reason:nil)
            }
        }
    }
    public func close() {
        disablePath()
        continuation.finish()
        task.cancel(with:.normalClosure,reason:nil)
        transport.invalidateAndCancel()
    }
    deinit { close() }

    public func enablePath(_ id:UUID, cipher:AssistCipher, host:Bool) {
        let link = AssistPath(keys:cipher.paths,host:host) { [weak self] event in
            guard let self, self.path.withLock({ $0?.0 == id }) else { return }
            let message: AssistMessage
            switch event {
            case .offer(let hint):
                let fields: [String:Any] = ["type":"candidate","id":id.uuidString.lowercased(),"hint":hint,"canFallback":true]
                guard let data = try? JSONSerialization.data(withJSONObject:fields) else { return }
                self.transmit(.string(String(decoding:data,as:UTF8.self)))
                return
            case .fallback:
                let fields = ["type":"fallback","id":id.uuidString.lowercased()]
                guard let data = try? JSONEncoder().encode(fields) else { return }
                self.transmit(.string(String(decoding:data,as:UTF8.self)))
                return
            case .received(let data): message = .record(data)
            case .relay(let data): self.transmit(.data(data)); return
            case .direct(let on): message = .route(id,on)
            case .displayed(let n): message = .delivered(id,n)
            case .stopped: message = .peerEnded(id)
            }
            if case .dropped = self.continuation.yield(message) { self.close() }
        }
        disablePath()
        path.withLock { $0 = (id,link) }
        link.start()
    }
    private func transmit(_ message:URLSessionWebSocketTask.Message) {
        task.send(message) { [weak self] error in
            if error != nil { self?.close() }
        }
    }
    public func disablePath() {
        let old = path.withLock { state in
            defer { state = nil }
            return state?.1
        }
        old?.close()
    }

    /// Exactly one reader per connection. Fast-path packets and WSS records
    /// converge here before validation by the same decoder.
    public func next() async throws -> AssistMessage {
        var iterator = messages.makeAsyncIterator()
        while let value = try await iterator.next() {
            if case .signal(let msg) = value, msg.type == "lease" || msg.type == "candidate" || msg.type == "fallback" {
                if let link = path.withLock({ $0 }), msg.id == link.0 {
                    if msg.type == "lease" { link.1.renew() }
                    if msg.type == "fallback" { link.1.useRelay() }
                    if let hint = msg.hint { link.1.accept(hint) }
                }
                continue
            }
            return value
        }
        throw AssistError.protocolViolation
    }
    public func request(_ target: UUID, operate: Bool, key: String) async throws {
        try await send(["type":"request","target":target.uuidString.lowercased(),"mode":operate ? "control":"view","key":key])
    }
    public func prepare(_ id: UUID) async throws {
        try await send(["type":"prepare","id":id.uuidString.lowercased()])
    }
    public func acceptView(_ id: UUID, key: String) async throws {
        try await send(["type":"accept","id":id.uuidString.lowercased(),"key":key,"mode":"view"])
    }
    public func displayed(_ id: UUID, frame: UInt64) async throws {
        if let link = path.withLock({ $0 }), link.0 == id { link.1.acknowledge(frame) }
        let packet: [String:Any] = ["type":"displayed","id":id.uuidString.lowercased(),"frame":frame,"regions":1]
        let data = try JSONSerialization.data(withJSONObject:packet)
        try await task.send(.string(String(decoding:data,as:UTF8.self)))
    }
    public func end(_ id: UUID) async throws {
        try await send(["type":"end","id":id.uuidString.lowercased()])
    }
    public func send(_ record: Data) async throws {
        guard record.count <= AssistCipher.frameLimit else { throw AssistError.size }
        if let link = path.withLock({ $0 }), link.1.send(record) { return }
        try await task.send(.data(record))
    }
    private func send(_ fields: [String:String]) async throws {
        let data = try JSONEncoder().encode(fields)
        try await task.send(.string(String(decoding:data,as:UTF8.self)))
    }
}

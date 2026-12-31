import Foundation

/// ReplayKit owns screen availability. The broadcast socket cannot act as a
/// viewer, start another invitation, or send/receive gestures.
public actor AssistBroadcast {
    private let permit: BroadcastPermit
    public nonisolated let connection: AssistConnection
    private var cipher: AssistCipher?
    private var frames = BroadcastFrames()

    public init(_ permit: BroadcastPermit) throws {
        self.permit = permit
        connection = try AssistConnection(endpoint:permit.endpoint,credential:.broadcast(permit.ticket))
    }
    public func start() async throws {
        guard case .signal(let welcome) = try await connection.next(), welcome.type == "broadcast",
              welcome.id == permit.session, welcome.peer?.id == permit.viewer,
              welcome.key == permit.viewerKey else { throw AssistError.peer }
        let offer = AssistOffer()
        let keys = try offer.session(peer:permit.viewerKey,id:permit.session,viewer:permit.viewer,
                                     host:permit.host,mode:"view",isHost:true)
        try await connection.acceptView(permit.session,key:offer.publicKey)
        guard case .signal(let ack) = try await connection.next(), ack.type == "connected",
              ack.id == permit.session, ack.peer?.id == permit.viewer, ack.key == permit.viewerKey,
              ack.mode == "view" else { throw AssistError.protocolViolation }
        cipher = keys
        connection.enablePath(permit.session,cipher:keys,host:true)
    }
    public func sendJPEG(_ jpeg: Data, revision: UInt32) async throws {
        try frames.offer(jpeg,revision:revision)
        try await flush()
    }
    public func flush() async throws {
        guard let cipher else { throw AssistError.protocolViolation }
        if let body = try frames.next(at:.now) { try await connection.send(cipher.seal(body)) }
    }
    public func waitForEnd() async throws {
        while !Task.isCancelled {
            let value = try await connection.next()
            switch value {
            case .route: continue
            case .peerEnded(let id) where id == permit.session: return
            case .delivered(let id,let seq) where id == permit.session:
                try frames.acknowledge(seq,at:.now)
                continue
            default: break
            }
            guard case .signal(let message) = value, message.id == permit.session
            else { throw AssistError.protocolViolation }
            if message.type == "ended" { return }
            guard message.type == "displayed", let number = message.frame else {
                throw AssistError.protocolViolation
            }
            try frames.acknowledge(number,at:.now)
        }
    }
}

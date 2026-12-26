import Foundation
import RFBProtocol
import RFBTransport

/// One approved standard RFB session. No TCP fallback or UDP side channel.
actor RelayDesktopConnection: RFBConnection {
    private let stream: SecureRelay
    private var reader: Task<Void, Never>?
    private var buffer = Data()
    private var closed = false
    private var ended = false
    private var reading = false
    private var available: CheckedContinuation<Void, Never>?
    private var paused = false
    private var handler: (@Sendable (VNCProtocolError) -> Void)?
    private static let highWater = 2 * 1024 * 1024

    init(_ stream: SecureRelay) { self.stream = stream }
    deinit { stream.close(); reader?.cancel() }

    func connect() throws {
        guard !closed, !ended else { throw VNCProtocolError.connectionClosed }
        guard reader == nil else { return }
        startReader()
    }

    private func startReader() {
        paused = false
        reader = Task { [weak self, stream] in
            do {
                while !Task.isCancelled {
                    let data = try await stream.read()
                    guard await self?.append(data) == true else { return }
                }
            } catch { await self?.finish() }
        }
    }

    private func append(_ bytes: Data) -> Bool {
        guard !closed else { return false }
        if buffer.isEmpty { buffer = bytes } else { buffer.append(bytes) }
        available?.resume()
        available = nil
        paused = buffer.count >= Self.highWater
        return !paused
    }

    private func finish() {
        guard !closed, !ended else { return }
        ended = true
        available?.resume()
        available = nil
        if !reading && buffer.isEmpty { handler?(.connectionClosed) }
        handler = nil
    }

    func setDisconnectHandler(_ handler: (@Sendable (VNCProtocolError) -> Void)?) {
        guard !closed else { return }
        if ended {
            if buffer.isEmpty { handler?(.connectionClosed) }
        } else { self.handler = handler }
    }

    func read(exactly count: Int) async throws -> Data {
        try await receive(count, exact: true)
    }

    func read(upTo maxCount: Int) async throws -> Data {
        try await receive(maxCount, exact: false)
    }

    private func receive(_ count: Int, exact: Bool) async throws -> Data {
        guard !closed, reader != nil else { throw VNCProtocolError.connectionClosed }
        guard !reading, count >= 0, exact || count > 0, !exact || count <= 256 * 1024 * 1024 else {
            throw VNCProtocolError.protocolViolation("Invalid relay read")
        }
        reading = true
        defer { reading = false }
        return try await withTaskCancellationHandler {
            var result = Data()
            while result.count < count {
                try Task.checkCancellation()
                guard !closed else { throw VNCProtocolError.connectionClosed }
                if buffer.isEmpty {
                    guard !ended else { throw VNCProtocolError.connectionClosed }
                    await withCheckedContinuation { available = $0 }
                    continue
                }
                let n = min(count - result.count, buffer.count)
                if result.isEmpty && n == buffer.count && buffer.startIndex == 0 && (!exact || n == count) {
                    result = buffer
                    buffer = Data()
                } else {
                    if exact && result.isEmpty && n < count {
                        result.reserveCapacity(min(count, Self.highWater))
                    }
                    result.append(buffer.prefix(n))
                    buffer.removeFirst(n)
                }
                if paused && buffer.count < Self.highWater / 2 { startReader() }
                if !exact { break }
            }
            return result
        } onCancel: { Task { await self.close() } }
    }

    func send(_ data: Data) async throws {
        guard !closed, !ended, reader != nil else { throw VNCProtocolError.connectionClosed }
        do { try await stream.write(data) }
        catch {
            if closed || ended { throw VNCProtocolError.connectionClosed }
            throw VNCProtocolError.ioError("Relay write failed")
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        handler = nil
        buffer = Data()
        reader?.cancel()
        stream.close()
        available?.resume()
        available = nil
    }
}

extension DirectoryClient {
    public func relayDesktop(_ host: Publication, session: DirectorySession) async throws -> any RFBConnection {
        try await relayDesktop(host, session: session, trust: .shared)
    }

    func relayDesktop(_ host: Publication, session: DirectorySession, trust: RelayTrust) async throws -> any RFBConnection {
        guard try await trust.verification(self, device: host.id, session: session)?.trusted == true else {
            throw SecureRelay.Failure.identity
        }
        let grant = try await requestRelay(host, session: session)
        let stream = try await trust.open(self, grant: grant, session: session)
        return RelayDesktopConnection(stream)
    }

    #if os(macOS)
    public func shareLocalScreen(_ grant: AcceptedConnection, session: DirectorySession) async throws {
        guard grant.hostID == session.deviceID else { throw SecureRelay.Failure.identity }
        let stream = try await RelayTrust.shared.open(self, grant: grant, session: session)
        try await Self.bridge(stream, local: TCPConnection(host: "127.0.0.1", port: 5900))
    }

    static func bridge(_ stream: SecureRelay, local: TCPConnection) async throws {
        let remote = RelayDesktopConnection(stream)
        try await withTaskCancellationHandler {
            do {
                try Task.checkCancellation()
                try await remote.connect()
                try await local.connect()
                try Task.checkCancellation()
                await withTaskGroup(of: Void.self) { group in
                    for (source, sink) in [(remote as any RFBConnection, local as any RFBConnection),
                                           (local as any RFBConnection, remote as any RFBConnection)] {
                        group.addTask {
                            do {
                                while !Task.isCancelled {
                                    let data = try await source.read(upTo: 65536)
                                    try await sink.send(data)
                                }
                            } catch { return }
                        }
                    }
                    await group.next()
                    group.cancelAll()
                    await remote.close()
                    await local.close()
                }
            } catch {
                await remote.close()
                await local.close()
                throw error
            }
        } onCancel: {
            stream.close()
            Task { await local.close() }
        }
    }
    #endif
}

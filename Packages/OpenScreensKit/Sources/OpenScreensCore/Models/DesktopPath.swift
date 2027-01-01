#if os(macOS) || os(iOS)
import Foundation
import CryptoKit
import Darwin
import os

// Candidates and ephemeral receive keys travel only inside the device-authenticated
// relay. A mapping alone is never a credential. No private-address candidates.
struct DesktopOffer: Codable, Sendable {
    let ip: UInt32
    let port: UInt16
    let key: Data
    var pipeline: Int? = 1
    var valid: Bool {
        let a = ip >> 24, b = (ip >> 16) & 255
        return key.count == 32 && port >= 1024 && a > 0 && a < 224 &&
            a != 10 && a != 127 && !(a == 100 && (64...127).contains(b)) &&
            !(a == 169 && b == 254) && !(a == 172 && (16...31).contains(b)) &&
            !(a == 192 && (b == 168 || b == 0)) && !(a == 198 && (18...19).contains(b))
    }
}

private extension Data {
    mutating func put(_ n: UInt32) { Swift.withUnsafeBytes(of:n.bigEndian) { append(contentsOf:$0) } }
    func word(_ i: Int) -> UInt32 { self[i..<i+4].reduce(0) { ($0 << 8) | UInt32($1) } }
}

private final class ReadGate: Sendable {
    private let lock = OSAllocatedUnfairLock(initialState:false)
    func begin() -> Bool {
        lock.withLock { busy in
            if busy { return false }
            busy = true
            return true
        }
    }
    func end() { lock.withLock { $0 = false } }
}

private final class Mapping: Sendable {
    let fd: Int32
    let offer: DesktopOffer
    init(_ fd: Int32, _ offer: DesktopOffer) { self.fd = fd; self.offer = offer }
    deinit { Darwin.close(fd) }

    static func discover() -> Mapping? {
        #if SOSO_DESKTOP_LAB
        if ProcessInfo.processInfo.environment["LAB_RELAY_ONLY"] == "1" { return nil }
        #endif
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_DGRAM
        var results: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo("stun.cloudflare.com","3478",&hints,&results) == 0, let result = results else { return nil }
        defer { freeaddrinfo(result) }
        let fd = socket(AF_INET,SOCK_DGRAM,0)
        guard fd >= 0 else { return nil }
        var keep = false
        defer { if !keep { Darwin.close(fd) } }
        var buffer: Int32 = 524288
        _ = setsockopt(fd,SOL_SOCKET,SO_RCVBUF,&buffer,4)
        guard fcntl(fd,F_SETFL,O_NONBLOCK) == 0 else { return nil }
        var query = Data([0,1,0,0,0x21,0x12,0xa4,0x42])
        query.append(contentsOf:(0..<12).map { _ in UInt8.random(in: 0...255) })
        let addr = result.pointee
        let server = addr.ai_addr.withMemoryRebound(to: sockaddr_in.self,capacity:1) { $0.pointee }
        for _ in 0..<2 {
            _ = query.withUnsafeBytes { sendto(fd,$0.baseAddress,$0.count,0,addr.ai_addr,addr.ai_addrlen) }
            var item = pollfd(fd:fd,events:Int16(POLLIN),revents:0)
            guard poll(&item,1,500) > 0 else { continue }
            var packet = Data(count:1500)
            var source = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to:&source) { ptr in
                ptr.withMemoryRebound(to:sockaddr.self,capacity:1) { src in
                    packet.withUnsafeMutableBytes { recvfrom(fd,$0.baseAddress,$0.count,0,src,&len) }
                }
            }
            guard count >= 20, source.sin_addr.s_addr == server.sin_addr.s_addr, source.sin_port == server.sin_port,
                  packet.prefix(2) == Data([1,1]), packet[4..<20] == query[4..<20] else { continue }
            var i = 20
            while i+4 <= count {
                let attr = packet.word(i)
                if attr == 0x00200008 && i+12 <= count && packet[i+5] == 1 {
                    let offer = DesktopOffer(ip:packet.word(i+8) ^ 0x2112a442,
                        port:UInt16(truncatingIfNeeded:packet.word(i+4)) ^ 0x2112,
                        key:SymmetricKey(size:.bits256).withUnsafeBytes { Data($0) })
                    guard offer.valid else { return nil }
                    keep = true
                    return Mapping(fd,offer)
                }
                i += 4 + ((Int(attr & 65535)+3) & ~3)
            }
        }
        return nil
    }

    func connectPeer(_ peer: DesktopOffer) -> Bool {
        guard peer.valid else { return false }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = peer.ip.bigEndian
        addr.sin_port = peer.port.bigEndian
        return withUnsafePointer(to:&addr) {
            $0.withMemoryRebound(to:sockaddr.self,capacity:1) { Darwin.connect(fd,$0,16) == 0 }
        }
    }
}

// Negotiate a small cumulative-ACK window. Older peers keep the original
// single-message path. Never pass unordered inputs or incomplete frames to callers.
actor DesktopPath {
    nonisolated let relay: SecureRelay
    private var mapping: Mapping?
    private var peer: DesktopOffer?
    private var first: Data?
    private var firstReader: Task<Data,Error>?
    private var legacy = false
    #if SOSO_DESKTOP_LAB
    private var labDirection = "viewer"
    #endif
    private var confirmed = false
    private var directOut = false, directIn = false
    private var sent: UInt32 = 0, received: UInt32 = 0, ack: UInt32 = 0
    private struct Assembly {
        let total: UInt32
        var chunks = [UInt32:Data]()
    }
    private var assembling = [UInt32:Assembly]()
    private var pending = [UInt32:Data]()
    private var missing = [UInt32:Set<Int>]()
    private var replay: Task<Void,Error>?
    private var pipelined: Bool { peer?.pipeline == 1 }
    private var parts = [UInt32:Data]()
    private var expected: UInt32 = 0
    private var source: DispatchSourceRead?
    private var inbound = AsyncThrowingStream<Data,Error>.makeStream(bufferingPolicy:.bufferingOldest(256))
    var isDirect: Bool { directIn && directOut && !closed }
    private var writing = false
    private var waiters = [CheckedContinuation<Void,Never>]()
    private var closed = false
    private var terminalError: Error = CancellationError()
    private static let magic = Data("SoSoUDP1".utf8)
    init(_ relay: SecureRelay) { self.relay = relay }
    nonisolated func close() { relay.close(); Task { await self.stop() } }
    private func stop(throwing error:Error = CancellationError()) {
        guard !closed else { return }
        closed = true
        terminalError = error
        replay?.cancel()
        firstReader?.cancel()
        firstReader = nil
        assembling.removeAll()
        pending.removeAll()
        missing.removeAll()
        source?.cancel()
        source = nil
        mapping = nil
        inbound.continuation.finish(throwing:error)
    }

    private func discover() async -> Mapping? {
        let task = Task.detached { Mapping.discover() }
        let deadline = ContinuousClock.now + .milliseconds(1150)
        let box = DiscoveryResult()
        Task { await box.set(task.value) }
        while !Task.isCancelled && ContinuousClock.now < deadline {
            if await box.done { return await box.value }
            try? await Task.sleep(for:.milliseconds(10))
        }
        return nil
    }
    private actor DiscoveryResult {
        var done = false
        var value: Mapping?
        func set(_ result: Mapping?) { value = result; done = true }
    }

    func viewer(_ hello: Data) async throws {
        try await relay.write(hello)
        var welcome = DesktopInput.control("compact1")
        welcome.videoCodecs = DesktopVideoDecoder.capabilities
        let local = await discover()
        welcome.route = local?.offer
        try await relay.write(JSONEncoder().encode(welcome))
        guard try await relay.read() == hello else { throw URLError(.badServerResponse) }
        guard let local else { return }
        let response = try await relay.read()
        guard response.starts(with:Self.magic) else { first = response; return }
        let remote = try JSONDecoder().decode(DesktopOffer.self,from:response.dropFirst(Self.magic.count))
        try await activate(local,remote)
    }

    func host() async throws {
        #if SOSO_DESKTOP_LAB
        labDirection = "host"
        #endif
        // Older clients wait for a frame before sending input. Only a pending
        // read can mean that. A failed read must not advance to display wake.
        firstReader = Task {
            do {
                let packet = try await relay.read()
                if !legacy { first = packet }
                return packet
            } catch {
                stop(throwing: error)
                throw error
            }
        }
        let until = ContinuousClock.now + .milliseconds(1750)
        while !closed && first == nil && ContinuousClock.now < until {
            try await Task.sleep(for:.milliseconds(10))
        }
        try Task.checkCancellation()
        guard !closed else { throw terminalError }
        guard let first else { legacy = true; return }
        firstReader = nil
        guard first.count < 1024, let offer = try JSONDecoder().decode(DesktopInput.self,from:first).route,
              offer.valid, let local = await discover() else { return }
        try await relay.write(Self.magic + JSONEncoder().encode(local.offer))
        try await activate(local,offer)
    }

    private func activate(_ local: Mapping, _ remote: DesktopOffer) async throws {
        guard remote.valid else { throw URLError(.badServerResponse) }
        mapping = local
        peer = remote
        directIn = true
        if local.connectPeer(remote) {
            let reader = DispatchSource.makeReadSource(fileDescriptor:local.fd,queue:.global(qos:.userInteractive))
            source = reader
            let wake = ReadGate()
            reader.setEventHandler { [weak self] in
                guard wake.begin() else { return }
                Task {
                    await self?.drain()
                    wake.end()
                }
            }
            reader.setCancelHandler { _ = local.fd }
            reader.resume()
            for _ in 0..<35 {
                try Task.checkCancellation()
                emit(Data([0]))
                try await Task.sleep(for:.milliseconds(40))
                if confirmed { break }
            }
        }
        directOut = confirmed
        #if SOSO_DESKTOP_LAB
        print("Authenticated UDP path:",confirmed)
        #endif
        Task { [weak self, relay] in
            do {
                let marker = try await relay.read()
                try await self?.fallback(marker)
                while !Task.isCancelled {
                    let bytes = try await relay.read()
                    guard let self else { return }
                    try await self.forward(bytes)
                }
            } catch { await self?.stop(throwing:error) }
        }
        if !confirmed { try await switchToRelay(Data()) }
    }

    private func emit(_ clear: Data) {
        guard let mapping, let peer,
              let sealed = try? ChaChaPoly.seal(clear,using:SymmetricKey(data:peer.key)) else { return }
        _ = sealed.combined.withUnsafeBytes { Darwin.send(mapping.fd,$0.baseAddress,$0.count,0) }
    }

    private func drain() {
        guard let mapping, !closed else { return }
        var bytes = Data(count:1280)
        for _ in 0..<128 {
            let count = bytes.withUnsafeMutableBytes { recv(mapping.fd,$0.baseAddress,$0.count,0) }
            if count < 0 { return }
            guard count >= 29, let box = try? ChaChaPoly.SealedBox(combined:bytes.prefix(count)),
                  let data = try? ChaChaPoly.open(box,using:SymmetricKey(data:mapping.offer.key)) else { continue }
            switch data[0] {
            case 0: emit(Data([1]))
            case 1: confirmed = true
            case 2 where data.count == 5:
                let upto = data.word(1)
                if pipelined, upto > ack, upto <= sent, directOut {
                    for id in (ack+1)...upto { pending[id] = nil; missing[id] = nil }
                    ack = upto
                } else if !pipelined && upto == sent { ack = sent }
            case 4 where pipelined && directOut && (6...185).contains(data.count):
                let id = data.word(1)
                guard pending[id] != nil else { continue }
                missing[id] = Set(data.dropFirst(5).map(Int.init))
            case 3 where directIn && data.count > 13 && data.count <= 1113:
                let id = data.word(1), index = data.word(5), total = data.word(9)
                guard total > 0, total <= 180, index < total else { continue }
                if pipelined {
                    do { try accumulate(data,id:id,index:index,total:total) }
                    catch { stop(throwing:error); relay.close(); return }
                    continue
                }
                if id == received + 1 {
                    guard expected == 0 || expected == total else { continue }
                    expected = total
                    parts[index] = Data(data.dropFirst(13))
                    if parts.count == Int(total) {
                        var body = Data()
                        for n in 0..<total { body.append(parts[n]!) }
                        parts.removeAll()
                        expected = 0
                        do { try deliver(body) } catch { stop(throwing:error); relay.close(); return }
                        received = id
                    }
                }
                if id == received {
                    #if SOSO_DESKTOP_LAB
                    if ProcessInfo.processInfo.environment["LAB_LOSE_ACK"] == "1" && id == 7 { continue }
                    #endif
                    var response = Data([2])
                    response.put(id)
                    emit(response)
                }
            default: break
            }
        }
    }

    private func forward(_ data: Data) throws {
        guard case .enqueued = inbound.continuation.yield(data) else { throw URLError(.dataLengthExceedsMaximum) }
    }

    private func deliver(_ data: Data) throws {
        guard data.count > 1, data[0] == 0 || (data[0] == 4 && data.count > 5) else { throw URLError(.badServerResponse) }
        let start = Int(data[0])+1
        if start == 5 { try forward(Data(data[1..<5])) }
        try forward(Data(data.dropFirst(start)))
    }

    private func fallback(_ marker: Data) async throws {
        guard marker.count == 16, marker.starts(with:Self.magic) else { throw URLError(.badServerResponse) }
        directIn = false
        parts.removeAll()
        assembling.removeAll()
        let id = marker.word(8), size = Int(marker.word(12))
        if pipelined && marker.word(12) == UInt32.max {
            // Replay exactly the unacknowledged suffix. Some messages might
            // already have arrived over UDP before the switch was received.
            let firstPacket = try await relay.read()
            guard firstPacket.count == 4 else { throw URLError(.badServerResponse) }
            let firstID = firstPacket.word(0)
            guard firstID > 0, firstID <= id, id-firstID < 8, firstID <= received+1,
                  received <= id, id < UInt32.max else { throw URLError(.badServerResponse) }
            // The peer already abandoned UDP. Redirect replies before delivering
            // incoming keystrokes so the resulting frame needs no second timeout.
            moveOutboundToRelay()
            for seq in firstID...id {
                let header = try await relay.read()
                guard header.count == 4 else { throw URLError(.badServerResponse) }
                let length = Int(header.word(0))
                guard (2...196613).contains(length) else { throw URLError(.badServerResponse) }
                var body = Data()
                while body.count < length {
                    let chunk = try await relay.read()
                    guard chunk.count <= length-body.count else { throw URLError(.badServerResponse) }
                    body.append(chunk)
                }
                if seq > received { try deliver(body); received = seq }
            }
            return
        }
        guard size <= 196613, id == received || (size > 0 && id == received+1) else { throw URLError(.badServerResponse) }
        var packet = Data()
        while packet.count < size {
            let bytes = try await relay.read()
            guard bytes.count <= size-packet.count else { throw URLError(.badServerResponse) }
            packet.append(bytes)
        }
        if pipelined { moveOutboundToRelay() }
        if id != received { try deliver(packet); received = id }
    }

    private func switchToRelay(_ packet: Data) async throws {
        directOut = false
        var marker = Self.magic
        marker.put(sent)
        marker.put(UInt32(packet.count))
        try await relay.write(marker)
        if !packet.isEmpty { try await relay.write(packet) }
        #if SOSO_DESKTOP_LAB
        print("Switched to encrypted relay")
        #endif
    }

    func read() async throws -> Data {
        guard !closed else { throw terminalError }
        if let first { self.first = nil; return first }
        if let reader = firstReader { firstReader = nil; return try await reader.value }
        if peer == nil { return try await relay.read() }
        var iterator = inbound.stream.makeAsyncIterator()
        guard let packet = try await iterator.next() else { throw URLError(.networkConnectionLost) }
        return packet
    }

    private func accumulate(_ data: Data, id: UInt32, index: UInt32, total: UInt32) throws {
        guard id > 0, id < UInt32.max else { return }
        if id > received {
            guard id-received <= 8 else { return }
            if assembling[id] == nil { assembling[id] = Assembly(total:total) }
            guard assembling[id]?.total == total else { return }
            assembling[id]?.chunks[index] = Data(data.dropFirst(13))
            guard assembling[id]?.chunks.count == Int(total) else {
                // Feedback describes holes only. A lost tail or lost feedback
                // still recovers through the ordinary retry timer.
                if index+1 == total {
                    var holes = Data([4])
                    holes.put(id)
                    for i in 0..<total where assembling[id]?.chunks[i] == nil { holes.append(UInt8(i)) }
                    emit(holes)
                }
                return
            }
            while let next = assembling[received+1], next.chunks.count == Int(next.total) {
                var bytes = Data()
                for n in 0..<next.total {
                    guard let chunk = next.chunks[n] else { throw URLError(.badServerResponse) }
                    bytes.append(chunk)
                }
                guard bytes.count <= 196613 else { throw URLError(.badServerResponse) }
                try deliver(bytes)
                received += 1
                assembling[received] = nil
            }
        } else if index != 0 { return }
        #if SOSO_DESKTOP_LAB
        if ProcessInfo.processInfo.environment["LAB_LOSE_ACK"] == "1", received >= 7 { return }
        #endif
        var response = Data([2])
        response.put(received)
        emit(response)
    }

    // Serialise the route marker, unacknowledged packets and all future writes
    // through replay. With no outstanding payload, the standard empty marker
    // closes the reverse UDP direction without inventing a packet ID.
    private func moveOutboundToRelay() {
        guard directOut, pipelined, !closed else { return }
        #if SOSO_DESKTOP_LAB
        Lab.trace(labDirection + (directIn ? " outbound fallback" : " inbound fallback"))
        #endif
        directOut = false
        let start = ack+1, end = sent, backlog = pending
        pending.removeAll()
        missing.removeAll()
        var marker = Self.magic
        marker.put(end)
        marker.put(start <= end ? UInt32.max : 0)
        replay = Task { [relay, marker] in
            do {
                try await relay.write(marker)
                guard start <= end else {
                    #if SOSO_DESKTOP_LAB
                    print("Switched to encrypted relay", 0, "pending")
                    #endif
                    return
                }
                var initial = Data()
                initial.put(start)
                try await relay.write(initial)
                for id in start...end {
                    guard let body = backlog[id] else { throw URLError(.badServerResponse) }
                    var length = Data()
                    length.put(UInt32(body.count))
                    try await relay.write(body,prefix:length)
                }
                #if SOSO_DESKTOP_LAB
                print("Switched to encrypted relay",backlog.count,"pending")
                #endif
            } catch { stop(throwing:error); relay.close(); throw error }
        }
    }

    private func transmit(_ packet: Data, id: UInt32, retry: Bool) async throws {
        #if SOSO_DESKTOP_LAB
        let env = ProcessInfo.processInfo.environment
        if (env["LAB_DROP_UDP"] == "1" || env["LAB_DROP_DIRECTION"] == labDirection) && id >= 5 { return }
        #endif
        let total = (packet.count + 1099)/1100
        let holes = retry ? missing.removeValue(forKey:id) : nil
        #if SOSO_DESKTOP_LAB
        if let holes { Lab.trace("selective retry \(holes.count)/\(total)") }
        #endif
        for index in 0..<total {
            if let holes, !holes.contains(index) { continue }
            guard directOut, !closed, ack < id else { return }
            #if SOSO_DESKTOP_LAB
            if env["LAB_REORDER"] == "1", !retry, (id == 5 || (id == 1 && total > 1)), index == 0 { continue }
            #endif
            var part = Data([3])
            part.put(id)
            part.put(UInt32(index))
            part.put(UInt32(total))
            part.append(packet[index*1100..<min(packet.count,(index+1)*1100)])
            emit(part)
            if index % 16 == 15 { try await Task.sleep(for:.milliseconds(1)) }
        }
    }

    private func monitor(_ id: UInt32) async throws {
        for delay in [65,120,220] {
            try await Task.sleep(for:.milliseconds(delay))
            guard directOut, !closed, let body = pending[id] else { return }
            if delay == 220 { moveOutboundToRelay(); return }
            try await transmit(body,id:id,retry:true)
        }
    }

    func write(_ data: Data, prefix: Data? = nil) async throws {
        if writing { await withCheckedContinuation { waiters.append($0) } }
        writing = true
        defer {
            if waiters.isEmpty { writing = false } else { waiters.removeFirst().resume() }
        }
        try Task.checkCancellation()
        guard !closed else { throw terminalError }
        while pipelined && directOut && !closed && (pending.count >= 8 || pending.values.reduce(0,{ $0+$1.count }) >= 393216) {
            try await Task.sleep(for:.milliseconds(1))
        }
        guard !closed else { throw terminalError }
        if !directOut {
            try await replay?.value
            try await relay.write(data,prefix:prefix)
            return
        }
        guard sent < UInt32.max-1 else { throw URLError(.networkConnectionLost) }
        sent += 1
        var packet = Data([prefix == nil ? 0 : 4])
        if let prefix { packet.append(prefix) }
        packet.append(data)
        let id = sent
        if pipelined {
            pending[id] = packet
            try await transmit(packet,id:id,retry:false)
            Task { [weak self] in try? await self?.monitor(id) }
            return
        }
        for delay in [60,120,200] {
            try await transmit(packet,id:id,retry:delay != 60)
            let until = ContinuousClock.now + .milliseconds(delay)
            while ack != sent && !closed && ContinuousClock.now < until {
                try await Task.sleep(for:.milliseconds(1))
            }
            if ack == sent { return }
            if closed { throw terminalError }
        }
        try await switchToRelay(packet)
    }
}
#endif

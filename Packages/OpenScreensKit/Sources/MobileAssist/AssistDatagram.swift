import Darwin
import Foundation
import os

extension Data {
    func assistInt(_ offset: Int, _ count: Int) -> UInt64 {
        dropFirst(offset).prefix(count).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }
    mutating func assistAppend<T:FixedWidthInteger>(_ number:T) {
        Swift.withUnsafeBytes(of:number.bigEndian) { append(contentsOf:$0) }
    }
}

/// Public, server-reflexive IPv4 candidates only. Discovery never enumerates
/// interfaces, advertises a private address or opens a listening service.
struct AssistMapping: Sendable {
    let ip: UInt32
    let port: UInt16
    var valid: Bool {
        let a = ip >> 24, b = (ip >> 16)&255, c = (ip >> 8)&255
        return port >= 1024 && a > 0 && a < 224 && a != 10 && a != 127 &&
            !(a == 100 && (64...127).contains(b)) && !(a == 169 && b == 254) &&
            !(a == 172 && (16...31).contains(b)) && !(a == 192 && (b == 168 || b == 0 || (b == 88 && c == 99))) &&
            !(a == 198 && (b == 18 || b == 19 || (b == 51 && c == 100))) && !(a == 203 && b == 0 && c == 113)
    }
    init(_ ip: UInt32, _ port: UInt16) { self.ip = ip; self.port = port }
    init?(_ address: Data) {
        guard address.count == 6 else { return nil }
        self.init(UInt32(address.assistInt(0,4)),UInt16(address.assistInt(4,2)))
        guard valid else { return nil }
    }
    var bytes: Data {
        var data = Data()
        data.assistAppend(ip)
        data.assistAppend(port)
        return data
    }
    func connect(_ fd: Int32) -> Bool {
        guard valid else { return false }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = ip.bigEndian
        address.sin_port = port.bigEndian
        return withUnsafePointer(to:&address) {
            $0.withMemoryRebound(to:sockaddr.self,capacity:1) {
                Darwin.connect(fd,$0,socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
    }
    static func discover(_ fd:Int32) -> Self? {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_DGRAM
        var results: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo("stun.cloudflare.com","3478",&hints,&results) == 0, let result = results else { return nil }
        defer { freeaddrinfo(result) }
        let destination = result.pointee
        let server = destination.ai_addr.withMemoryRebound(to:sockaddr_in.self,capacity:1) { $0.pointee }
        var request = Data([0,1,0,0,0x21,0x12,0xa4,0x42])
        request.append(contentsOf:(0..<12).map { _ in UInt8.random(in:0...255) })
        for _ in 0..<3 {
            _ = request.withUnsafeBytes {
                sendto(fd,$0.baseAddress,$0.count,0,destination.ai_addr,destination.ai_addrlen)
            }
            var item = pollfd(fd:fd,events:Int16(POLLIN),revents:0)
            guard poll(&item,1,680) > 0 else { continue }
            var packet = Data(count:1500), source = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to:&source) { ptr in
                ptr.withMemoryRebound(to:sockaddr.self,capacity:1) { address in
                    packet.withUnsafeMutableBytes { recvfrom(fd,$0.baseAddress,$0.count,0,address,&length) }
                }
            }
            guard count >= 20, source.sin_addr.s_addr == server.sin_addr.s_addr, source.sin_port == server.sin_port,
                  packet.assistInt(0,2) == 0x0101, Int(packet.assistInt(2,2)) == count-20,
                  packet[4..<20] == request[4..<20] else { continue }
            var offset = 20
            while offset+4 <= count {
                let attr = packet.assistInt(offset,4)
                if attr == 0x00200008 && offset+12 <= count && packet[offset+5] == 1 {
                    let mapped = AssistMapping(UInt32(packet.assistInt(offset+8,4)) ^ 0x2112a442,
                                               UInt16(packet.assistInt(offset+6,2)) ^ 0x2112)
                    if mapped.valid { return mapped }
                }
                offset += 4 + ((Int(attr & 65535)+3) & ~3)
            }
        }
        return nil
    }
}

/// Datagram body = kind, sequence/challenge, byte count, part, fragment and
/// 32-byte directional HMAC. A completed record must also pass AssistCipher.
struct AssistFragments {
    static let header = 15, part = 1100, maximum = header + part + 32
    static func make(_ kind:UInt8, _ number:UInt64, data:Data = Data(), index:Int = 0) -> Data {
        var packet = Data([kind])
        packet.assistAppend(number)
        packet.assistAppend(UInt32(data.count))
        packet.assistAppend(UInt16(index))
        packet.append(data.dropFirst(index*part).prefix(part))
        return packet
    }
    private var id: UInt64 = 0
    private var assembled: UInt64 = 0
    private var buffer = Data()
    private var seen = Set<Int>()
    mutating func add(_ packet: Data) -> Data? {
        let number = packet.assistInt(1,8)
        let size = Int(packet.assistInt(9,4)), index = Int(packet.assistInt(13,2))
        let start = index*Self.part
        guard number > assembled, number >= id, number < (UInt64(1)<<53),
              (61...AssistCipher.frameLimit).contains(size), start < size,
              packet.count == min(Self.part,size-start)+Self.header+32 else { return nil }
        if id != number {
            id = number
            buffer = Data(count:size)
            seen.removeAll(keepingCapacity:true)
        }
        guard buffer.count == size, seen.insert(index).inserted else { return nil }
        let body = packet.dropFirst(Self.header).dropLast(32)
        buffer.replaceSubrange(start..<start+body.count,with:body)
        guard seen.count == (size+Self.part-1)/Self.part else { return nil }
        assembled = number
        defer { buffer = Data() }
        return buffer.assistInt(36,8) == number ? buffer : nil
    }
}

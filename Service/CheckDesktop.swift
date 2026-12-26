import Foundation
import RFBProtocol
import RFBTransport

// Synthetic RFB 3.8 server. No desktop, password, or listening port.
private func serve(_ peer: RelayDesktopConnection) async throws {
    try await peer.connect()
    let version = Data("RFB 003.008\n".utf8)
    try await peer.send(version.prefix(4))
    try await peer.send(version.suffix(8))
    let greeting = try await peer.read(exactly: 12)
    precondition(greeting == version)
    try await peer.send(Data([1,1]))
    let security = try await peer.read(exactly: 1)
    precondition(security == Data([1]))
    try await peer.send(Data(repeating: 0, count: 4))
    _ = try await peer.read(exactly: 1)
    try await peer.send(Data([0,2,0,2, 32,24,0,1, 0,255,0,255,0,255, 16,8,0,0,0,0,
                              0,0,0,4, 84,101,115,116]))
    var frameSent = false
    var clicked = false
    var typed = false
    while !clicked || !typed {
        let kind = try await peer.read(upTo: 1)
        switch kind.first! {
        case 0: _ = try await peer.read(exactly: 19)
        case 2:
            let header = try await peer.read(exactly: 3)
            let count = Int(header[1]) * 256 + Int(header[2])
            _ = try await peer.read(exactly: count * 4)
        case 3:
            _ = try await peer.read(exactly: 9)
            if !frameSent {
                frameSent = true
                try await peer.send(Data([0,0,0,1, 0,0,0,0,0,2,0,2, 0,0,0,0]) + pixels)
            }
        case 4:
            let key = try await peer.read(exactly: 7)
            precondition(key == Data([1,0,0,0,0,0,65]))
            typed = true
        case 5:
            let pointer = try await peer.read(exactly: 5)
            precondition(pointer == Data([1,0,1,0,1]))
            clicked = true
        default: fatalError("Unexpected RFB message \(kind.first!)")
        }
    }
}

private let pixels = Data([255,0,0,255, 0,255,0,255, 0,0,255,255, 255,255,255,255])

func checkDesktop(_ host: RelayStream, _ controller: RelayStream) async throws {
    let desktop = RelayDesktopConnection(host)
    async let served: Void = serve(desktop)
    let transport = RelayDesktopConnection(controller)
    let engine = TransportSession(host: "synthetic.invalid", port: 5900, password: "",
                                  preferredEncodings: [.raw], connection: transport, securityPolicy: .none)
    try await engine.connect()
    var received = false
    for await event in engine.events {
        if case let .framebufferUpdate(rects) = event {
            precondition(rects.count == 1 && rects[0].1 == pixels)
            received = true
            break
        }
    }
    precondition(received)
    try await engine.sendPointerEvent(buttonMask: 1, x: 1, y: 1)
    try await engine.sendKeyEvent(downFlag: true, key: 65)
    try await served
    await engine.disconnect()
    await desktop.close()
    print("RFB engine decoded synthetic pixels and returned pointer and key events")
}

func checkTruncation(_ read: Task<Data, Error>, _ connection: RelayDesktopConnection) async throws {
    do { _ = try await read.value; fatalError("Truncated read succeeded") }
    catch VNCProtocolError.connectionClosed {}
    await connection.close()
    await connection.close()
    do { try await connection.send(Data([0])); fatalError("Closed connection accepted input") }
    catch VNCProtocolError.connectionClosed {}
    print("Large buffered read, truncated EOF and idempotent close passed")
}

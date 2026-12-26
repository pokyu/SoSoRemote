#if os(macOS)
import Foundation
import Network
import RFBProtocol

/// Read just the local server greeting. No credentials, negotiation or input.
enum LocalSharingCheck: String, Sendable {
    case apple, vnc, unexpected, unavailable

    var allowsDiscovery: Bool {
        switch self {
        case .apple, .vnc: true
        case .unexpected, .unavailable: false
        }
    }

    static func run(port: UInt16 = 5900) async -> Self {
        guard let endpoint = NWEndpoint.Port(rawValue: port), port != 0 else { return .unavailable }
        let connection = NWConnection(host: .ipv4(.loopback), port: endpoint, using: .tcp)
        let queue = DispatchQueue(label: "dev.pokyu.sosoremote.local-sharing")
        return await withTaskCancellationHandler {
            await withCheckedContinuation { result in
                let size = ProtocolVersion.wireSize
                connection.receive(minimumIncompleteLength: size, maximumLength: size) { data, _, _, _ in
                    defer { connection.cancel() }
                    guard let data, !data.isEmpty else { return result.resume(returning: .unavailable) }
                    guard let version = try? ProtocolVersion(data: data),
                          version.wireBytes() == data, version.major == 3 else {
                        return result.resume(returning: .unexpected)
                    }
                    result.resume(returning: version.isApple ? .apple : .vnc)
                }
                connection.start(queue: queue)
                queue.asyncAfter(deadline: .now() + 2) { connection.cancel() }
            }
        } onCancel: { connection.cancel() }
    }
}
#endif

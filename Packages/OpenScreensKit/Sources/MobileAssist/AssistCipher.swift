import CryptoKit
import Foundation

public enum AssistError: Error {
    case credentials, peer, size, sequence, protocolViolation, viewOnly
}

/// Ephemeral, per-request P-256 key agreement with separate keys for screen
/// frames and gestures. The directory receives public keys and opaque records.
public struct AssistOffer: Sendable {
    private let key = P256.KeyAgreement.PrivateKey()
    public init() {}
    public var publicKey: String { key.publicKey.x963Representation.base64EncodedString() }
    public func session(peer: String, id: UUID, viewer: UUID, host: UUID, mode: String, isHost: Bool) throws -> AssistCipher {
        guard let raw = Data(base64Encoded:peer), raw.count == 65, raw.first == 4, viewer != host,
              mode == "view" || mode == "control" else { throw AssistError.peer }
        let other = try P256.KeyAgreement.PublicKey(x963Representation:raw)
        let secret = try key.sharedSecretFromKeyAgreement(with:other)
        let context = "SoSoRemote/assist/v1|\(viewer.uuidString.lowercased())|\(host.uuidString.lowercased())|\(mode)|"
        let salt = Data(id.uuidString.lowercased().utf8)
        func derive(_ purpose: String) -> SymmetricKey {
            secret.hkdfDerivedSymmetricKey(using:SHA256.self,salt:salt,sharedInfo:Data((context+purpose).utf8),outputByteCount:32)
        }
        let outbound = isHost ? "host" : "viewer", inbound = isHost ? "viewer" : "host"
        let paths = AssistDatagramKeys(write:derive("hint-"+outbound),read:derive("hint-"+inbound),
                                       sign:derive("mac-"+outbound),verify:derive("mac-"+inbound))
        return AssistCipher(paths:paths,session:salt,frames:derive("frame"),gestures:mode == "control" ? derive("touch") : nil,
                            isHost:isHost)
    }
}

public struct AssistRecord: Sendable {
    public let number: UInt64
    public let body: Data
}

/// One owner on a serial executor. A session must never fork its counter state.
public final class AssistCipher {
    public static let frameLimit = 512 * 1024
    public static let gestureLimit = 2048
    private static let maxSequence = (UInt64(1) << 53) - 1
    let paths: AssistDatagramKeys
    private let session: Data
    private let frames: SymmetricKey
    private let gestures: SymmetricKey?
    private let isHost: Bool
    private var sent: UInt64 = 0
    private var received: UInt64 = 0
    fileprivate init(paths: AssistDatagramKeys, session: Data, frames: SymmetricKey, gestures: SymmetricKey?, isHost: Bool) {
        self.paths = paths
        self.session = session
        self.frames = frames
        self.gestures = gestures
        self.isHost = isHost
    }
    private func key(frame: Bool) throws -> SymmetricKey {
        if frame { return frames }
        guard let gestures else { throw AssistError.viewOnly }
        return gestures
    }
    private func nonce(_ number: UInt64) throws -> AES.GCM.Nonce {
        try AES.GCM.Nonce(data:Data(repeating:0,count:4) + withUnsafeBytes(of:number.bigEndian,Data.init(_:)))
    }
    public func seal(_ body: Data) throws -> Data {
        guard !body.isEmpty, body.count <= (isHost ? Self.frameLimit : Self.gestureLimit) - 60 else { throw AssistError.size }
        guard sent < Self.maxSequence else { throw AssistError.sequence }
        sent += 1
        let header = session + withUnsafeBytes(of:sent.bigEndian,Data.init(_:))
        let box = try AES.GCM.seal(body,using:key(frame:isHost),nonce:nonce(sent),authenticating:header)
        return header + box.ciphertext + box.tag
    }
    public func open(_ record: Data) throws -> AssistRecord {
        guard record.count > 60, record.count <= (isHost ? Self.gestureLimit : Self.frameLimit) else { throw AssistError.size }
        guard record.prefix(36) == session else { throw AssistError.peer }
        let header = record.prefix(44)
        let number = header.suffix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard number > received, number <= Self.maxSequence else { throw AssistError.sequence }
        let box = try AES.GCM.SealedBox(nonce:nonce(number),ciphertext:record.dropFirst(44).dropLast(16),tag:record.suffix(16))
        let body = try AES.GCM.open(box,using:key(frame:!isHost),authenticating:header)
        received = number
        return AssistRecord(number:number,body:body)
    }
}

struct AssistDatagramKeys: Sendable {
    let write, read, sign, verify: SymmetricKey
    func sealHint(_ data: Data) throws -> String {
        guard data.count == 6, let combined = try AES.GCM.seal(data,using:write).combined,
              combined.count == 34 else { throw AssistError.size }
        return combined.base64EncodedString()
    }
    func openHint(_ value: String) throws -> Data {
        guard let data = Data(base64Encoded:value), data.count == 34 else { throw AssistError.size }
        return try AES.GCM.open(AES.GCM.SealedBox(combined:data),using:read)
    }
    func signed(_ data: Data) -> Data {
        data + Data(HMAC<SHA256>.authenticationCode(for:data,using:sign))
    }
    func authenticated(_ data: Data) -> Bool {
        data.count >= 32 && HMAC<SHA256>.isValidAuthenticationCode(data.suffix(32),authenticating:data.dropLast(32),using:verify)
    }
}

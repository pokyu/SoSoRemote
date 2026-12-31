import Foundation
import Security

/// A one-use, short-lived handoff between the iOS app and its broadcast upload
/// extension. The extension has no entitlement for the account token's group.
public struct BroadcastPermit: Codable, Sendable {
    public let endpoint: URL
    public let session: UUID
    public let viewer: UUID
    public let host: UUID
    public let viewerKey: String
    public let ticket: String
    private let expires: Date

    public init(endpoint:URL, session:UUID, viewer:UUID, host:UUID, viewerKey:String, ticket:String, ttl:Int) throws {
        guard endpoint.scheme == "https", viewer != host, (1...60000).contains(ttl),
              ticket.wholeMatch(of:/[A-Za-z0-9_-]{43}/) != nil,
              let point = Data(base64Encoded:viewerKey), point.count == 65, point.first == 4 else {
            throw AssistError.credentials
        }
        self.endpoint = endpoint
        self.session = session
        self.viewer = viewer
        self.host = host
        self.viewerKey = viewerKey
        self.ticket = ticket
        expires = Date().addingTimeInterval(TimeInterval(ttl)/1000)
    }
    // Ticket consumption and consent have different lifetimes. The main
    // application can revoke consent locally even after the ticket is gone
    // and even if the account connection was interrupted.
    private enum Slot: String, CaseIterable { case ticket, consent }
    private static func query(_ slot: Slot, session: UUID? = nil) throws -> [String:Any] {
        guard let group = Bundle.main.object(forInfoDictionaryKey:"SoSoAssistGroup") as? String,
              !group.contains("$"), group.hasSuffix(".assist"), !group.hasPrefix(".") else { throw AssistError.credentials }
        var fields: [String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrAccessGroup as String:group,
                kSecAttrService as String:"SoSoRemote.broadcast."+slot.rawValue]
        if let session { fields[kSecAttrAccount as String] = session.uuidString }
        return fields
    }
    private func add(_ slot:Slot, _ data:Data) throws {
        var fields = try Self.query(slot,session:session)
        fields[kSecValueData as String] = data
        fields[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(fields as CFDictionary,nil) == errSecSuccess else { throw AssistError.credentials }
    }
    public func save() throws {
        guard expires > Date() else { throw AssistError.credentials }
        for slot in Slot.allCases {
            let result = SecItemDelete(try Self.query(slot) as CFDictionary)
            guard result == errSecSuccess || result == errSecItemNotFound else { throw AssistError.credentials }
        }
        do {
            try add(.consent,Data(session.uuidString.utf8))
            try add(.ticket,JSONEncoder().encode(self))
        } catch {
            Self.revoke(session)
            throw error
        }
    }
    private static func read(_ slot:Slot, session:UUID? = nil) throws -> Data {
        var fields = try query(slot,session:session)
        fields[kSecReturnData as String] = true
        fields[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(fields as CFDictionary,&result) == errSecSuccess,
              let data = result as? Data else { throw AssistError.credentials }
        return data
    }
    public static func consume() throws -> Self {
        let value = try JSONDecoder().decode(Self.self,from:read(.ticket))
        let item = try query(.ticket,session:value.session)
        guard SecItemDelete(item as CFDictionary) == errSecSuccess, value.expires > Date(),
              approved(value.session) else { throw AssistError.credentials }
        return value
    }
    public static var current: UUID? {
        guard let marker = try? read(.consent),
              let id = UUID(uuidString:String(decoding:marker,as:UTF8.self)), approved(id) else { return nil }
        return id
    }
    public static func approved(_ id: UUID) -> Bool {
        (try? read(.consent,session:id)) == Data(id.uuidString.utf8)
    }
    public static func revoke(_ id: UUID) {
        for slot in [Slot.consent,.ticket] {
            if let fields = try? query(slot,session:id) { SecItemDelete(fields as CFDictionary) }
        }
    }
}

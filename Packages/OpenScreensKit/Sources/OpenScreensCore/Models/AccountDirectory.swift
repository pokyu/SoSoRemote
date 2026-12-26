import Foundation

/// Server-owned membership and presence. No passwords or connection grants.
public struct AccountDevice: Codable, Equatable, Identifiable, Sendable {
    public enum Platform: String, Codable, Sendable { case mac, iPhone, iPad }
    public let id: UUID
    public let name: String
    public let platform: Platform
    public let canHost: Bool
    public let onlineUntil: Date
}

public struct AccountSnapshot: Codable, Sendable {
    public let accountID: UUID
    public let revision: UInt64
    public let devices: [AccountDevice]
}

/// Create a new directory on sign-in. Bind callbacks to that sign-in's
/// sessionID so late responses cannot repopulate a signed-out session.
public struct AccountDirectory: Sendable {
    public let accountID: UUID
    public let sessionID = UUID()
    public private(set) var revision: UInt64?
    public private(set) var devices: [AccountDevice] = []

    public init(accountID: UUID) { self.accountID = accountID }

    @discardableResult
    public mutating func apply(_ snapshot: AccountSnapshot, sessionID: UUID) -> Bool {
        guard self.sessionID == sessionID, accountID == snapshot.accountID,
              revision.map({ snapshot.revision > $0 }) ?? true,
              Set(snapshot.devices.map(\.id)).count == snapshot.devices.count,
              snapshot.devices.allSatisfy({ !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { return false }
        devices = snapshot.devices
        revision = snapshot.revision
        return true
    }

    /// UI eligibility only. The service must authorize every connection.
    public func availableHosts(excluding localID: UUID, at now: Date) -> [AccountDevice] {
        devices.filter { $0.id != localID && $0.canHost && $0.onlineUntil > now }
    }
}

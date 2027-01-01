import Foundation

/// Server-owned membership and presence. No passwords or connection grants.
public struct AccountDevice: Codable, Equatable, Identifiable, Sendable {
    public enum Platform: String, Codable, Sendable { case mac, iPhone, iPad }
    public enum RelayStatus: String, Sendable { case ready, busy, off, unsupported }
    // Older directories encode all non-Apple handsets under the iPhone
    // compatibility value. The optional kind is presentation-only.
    public private(set) var deviceKind: String? = nil
    public var isAndroid: Bool { platform == .iPhone && deviceKind == "android" }
    public var platformName: String { isAndroid ? "Android" : (platform == .mac ? "Mac" : platform.rawValue) }
    public private(set) var relayHint: String? = nil
    public var relayStatus: RelayStatus? {
        guard platform == .mac, let relayHint else { return nil }
        return RelayStatus(rawValue: relayHint)
    }
    public enum Network: String, Sendable { case lan, tailscale }
    // Decode the hint as a string so future network types cannot break login.
    public private(set) var networkHint: String? = nil
    private enum CodingKeys: String, CodingKey {
        case id, name, platform, canHost, onlineUntil, lastSeenAt, pictureKey, deviceKind
        case networkHint = "network"
        case relayHint = "relayStatus"
    }
    public var network: Network? {
        guard canHost, platform == .mac, let networkHint else { return nil }
        return Network(rawValue: networkHint)
    }
    public let id: UUID
    public let name: String
    public let platform: Platform
    public let canHost: Bool
    public let onlineUntil: Date
    public private(set) var lastSeenAt: Date? = nil
    public private(set) var pictureKey: String? = nil
    public var displayCode: String { String(id.uuidString.prefix(8)) }
}

public struct AccountSnapshot: Codable, Sendable {
    public let accountID: UUID
    public let revision: UInt64
    public let devices: [AccountDevice]
    public private(set) var membership: String? = nil
    public private(set) var serverTime: Date? = nil
    public private(set) var ticketInbox: Bool? = nil
}

/// Create a new directory on sign-in. Bind callbacks to that sign-in's
/// sessionID so late responses cannot repopulate a signed-out session.
public struct AccountDirectory: Sendable {
    public let accountID: UUID
    public let sessionID = UUID()
    public private(set) var membership: String?
    public private(set) var revision: UInt64?
    public private(set) var devices: [AccountDevice] = []

    private var serverOffset: TimeInterval = 0

    public init(accountID: UUID) { self.accountID = accountID }

    @discardableResult
    public mutating func apply(_ snapshot: AccountSnapshot, sessionID: UUID, receivedAt: Date = .now) -> Bool {
        guard self.sessionID == sessionID, accountID == snapshot.accountID,
              revision.map({ snapshot.revision > $0 }) ?? true,
              Set(snapshot.devices.map(\.id)).count == snapshot.devices.count,
              snapshot.devices.allSatisfy({ !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { return false }
        // Compare lease deadlines on the directory clock. Never extend a lease
        // on a rejected or unchanged response. Older services omit serverTime.
        serverOffset = snapshot.serverTime?.timeIntervalSince(receivedAt) ?? 0
        membership = snapshot.membership
        devices = snapshot.devices
        revision = snapshot.revision
        return true
    }

    public func isOnline(_ device: AccountDevice, at now: Date) -> Bool {
        device.onlineUntil > now.addingTimeInterval(serverOffset)
    }

    /// UI eligibility only. The service must authorize every connection.
    public func availableHosts(excluding localID: UUID, at now: Date, matching search: String = "") -> [AccountDevice] {
        devices.filter {
            $0.id != localID && $0.canHost && isOnline($0, at: now) &&
            (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)
                || $0.displayCode.localizedCaseInsensitiveContains(search))
        }
    }
}

/// A directory hint is only for presentation. Always resolve again before dialing.
public enum InternetDeviceState: Equatable, Sendable {
    case local, ready, controller, disabled, busy, preparing, unsupported, offline, unknown
}

extension AccountDirectory {
    public func internetState(_ device: AccountDevice, local: UUID, at now: Date, confirmed: Bool) -> InternetDeviceState {
        guard device.id != local else { return .local }
        guard confirmed else { return .unknown }
        guard isOnline(device, at: now) else { return .offline }
        guard device.platform == .mac else { return .controller }
        guard device.canHost else { return .disabled }
        switch device.relayStatus {
        case .ready: return .ready
        case .busy: return .busy
        case .off: return .preparing
        case .unsupported, nil: return .unsupported
        }
    }

    /// Stable order for other devices. Only successful, currently reachable desktops move up.
    public func internetDevices(local: UUID, at now: Date, confirmed: Bool, recent: [UUID]) -> [AccountDevice] {
        guard confirmed else { return devices }
        var ranks: [UUID: Int] = [:]
        for (index, id) in recent.enumerated() where ranks[id] == nil { ranks[id] = index }
        func rank(_ device: AccountDevice) -> Int {
            guard internetState(device, local: local, at: now, confirmed: true) == .ready else { return Int.max }
            return ranks[device.id] ?? recent.count
        }
        return devices.sorted { rank($0) < rank($1) }
    }
}

#if os(macOS)
/// The owner's choice persists. Screen and input permissions are always read
/// from macOS. Rechecking a disabled host must never opt the owner in.
public enum MacHostAccess: Equatable, Sendable {
    case disabled, waitingForPermission, enabled

    private static func key(_ session: DirectorySession) -> String {
        "nativeHost." + session.deviceID.uuidString
    }

    public func rechecked(authorized: @autoclosure () -> Bool) -> Self {
        guard self != .disabled else { return .disabled }
        return authorized() ? .enabled : .waitingForPermission
    }

    public static func restore(server: URL, session: DirectorySession, defaults: UserDefaults = .standard,
                               authorized: @autoclosure () -> Bool) -> Self {
        let name = key(session)
        if defaults.object(forKey:name) as? Bool == true {
            // Earlier builds stored just a flag for this device. Migrate it only
            // on restoration of the saved login, never on a new sign-in.
            enable(server:server, session:session, defaults:defaults)
        }
        guard defaults.stringArray(forKey:name) == [server.absoluteString, session.accountID.uuidString] else {
            return .disabled
        }
        return Self.enabled.rechecked(authorized:authorized())
    }

    public static func enable(server: URL, session: DirectorySession, defaults: UserDefaults = .standard) {
        defaults.set([server.absoluteString, session.accountID.uuidString], forKey:key(session))
    }

    public static func clear(session: DirectorySession, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey:key(session))
    }
}

/// Local opt-in, valid only for the same service and device registration.
/// The account token and host address never enter preferences.
public enum MacDiscoveryPreference: String {
    case lan, tailscale
    private static let key = "SoSoRemote.discoveryOnLaunch"

    public static func load(server: URL, session: DirectorySession,
                            defaults: UserDefaults = .standard) -> Self? {
        guard let values = defaults.stringArray(forKey: key), values.count == 4,
              values[0] == server.absoluteString,
              values[1] == session.accountID.uuidString,
              values[2] == session.deviceID.uuidString else { return nil }
        return Self(rawValue: values[3])
    }

    public func save(server: URL, session: DirectorySession,
                     defaults: UserDefaults = .standard) {
        defaults.set([server.absoluteString, session.accountID.uuidString,
                      session.deviceID.uuidString, rawValue], forKey: Self.key)
    }

    public static func clear(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
    }
}

/// Owned by the signed-in Mac, independent of SwiftUI window lifetimes.
@MainActor
public final class MacPublicationHeartbeat {
    private var task: Task<Void, Never>?
    private let interval: Duration

    public init(interval: Duration = .seconds(15)) {
        precondition(interval > .zero)
        self.interval = interval
    }

    public func start(_ renew: @escaping @MainActor @Sendable () async -> Void) {
        guard task == nil else { return }
        task = Task { [interval] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval) } catch { return }
                guard !Task.isCancelled else { return }
                await renew()
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
    }

    deinit { task?.cancel() }
}
#endif

/// Only sessions opened through the account directory register here.
/// Remove entries before invoking callbacks because close() also unregisters.
@MainActor
public final class AccountSessionRegistry {
    private struct Entry {
        let host: UUID
        let phone: Bool
        let close: @MainActor () -> Void
    }
    private var entries: [UUID: Entry] = [:]

    public init() {}

    public func register(_ session: UUID, host: UUID, close: @escaping @MainActor () -> Void) {
        entries[session] = Entry(host: host, phone: false, close: close)
    }

    /// Phones require a fresh invitation. They never publish Mac desktops.
    public func registerPhone(_ session:UUID, device:UUID, close:@escaping @MainActor () -> Void) {
        entries[session] = Entry(host:device,phone:true,close:close)
    }

    public func endPhoneAssistance() {
        closeMatching { $0.phone }
    }

    public func unregister(_ session: UUID) {
        entries.removeValue(forKey: session)
    }

    public func revoke(host: UUID) {
        closeMatching { $0.host == host }
    }

    public func revokeAll() {
        closeMatching { _ in true }
    }

    /// Only accepted, newer directory snapshots may trigger revocation.
    /// A cached lease may be stale, so leave timeouts to live revalidation.
    public func reconcile(_ directory: AccountDirectory) {
        let published = Set(directory.devices.filter(\.canHost).map(\.id))
        let phones = Set(directory.devices.filter { $0.platform != .mac }.map(\.id))
        closeMatching { !($0.phone ? phones : published).contains($0.host) }
    }

    private func closeMatching(_ matches: (Entry) -> Bool) {
        for (id, entry) in entries where matches(entry) {
            entries.removeValue(forKey: id)?.close()
        }
    }
}

/// Local launch preference for one account host. No credentials or addresses.
public enum AccountPicturePreset: String, CaseIterable, Sendable {
    case inherit, smooth, economical, lossless

    public var targetFPS: Int? {
        switch self {
        case .inherit: nil
        case .smooth, .lossless: 60
        case .economical: 30
        }
    }

    private static func key(_ account: UUID, _ host: UUID) -> String {
        "SoSoRemote.picture.\(account.uuidString).\(host.uuidString)"
    }

    private static func key(_ account: UUID, device: AccountDevice) -> String {
        guard device.platform == .mac, let value = device.pictureKey,
              value.utf8.count == 64, value.allSatisfy({ $0.isASCII && $0.isHexDigit })
        else { return key(account, device.id) }
        return "SoSoRemote.picture.\(account.uuidString).installation.\(value)"
    }

    /// Upgrade a preference while the pre-upgrade login ID is still known.
    public static func migrate(account: UUID, device: AccountDevice, defaults: UserDefaults = .standard) {
        let old = key(account, device.id)
        let current = key(account, device: device)
        guard old != current, let raw = defaults.string(forKey: old), Self(rawValue: raw) != nil else { return }
        if defaults.object(forKey: current) == nil { defaults.set(raw, forKey: current) }
        defaults.removeObject(forKey: old)
    }

    public static func load(account: UUID, device: AccountDevice, defaults: UserDefaults = .standard) -> Self {
        Self(rawValue: defaults.string(forKey: key(account, device: device)) ?? "") ?? .inherit
    }

    public func save(account: UUID, device: AccountDevice, defaults: UserDefaults = .standard) {
        let current = Self.key(account, device: device)
        if self == .inherit { defaults.removeObject(forKey: current) }
        else { defaults.set(rawValue, forKey: current) }
    }

    public static func load(account: UUID, host: UUID, defaults: UserDefaults = .standard) -> Self {
        Self(rawValue: defaults.string(forKey: key(account, host)) ?? "") ?? .inherit
    }

    public func save(account: UUID, host: UUID, defaults: UserDefaults = .standard) {
        let key = Self.key(account, host)
        if self == .inherit { defaults.removeObject(forKey: key) }
        else { defaults.set(rawValue, forKey: key) }
    }
}

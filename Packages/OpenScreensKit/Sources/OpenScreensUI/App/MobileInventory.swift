#if os(iOS) || SOSO_MOBILE_CHECK
import Foundation
#if os(iOS)
import OpenScreensCore
#endif

struct MobileTarget: Identifiable {
    let id = UUID()
    let device: AccountDevice
    let viewing: Bool

    /// Keep the requested input mode even if the device goes offline between
    /// opening the menu and choosing an action. Only current Macs are eligible.
    func refreshed(in directory: AccountDirectory?, local: UUID, at now: Date,
                   confirmed: Bool) -> (target: MobileTarget, state: InternetDeviceState)? {
        guard let directory, device.id != local,
              let current = directory.devices.first(where:{ $0.id == device.id && $0.platform == .mac }) else { return nil }
        let state = directory.internetState(current,local:local,at:now,confirmed:confirmed)
        return (MobileTarget(device:current,viewing:viewing),state)
    }
}

enum MobileShelf: Hashable {
    case all, phones, ready, favorites, recent, group(String)

    static let standard: [Self] = [.all, .ready, .favorites, .recent]
    var title: String {
        switch self {
        case .all: "全部设备"
        case .phones: "手机协助"
        case .ready: "可连接"
        case .favorites: "我的收藏"
        case .recent: "最近连接"
        case .group(let name): name
        }
    }
    var symbol: String {
        switch self {
        case .all: "desktopcomputer"
        case .phones: "ipad.and.iphone"
        case .ready: "dot.radiowaves.left.and.right"
        case .favorites: "star"
        case .recent: "clock"
        case .group: "folder"
        }
    }
    var identifier: String {
        switch self {
        case .all: "all"
        case .phones: "phones"
        case .ready: "ready"
        case .favorites: "favorites"
        case .recent: "recent"
        case .group(let name): "group." + name
        }
    }
    static func newGroup(_ raw: String, existing: [String]) -> String? {
        let name = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 30, name.rangeOfCharacter(from:.controlCharacters) == nil,
              !existing.contains(where:{ $0.localizedCaseInsensitiveCompare(name) == .orderedSame }) else { return nil }
        return name
    }
}

/// Membership and reachability come from the current snapshot, never from a stored shortcut.
/// Local filters can change which devices appear, but cannot grant access.
struct MobileInventory {
    private let computers: [AccountDevice]
    private let handsets: [AccountDevice]
    private let ready: Set<UUID>
    private let favorites: Set<UUID>
    private let recent: [AccountDevice]
    private let groups: [String:Set<UUID>]

    init(directory: AccountDirectory?, local: UUID, at now: Date, confirmed: Bool,
         favorites: Set<UUID>, recent: [UUID], groups: [String:Set<UUID>]) {
        let all = directory?.internetDevices(local:local,at:now,confirmed:confirmed,recent:recent) ?? []
        let hosts = all.filter { $0.platform == .mac && $0.id != local }
        computers = hosts
        handsets = all.filter { $0.platform != .mac }.sorted { $0.id == local && $1.id != local }
        ready = Set(hosts.filter { directory?.internetState($0, local:local, at:now, confirmed:confirmed) == .ready }.map(\.id))
        self.favorites = favorites
        self.groups = groups
        var byID = Dictionary(uniqueKeysWithValues:hosts.map { ($0.id, $0) })
        self.recent = recent.compactMap { byID.removeValue(forKey:$0) }
    }

    private func matches(_ devices: [AccountDevice], _ query: String) -> [AccountDevice] {
        let needle = query.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !needle.isEmpty else { return devices }
        return devices.filter {
            $0.name.localizedCaseInsensitiveContains(needle) || $0.displayCode.localizedCaseInsensitiveContains(needle)
        }
    }

    func hosts(_ shelf: MobileShelf, query: String = "") -> [AccountDevice] {
        switch shelf {
        case .all: return matches(computers,query)
        case .phones: return []
        case .ready: return matches(computers.filter { ready.contains($0.id) },query)
        case .favorites: return matches(computers.filter { favorites.contains($0.id) },query)
        case .recent: return matches(recent,query)
        case .group(let name):
            guard let members = groups[name] else { return [] }
            return matches(computers.filter { members.contains($0.id) },query)
        }
    }

    func controllers(query: String = "") -> [AccountDevice] { matches(handsets,query) }
}
#endif

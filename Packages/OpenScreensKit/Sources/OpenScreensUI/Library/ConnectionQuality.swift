import Network
import OpenScreensCore
import SwiftUI

// Keep existing preference values and wire greetings. Only resolve automatic
// mode when starting a new session, never replace the saved preference.
@MainActor
final class ConnectionQuality {
    static let shared = ConnectionQuality()
    private let monitor = NWPathMonitor()
    private init() {
        monitor.pathUpdateHandler = { _ in }
        monitor.start(queue:DispatchQueue(label:"SoSoRemote.quality"))
    }
    static func resolve(_ preference: NativeQuality, constrained: Bool, lowPower: Bool) -> NativeQuality {
        guard preference == .balanced else { return preference }
        return constrained || lowPower ? .saver : .balanced
    }
    func effective(_ preference: NativeQuality) -> NativeQuality {
        Self.resolve(preference,constrained:monitor.currentPath.isConstrained,
                     lowPower:ProcessInfo.processInfo.isLowPowerModeEnabled)
    }
}

struct ConnectionQualityMenu: View {
    @Binding var preference: NativeQuality
    var body: some View {
        Menu("连接画质",systemImage:"display") {
            Picker("下次连接",selection:$preference) {
                Text("自动").tag(NativeQuality.balanced)
                Text("省流量").tag(NativeQuality.saver)
                Text("高清").tag(NativeQuality.sharp)
            }.pickerStyle(.inline)
        }
    }
}

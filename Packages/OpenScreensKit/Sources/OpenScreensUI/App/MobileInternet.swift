#if os(iOS)
import SwiftUI
import OpenScreensCore
import UIKit

struct MobileInternet: View {
    @Environment(\.scenePhase) private var phase
    @Environment(AppModel.self) private var model
    @State private var account = DeviceAccount.shared
    @State private var selected: MobileTarget?

    var body: some View {
        Group {
            if let login = account.login {
                MobileDevices(account:account,login:login,selected:$selected).id(login.session.deviceID)
            } else {
                InternetSignIn(account:account)
            }
        }
        .onAppear { _ = ConnectionQuality.shared }
        .task(id:phase == .active ? account.login?.session.deviceID : nil) {
            guard phase == .active, account.login != nil else { return }
            await account.refresh()
            await withTaskGroup(of:Void.self) { group in
                group.addTask { [account] in await account.watchDevices() }
                while !Task.isCancelled {
                    do { try await Task.sleep(for:.seconds(15)) } catch { break }
                    await account.refresh()
                }
                group.cancelAll()
            }
        }
        #if DEBUG && targetEnvironment(simulator)
        .task {
            guard Bundle.main.bundleIdentifier == "dev.pokyu.sosoremote.mobilelab" else { return }
            let file = URL.documentsDirectory.appendingPathComponent("lab.json")
            guard let data = try? Data(contentsOf:file),
                  let fields = try? JSONDecoder().decode([String].self,from:data),fields.count == 2 else { return }
            try? FileManager.default.removeItem(at:file)
            guard let server = DirectoryClient.internetPreset?.absoluteString else { return }
            await account.signIn(server:server,email:fields[0],password:fields[1],register:false)
            guard let local = account.login?.session.deviceID else { return }
            for _ in 0..<100 {
                if let directory = account.directory,
                   let d = directory.devices.first(where:{ $0.name == "Lab-Desktop" }),
                   directory.internetState(d,local:local,at:.now,confirmed:!account.statusUnconfirmed) == .ready {
                    try? await Task.sleep(for:.seconds(1))
                    try? Data().write(to:URL.documentsDirectory.appendingPathComponent("grid"))
                    for _ in 0..<30 {
                        if FileManager.default.fileExists(atPath:URL.documentsDirectory.appendingPathComponent("seen").path) { break }
                        try? await Task.sleep(for:.milliseconds(100))
                    }
                    guard !Task.isCancelled, !model.isLocked else { return }
                    selected = MobileTarget(device:d, viewing:false)
                    return
                }
                try? await Task.sleep(for:.milliseconds(200))
            }
        }
        #endif
        .onChange(of:account.directory?.sessionID) { selected = nil }
        .onChange(of:model.isLocked) { if model.isLocked { selected = nil } }
        .onChange(of:phase) { if phase == .background { selected = nil } }
    }

}
#endif

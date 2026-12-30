#if os(iOS)
import SwiftUI
import OpenScreensCore
import UIKit

struct MobileInternet: View {
    @Environment(\.scenePhase) private var phase
    @Environment(AppModel.self) private var model
    @State private var account = DeviceAccount.shared
    @State private var query = ""
    @State private var selected: AccountDevice?
    @State private var logout = false
    @AppStorage("mobileQuality") private var quality = NativeQuality.balanced

    var body: some View {
        NavigationStack {
            if let login = account.login {
                ScrollView {
                    if let message = account.message { Text(message).foregroundStyle(.secondary) }
                    if account.statusUnconfirmed { Text("网络中断，正在重新连接…") }
                    TimelineView(.periodic(from:.now,by:5)) { tick in
                        LazyVGrid(columns:[GridItem(.adaptive(minimum:260),spacing:20)],spacing:24) {
                            ForEach(account.directory?.devices ?? []) { device in
                                if query.isEmpty || device.name.localizedCaseInsensitiveContains(query) {
                                    card(device,local:login.session.deviceID == device.id,now:tick.date)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal).navigationTitle("我的设备")
                .searchable(text:$query,prompt:"搜索设备")
                .refreshable { await account.retryDeviceAccess() }
                .toolbar {
                    Menu {
                        Text(login.email)
                        ConnectionQualityMenu(preference:$quality)
                        Button("退出登录",role:.destructive) { logout = true }
                    } label: { Image(systemName:"person.crop.circle") }
                }
                .confirmationDialog("退出并从账号移除本机？",isPresented:$logout) {
                    Button("退出登录",role:.destructive) { Task { await account.remove(login.session.deviceID) } }
                }
                .fullScreenCover(item:$selected) { device in
                    MobileSession(device:device,account:account,quality:quality)
                }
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
            try? await Task.sleep(for:.seconds(2))
            selected = account.directory?.devices.first { $0.canHost && $0.name == "Lab-Desktop" }
        }
        #endif
        .onChange(of:model.isLocked) { if model.isLocked { selected = nil } }
        .onChange(of:phase) { if phase == .background { selected = nil } }
    }

    private func card(_ d:AccountDevice,local:Bool,now:Date) -> some View {
        let online = account.directory?.isOnline(d,at:now) == true
        let ready = online && d.canHost && !local && d.relayStatus != .busy
        let status = local ? "本机" : !online ? "离线" : ready ? "连接桌面" : d.canHost ? "使用中" : "仅控制端"
        return Button { selected = d } label: {
            VStack(alignment:.leading,spacing:10) {
                RoundedRectangle(cornerRadius:22).fill(LinearGradient(colors:local ? [.cyan,.blue] : [.indigo,.purple],startPoint:.topLeading,endPoint:.bottomTrailing))
                    .aspectRatio(1.85,contentMode:.fit)
                    .overlay { Image(systemName:d.platform == .mac ? "desktopcomputer" : d.platform == .iPad ? "ipad" : "iphone").font(.system(size:52)) }
                    .overlay(alignment:.bottomLeading) {
                        HStack { Circle().fill(online || local ? .mint : .gray).frame(width:8); Text(status).font(.caption.bold()) }
                            .padding(9).background(.black.opacity(0.28),in:Capsule()).padding(12)
                    }.foregroundStyle(.white)
                HStack {
                    Text(d.name).font(.headline).lineLimit(1)
                    Spacer()
                    if ready { Image(systemName:"arrow.up.right.circle.fill").foregroundStyle(.blue) }
                }
            }
        }.buttonStyle(.plain).disabled(!ready || account.busy)
    }
}

private struct MobileSession: View {
    let device: AccountDevice
    let account: DeviceAccount
    let quality: NativeQuality
    @Environment(\.dismiss) var dismiss
    @State private var canvas = TouchDesktop()
    @State private var status = "正在连接…"
    @State private var failed = false
    @State private var hardware = false
    @State private var attempt = 0

    var body: some View {
        VStack(spacing:0) {
            HStack {
                Button("断开") { dismiss() }
                Spacer()
                Text(device.name).lineLimit(1)
                Spacer()
                if hardware {
                    Button { canvas.setZoomScale(1,animated:true) } label: {
                        Image(systemName:"arrow.down.right.and.arrow.up.left")
                    }.accessibilityLabel("恢复缩放")
                }
                Text(status).font(.caption)
            }.padding(10)
            DesktopView(canvas:canvas).overlay {
                if failed {
                    Button("重新连接") { attempt += 1 }.buttonStyle(.borderedProminent)
                } else if status.hasPrefix("正在") { ProgressView().tint(.white) }
            }
            if !hardware {
                HStack {
                    Button("Esc") { canvas.key(53) }
                    Spacer()
                    Button("⌘C") { canvas.key(8,flags:0x100000) }
                    Spacer()
                    Button("⌘V") { canvas.key(9,flags:0x100000) }
                    Spacer()
                    Button("⌘S") { canvas.key(1,flags:0x100000) }
                    Spacer()
                    Button { canvas.setZoomScale(1,animated:true) } label: { Image(systemName:"arrow.down.right.and.arrow.up.left") }
                    Spacer()
                    Button { canvas.toggleKeyboard() } label: { Image(systemName:"keyboard").font(.title2) }
                }.padding(12)
            }
        }.background(.black).preferredColorScheme(.dark)
        .task(id:attempt) {
            failed = false
            status = "正在连接…"
            do {
                guard let login = account.login,
                      let target = await account.resolve(device,relay:true) else { throw URLError(.cannotConnectToHost) }
                let client = try DeviceAccount.client(login.server)
                try await client.publishIdentity(session:login.session)
                let desktop = try await NativeDesktop.connect(client,host:target.publication,session:login.session,quality:ConnectionQuality.shared.effective(quality))
                defer { desktop.close(); canvas.stop(); canvas.hardwareChanged = nil }
                try Task.checkCancellation()
                canvas.hardwareChanged = { hardware = $0 }
                canvas.start(desktop)
                let decoder = DesktopVideoDecoder()
                try await withTaskCancellationHandler {
                    while !Task.isCancelled {
                        let frame = try await desktop.nextMedia()
                        if frame.video {
                            let surface = try await decoder.decode(frame.data)
                            canvas.display(CIImage(cvPixelBuffer:surface.buffer))
                        } else if let image = CIImage(data:frame.data) { canvas.display(image) }
                        let path = await desktop.usingDirectPath ? "公网直连" : "加密中继"
                        if status != path { status = path }
                    }
                } onCancel: { desktop.close() }
            } catch {
                if !Task.isCancelled { status = account.message ?? "连接已断开"; failed = true }
            }
        }
    }
}

private struct DesktopView: UIViewRepresentable {
    let canvas: TouchDesktop
    func makeUIView(context:Context) -> TouchDesktop { canvas }
    func updateUIView(_ view:TouchDesktop,context:Context) {}
}
#endif

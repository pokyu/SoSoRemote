#if os(iOS)
import SwiftUI
import OpenScreensCore
import UIKit

struct MobileInternet: View {
    @Environment(\.scenePhase) private var phase
    @Environment(AppModel.self) private var model
    @State private var account = DeviceAccount.shared
    @State private var selected: AccountDevice?

    var body: some View {
        NavigationStack {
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
            try? await Task.sleep(for:.seconds(2))
            selected = account.directory?.devices.first { $0.canHost && $0.name == "Lab-Desktop" }
        }
        #endif
        .onChange(of:account.directory?.sessionID) { selected = nil }
        .onChange(of:model.isLocked) { if model.isLocked { selected = nil } }
        .onChange(of:phase) { if phase == .background { selected = nil } }
    }

}

private struct MobileDevices: View {
    let account: DeviceAccount
    let login: DeviceAccount.Login
    @Binding var selected: AccountDevice?
    @State private var library: InternetCollection
    @State private var query = ""
    @State private var explanation: AccountDevice?
    @State private var rename: AccountDevice?
    @State private var logout = false
    @State private var forget = false
    @AppStorage("mobileQuality") private var quality = NativeQuality.balanced

    init(account: DeviceAccount, login: DeviceAccount.Login, selected: Binding<AccountDevice?>) {
        self.account = account
        self.login = login
        _selected = selected
        _library = State(initialValue:InternetCollection(login.session.accountID))
    }
    private var local: UUID { login.session.deviceID }
    private func state(_ d: AccountDevice, _ now: Date) -> InternetDeviceState {
        account.directory?.internetState(d,local:local,at:now,confirmed:!account.statusUnconfirmed) ?? .unknown
    }
    private func choose(_ d: AccountDevice) {
        guard let current = account.directory?.devices.first(where:{ $0.id == d.id }) else { return }
        if state(current,.now) == .ready {
            account.message = nil
            selected = current
        } else { explanation = current }
    }

    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:20) {
                if let message = account.message {
                    HStack {
                        Text(message).font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Button("关闭") { account.message = nil }
                    }
                }
                if account.failedSignOut == local {
                    Button("仅清除本机登录",role:.destructive) { forget = true }
                        .confirmationDialog("无法联系服务。仅在本机退出？",isPresented:$forget,titleVisibility:.visible) {
                            Button("仅在本机退出",role:.destructive) { account.forgetLocalLogin(local) }
                        } message: { Text("账号中将保留原设备记录，可从其他设备移除。") }
                }
                if account.statusUnconfirmed {
                    Label("无法确认设备状态，正在自动重试。", systemImage:"wifi.exclamationmark")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if account.directory?.revision == nil && !account.statusUnconfirmed {
                    ProgressView("正在同步设备").frame(maxWidth:.infinity).padding(.top,60)
                } else {
                    TimelineView(.periodic(from:.now,by:5)) { time in
                        devices(at:time.date)
                    }
                }
            }.padding(.horizontal,20).padding(.vertical,12)
        }
        .navigationTitle("我的设备")
        .searchable(text:$query,prompt:"搜索名称或设备编号")
        .refreshable { await account.retryDeviceAccess() }
        .toolbar {
            Button { Task { await account.retryDeviceAccess() } } label: { Image(systemName:"arrow.clockwise") }
                .accessibilityLabel("刷新设备")
            Menu {
                Text(login.email)
                ConnectionQualityMenu(preference:$quality)
                Button("退出登录",role:.destructive) { logout = true }
            } label: { Image(systemName:"person.crop.circle") }.accessibilityLabel("账号与设置")
        }
        .confirmationDialog("退出并从账号移除本机？",isPresented:$logout,titleVisibility:.visible) {
            Button("退出登录",role:.destructive) { Task { await account.remove(local) } }
        }
        .sheet(item:$rename) { RenameAccountDevice(account:account,device:$0) }
        .alert(explanation?.name ?? "设备",isPresented:Binding(
            get:{ explanation != nil }, set:{ if !$0 { explanation = nil } }),presenting:explanation) { d in
                if d.platform == .mac { Button("刷新状态") { Task { await account.retryDeviceAccess() } } }
                Button("知道了",role:.cancel) {}
            } message: { d in Text(state(d,.now).help(for:d)) }
        .fullScreenCover(item:$selected) { device in
            MobileSession(device:device,account:account,quality:quality,library:library)
        }
    }

    @ViewBuilder private func devices(at now: Date) -> some View {
        let all = account.directory?.internetDevices(local:local,at:now,confirmed:!account.statusUnconfirmed,
                                                     recent:library.prefs.recent) ?? []
        let visible = all.filter {
            query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.displayCode.localizedCaseInsensitiveContains(query)
        }
        let hosts = visible.filter { $0.platform == .mac }
        let controllers = visible.filter { $0.platform != .mac }
        if !query.isEmpty && visible.isEmpty {
            ContentUnavailableView.search(text:query)
        } else if hosts.isEmpty && query.isEmpty && !account.statusUnconfirmed {
            VStack(alignment:.leading,spacing:12) {
                Image(systemName:"macbook.and.iphone").font(.largeTitle).foregroundStyle(.blue)
                Text("连接第一台 Mac").font(.title2.bold())
                Text("在那台 Mac 上安装 SoSoRemote，登录同一账号，点本机卡片的「启用远控」。")
                Text("授权后，Mac 会自动出现在这里。").font(.callout).foregroundStyle(.secondary)
            }.frame(maxWidth:.infinity,alignment:.leading).padding(20)
                .background(.blue.opacity(0.07),in:RoundedRectangle(cornerRadius:20))
        }
        if !hosts.isEmpty {
            LazyVGrid(columns:[GridItem(.adaptive(minimum:260),spacing:20)],spacing:24) {
                ForEach(hosts) { d in card(d,state:state(d,now)) }
            }
        }
        if !controllers.isEmpty {
            VStack(alignment:.leading,spacing:14) {
                Text("控制设备").font(.headline).foregroundStyle(.secondary)
                ForEach(controllers) { d in
                    HStack(spacing:12) {
                        Image(systemName:d.platform == .iPad ? "ipad" : "iphone")
                            .foregroundStyle(.secondary).frame(width:26)
                        Text(d.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(d.id == local ? "本机" : state(d,now).title).font(.caption).foregroundStyle(.secondary)
                        Button { rename = d } label: { Image(systemName:"pencil").frame(width:36,height:36) }
                            .accessibilityLabel("重命名" + d.name)
                    }
                }
            }.padding(.top,8)
        }
    }

    private func card(_ device:AccountDevice, state:InternetDeviceState) -> some View {
        Button { choose(device) } label: {
            VStack(alignment:.leading,spacing:10) {
                DeviceArtwork(device:device,local:false,preview:nil)
                    .overlay(alignment:.bottomLeading) {
                        HStack(spacing:6) {
                            Circle().fill(state == .ready ? .mint : .white.opacity(0.65)).frame(width:8)
                            Text(state.title).font(.caption.bold())
                        }.foregroundStyle(.white).padding(9).background(.black.opacity(0.35),in:Capsule()).padding(12)
                    }
                HStack(spacing:8) {
                    VStack(alignment:.leading,spacing:4) {
                        Text(device.name).font(.headline).lineLimit(1).truncationMode(.middle)
                        Text(library.prefs.recent.first == device.id ? "上次连接" : device.displayCode)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength:0)
                    Text(state == .ready ? "进入桌面" : "查看原因")
                        .font(.callout.weight(.semibold)).padding(.horizontal,14).frame(minHeight:44)
                        .foregroundStyle(state == .ready ? Color.white : Color.accentColor)
                        .background(state == .ready ? Color.accentColor : Color.accentColor.opacity(0.09), in:Capsule())
                }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
        .accessibilityIdentifier("internet.device." + device.displayCode)
        .contextMenu {
            Button("重命名",systemImage:"pencil") { rename = device }
        }
    }
}

private struct MobileSession: View {
    let device: AccountDevice
    let account: DeviceAccount
    let quality: NativeQuality
    let library: InternetCollection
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
                let desktop = try await NativeDesktop.connect(client,host:target.publication,session:login.session,quality:ConnectionQuality.shared.effective(quality))
                defer { desktop.close(); canvas.stop(); canvas.hardwareChanged = nil }
                try Task.checkCancellation()
                canvas.hardwareChanged = { hardware = $0 }
                canvas.start(desktop)
                let decoder = DesktopVideoDecoder()
                var first = true
                try await withTaskCancellationHandler {
                    while !Task.isCancelled {
                        let frame = try await desktop.nextMedia()
                        if frame.video {
                            let surface = try await decoder.decode(frame.data)
                            canvas.display(CIImage(cvPixelBuffer:surface.buffer))
                        } else if let image = CIImage(data:frame.data) { canvas.display(image) }
                        if first { library.connected(device.id); first = false }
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

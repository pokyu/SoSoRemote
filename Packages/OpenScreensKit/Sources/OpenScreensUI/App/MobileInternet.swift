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
                    selected = d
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

private struct MobileDevices: View {
    let account: DeviceAccount
    let login: DeviceAccount.Login
    @Binding var selected: AccountDevice?
    @State private var library: InternetCollection
    @State private var query = ""
    @State private var explanation: AccountDevice?
    @State private var rename: AccountDevice?
    @State private var managesAccount = false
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
                            Button("仅在本机退出",role:.destructive) { Task { await account.forgetLocalLogin(local) } }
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
                Button("管理设备与密码", systemImage:"person.badge.key.fill") { managesAccount = true }
                    .accessibilityIdentifier("internet.manage")
                ConnectionQualityMenu(preference:$quality)
            } label: { Image(systemName:"person.crop.circle") }
                .accessibilityLabel("账号与设置").accessibilityIdentifier("internet.account")
        }
        .sheet(isPresented:$managesAccount) {
            AccountPanel(account:account,connect:nil)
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
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(AppModel.self) private var model
    @Environment(\.verticalSizeClass) private var heightClass
    @State private var canvas = TouchDesktop()
    @State private var status = "正在连接…"
    @State private var problem: String?
    @State private var tip: String?
    @State private var ready = false
    @State private var inputSession = UUID()
    @State private var hardware = false
    @State private var extraKeys = false
    @State private var attempt = 0
    @State private var viewing = false
    @State private var immersive = false
    @State private var help = false
    @State private var ended = false
    @AppStorage("internet.trackpad") private var trackpad = false

    var body: some View {
        VStack(spacing:0) {
            if !immersive { header }
            DesktopView(canvas:canvas)
                .frame(maxWidth:.infinity,maxHeight:.infinity)
                .overlay {
                    if let problem {
                        VStack(spacing:16) {
                            Image(systemName:"wifi.exclamationmark").font(.largeTitle)
                            Text(problem).multilineTextAlignment(.center).frame(maxWidth:340)
                            Button("重新连接") { attempt += 1 }.buttonStyle(.borderedProminent)
                        }.padding()
                    } else if !ready {
                        VStack(spacing:12) {
                            ProgressView().tint(.white)
                            Text(status).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                .overlay(alignment:.topTrailing) {
                    if immersive {
                        Button { immersive = false } label: {
                            Image(systemName:"ellipsis").frame(width:44,height:44)
                                .background(.ultraThinMaterial,in:Circle())
                        }.foregroundStyle(.white).padding(6).accessibilityLabel("显示工具栏")
                    }
                }
            if !immersive && ready && !viewing && (!hardware || extraKeys) { shortcuts }
        }
        .background(.black).preferredColorScheme(.dark).statusBarHidden(immersive)
        .task(id:attempt) { await connect() }
        .onChange(of:phase) { if phase == .background { end() } }
        .onChange(of:model.isLocked) { if model.isLocked { end() } }
        .onChange(of:trackpad) { canvas.setTrackpad(trackpad) }
        .sheet(isPresented:$help) { gestures }
        .alert("操作提示",isPresented:Binding(get:{ tip != nil },set:{ if !$0 { tip = nil } })) {
            Button("知道了") {}
        } message: { Text(tip ?? "") }
    }

    private var header: some View {
        HStack(spacing:8) {
            Button("断开") { end(); dismiss() }.frame(minWidth:44,minHeight:44)
            Spacer(minLength:0)
            VStack(spacing:2) {
                Text(device.name).font(.subheadline.bold()).lineLimit(1).truncationMode(.middle)
                if ready {
                    Text(viewing ? "仅观看 · " + status : status).font(.caption2)
                        .foregroundStyle(viewing ? Color.orange : Color.secondary)
                }
            }
            Spacer(minLength:0)
            if ready {
                if UIDevice.current.userInterfaceIdiom == .phone && !viewing {
                    Button(heightClass == .compact ? "竖屏" : "横屏") { rotate() }
                        .frame(minWidth:44,minHeight:44)
                        .accessibilityIdentifier("internet.rotate")
                }
                if hardware && !extraKeys && !viewing {
                    Button { canvas.toggleZoom() } label: {
                        Image(systemName:"plus.magnifyingglass").frame(width:44,height:44)
                    }.accessibilityLabel("放大或还原")
                }
                if viewing {
                    Button("恢复操作") { setViewing(false) }.font(.callout).frame(minHeight:44)
                }
                Menu {
                    Button(viewing ? "恢复操作" : "仅观看",systemImage:viewing ? "hand.tap" : "eye") { setViewing(!viewing) }
                    Button("放大或还原",systemImage:"plus.magnifyingglass") { canvas.toggleZoom() }
                    if UIDevice.current.userInterfaceIdiom != .phone || viewing {
                        Button("切换横竖屏",systemImage:"rectangle.portrait.rotate") { rotate() }
                    }
                    Button("收起工具栏",systemImage:"arrow.up.left.and.arrow.down.right") { immersive = true }
                    if !viewing {
                        Divider()
                        Toggle("触控板模式",systemImage:"hand.draw",isOn:$trackpad)
                        if hardware { Toggle("显示快捷键",systemImage:"keyboard",isOn:$extraKeys) }
                        Menu("常用按键",systemImage:"command") {
                            Button("Esc") { canvas.key(53) }
                            Button("Tab") { canvas.key(48) }
                            Button("回车") { canvas.key(36) }
                            Button("全选 ⌘A") { canvas.key(0,flags:0x100000) }
                            Button("撤销 ⌘Z") { canvas.key(6,flags:0x100000) }
                            Button("查找 ⌘F") { canvas.key(3,flags:0x100000) }
                            Button("保存 ⌘S") { canvas.key(1,flags:0x100000) }
                        }
                    }
                    Divider()
                    Button("手势与键盘",systemImage:"questionmark.circle") { help = true }
                } label: {
                    Image(systemName:"ellipsis.circle").font(.title3).frame(width:44,height:44)
                }.accessibilityLabel("桌面工具")
            } else { Color.clear.frame(width:44,height:44) }
        }.padding(.horizontal,10)
    }

    private var shortcuts: some View {
        HStack(spacing:0) {
            Button("Esc") { canvas.key(53) }.frame(maxWidth:.infinity,minHeight:44)
            Button("⌘C") { canvas.key(8,flags:0x100000) }.frame(maxWidth:.infinity,minHeight:44)
                .accessibilityLabel("在远程 Mac 复制")
            Button("⌘V") { canvas.key(9,flags:0x100000) }.frame(maxWidth:.infinity,minHeight:44)
                .accessibilityLabel("粘贴远程 Mac 的剪贴板")
            Button("⌘S") { canvas.key(1,flags:0x100000) }.frame(maxWidth:.infinity,minHeight:44)
            PasteButton(payloadType:String.self) { [expected = inputSession] strings in
                guard expected == inputSession, phase == .active, ready, !viewing, !ended,
                      strings.count == 1, let value = strings.first else { return }
                do { try canvas.paste(value) } catch { tip = error.localizedDescription }
            }
            .labelStyle(.iconOnly).frame(maxWidth:.infinity,minHeight:44)
            .accessibilityLabel("粘贴本机单行文字到远端")
            Button { canvas.toggleZoom() } label: {
                Image(systemName:"plus.magnifyingglass").frame(maxWidth:.infinity,minHeight:44)
            }.accessibilityLabel("放大或还原")
            Button { canvas.toggleKeyboard() } label: {
                Image(systemName:"keyboard").font(.title3).frame(maxWidth:.infinity,minHeight:44)
            }.accessibilityLabel("显示或隐藏键盘")
        }.font(.callout).padding(.horizontal,6)
    }

    private var gestures: some View {
        NavigationStack {
            List {
                Section("手指操作") {
                    Label(trackpad ? "滑动移动指针，轻点在指针处点击" : "轻点选择，连点两次打开",systemImage:"hand.tap")
                    Label("双指轻点右键，双指滑动滚动",systemImage:"hand.point.up.left")
                    Label("长按后移动可拖拽",systemImage:"hand.draw")
                    Label("双指捏合缩放，放大镜可快速还原",systemImage:"plus.magnifyingglass")
                }
                Section("键盘和文字") {
                    Text("点键盘图标即可直接输入。外接键盘会自动接管，常用按键也在桌面工具中。")
                    Text("⌘C 和 ⌘V 使用远程 Mac 的剪贴板。系统粘贴按钮仅在你点按时把本机单行文字输入到远端，请先选中目标位置。")
                }
                Section("仅观看") {
                    Text("暂停向远端发送操作，仍可在本机查看和缩放画面。点「恢复操作」继续。")
                }
            }.navigationTitle("手势与键盘").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { help = false } }
        }.presentationDetents([.medium,.large])
    }
    private func rotate() {
        guard let scene = canvas.window?.windowScene else { return }
        let landscape = scene.effectiveGeometry.interfaceOrientation.isLandscape
        scene.requestGeometryUpdate(.iOS(interfaceOrientations:landscape ? .portrait : .landscape)) { _ in
            Task { @MainActor in tip = "系统未允许旋转。请检查方向锁定或全屏打开应用。" }
        }
    }
    private func setViewing(_ value: Bool) {
        inputSession = UUID()
        viewing = value
        canvas.setViewing(value)
    }
    private func end() {
        ended = true
        ready = false
        canvas.stop()
    }

    private func connect() async {
        guard let login = account.login, let epoch = account.directory?.sessionID, !ended else { return }
        problem = nil
        ready = false
        status = "正在确认设备…"
        let id = UUID()
        account.accountSessions.register(id,host:device.id) { end(); dismiss() }
        defer { account.accountSessions.unregister(id) }
        var last: DirectoryClient.Publication?
        for round in 0...1 {
            do {
                if attempt > 0 || round > 0 { await account.refresh(force:true) }
                guard !ended, !model.isLocked, !Task.isCancelled, account.directory?.sessionID == epoch else { return }
                guard let target = await account.resolve(device,relay:true) else {
                    problem = account.message ?? "无法连接，请检查被控 Mac 的网络和远控设置。"
                    return
                }
                guard last == nil || target.publication == last else { throw URLError(.resourceUnavailable) }
                last = target.publication
                status = "正在连接…"
                let client = try DeviceAccount.client(login.server)
                let desktop = try await NativeDesktop.connect(client,host:target.publication,session:login.session,
                                                              quality:ConnectionQuality.shared.effective(quality))
                defer { desktop.close(); canvas.stop(); canvas.hardwareChanged = nil }
                guard !Task.isCancelled, !ended, !model.isLocked, account.directory?.sessionID == epoch else { return }
                inputSession = UUID()
                canvas.hardwareChanged = { hardware = $0 }
                canvas.setTrackpad(trackpad)
                canvas.setViewing(viewing)
                canvas.start(desktop)
                status = "正在接收桌面…"
                let decoder = DesktopVideoDecoder()
                let deadline = Task {
                    do { try await Task.sleep(for:.seconds(20)) } catch { return }
                    desktop.close()
                }
                defer { deadline.cancel() }
                try await withTaskCancellationHandler {
                    while !Task.isCancelled && !ended {
                        let frame = try await desktop.nextMedia()
                        let image: CIImage
                        if frame.video {
                            let surface = try await decoder.decode(frame.data)
                            image = CIImage(cvPixelBuffer:surface.buffer)
                        } else if let jpeg = CIImage(data:frame.data) { image = jpeg }
                        else { throw URLError(.cannotDecodeContentData) }
                        guard !Task.isCancelled, !ended, !model.isLocked, account.directory?.sessionID == epoch else { return }
                        canvas.display(image)
                        if !ready {
                            deadline.cancel()
                            library.connected(device.id)
                            ready = true
                        }
                        let path = await desktop.usingDirectPath ? "公网直连" : "加密中继"
                        if status != path { status = path }
                    }
                } onCancel: { desktop.close() }
                return
            } catch {
                guard !Task.isCancelled, !ended, account.directory?.sessionID == epoch else { return }
                let displayed = ready
                ready = false
                immersive = false
                help = false
                if round == 0 && displayed && phase == .active && DesktopRecovery.canRetry(error) {
                    status = "网络中断，正在重新连接…"
                    do { try await Task.sleep(for:.seconds(2)) } catch { return }
                    guard phase == .active else { problem = "连接已暂停，请重新连接。"; return }
                    continue
                }
                problem = DesktopRecovery.reason(error)
                return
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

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

struct MobileTarget: Identifiable {
    let id = UUID()
    let device: AccountDevice
    let viewing: Bool
}

struct MobileSession: View {
    let device: AccountDevice
    let account: DeviceAccount
    let quality: NativeQuality
    let library: InternetCollection
    init(target: MobileTarget, account: DeviceAccount, quality: NativeQuality, library: InternetCollection) {
        device = target.device
        self.account = account
        self.quality = quality
        self.library = library
        _viewing = State(initialValue:target.viewing)
    }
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

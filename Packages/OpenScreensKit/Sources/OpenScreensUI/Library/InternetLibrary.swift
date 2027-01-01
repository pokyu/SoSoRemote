import SwiftUI
import OpenScreensCore
#if os(macOS)
import MobileAssist
#endif

@MainActor @Observable
final class InternetCollection {
    struct Preferences: Codable {
        var favorites = Set<UUID>()
        var recent = [UUID]()
        var groups = [String: Set<UUID>]()
        var quality = [UUID: NativeQuality]()
    }
    private let key: String
    var previews = [UUID: CGImage]()
    var prefs: Preferences {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(prefs), forKey: key) }
    }
    init(_ id: UUID) {
        _ = ConnectionQuality.shared
        let name = "internet.library." + id.uuidString
        key = name
        prefs = UserDefaults.standard.data(forKey:name).flatMap { try? JSONDecoder().decode(Preferences.self, from:$0) } ?? Preferences()
    }
    func connected(_ id: UUID) {
        prefs.recent = [id] + prefs.recent.filter { $0 != id }.prefix(49)
    }
    func quality(_ id: UUID) -> NativeQuality { ConnectionQuality.shared.effective(prefs.quality[id] ?? .balanced) }
}

#if os(macOS)
struct InternetLibrary: View {
    let account: DeviceAccount
    var body: some View {
        if let login = account.login {
            InternetGrid(account:account, login:login).id(login.session.deviceID)
        } else {
            InternetSignIn(account:account)
        }
    }
}

private enum Shelf: Hashable {
    case all, online, favorite, recent, group(String)
    var title: String {
        switch self {
        case .all: "全部设备"
        case .online: "在线设备"
        case .favorite: "我的收藏"
        case .recent: "最近连接"
        case .group(let name): name
        }
    }
}

private struct InternetGrid: View {
    let account: DeviceAccount
    let login: DeviceAccount.Login
    @Environment(AppModel.self) private var model
    @State private var library: InternetCollection
    @State private var selection: Shelf? = .all
    @State private var query = ""
    @State private var settings = false
    @State private var setup = false
    @State private var rename: AccountDevice?
    @State private var verify: AccountDevice?
    @State private var creating = false
    @State private var groupName = ""
    @State private var lookup = AccountLookup()
    @State private var phone = MacPhoneWindow()
    @State private var notice: String?
    @State private var compact = false
    @State private var selected: UUID?
    @State private var now = Date.now

    init(account: DeviceAccount, login: DeviceAccount.Login) {
        self.account = account
        self.login = login
        _library = State(initialValue: InternetCollection(login.session.accountID))
    }
    private var devices: [AccountDevice] {
        account.directory?.internetDevices(local:local,at:now,confirmed:!account.statusUnconfirmed,
                                           recent:library.prefs.recent) ?? []
    }
    private func state(_ d:AccountDevice, at date:Date? = nil) -> InternetDeviceState {
        account.directory?.internetState(d,local:local,at:date ?? now,confirmed:!account.statusUnconfirmed) ?? .unknown
    }
    private var hasAnotherMac: Bool { devices.contains { $0.id != local && $0.platform == .mac } }
    private var shelf: Shelf { selection ?? .all }
    private var local: UUID { login.session.deviceID }
    private var groups: [String] { library.prefs.groups.keys.sorted() }
    private var cleanName: String { groupName.trimmingCharacters(in:.whitespacesAndNewlines) }
    private var hasPhones: Bool { devices.contains { $0.platform != .mac } }
    private var canUsePhones: Bool {
        !model.isLocked && account.login?.session.deviceID == local && account.relayController == nil
    }
    private var phoneTask: Int? { canUsePhones && hasPhones ? phone.session.retry : nil }
    private func peer(_ d: AccountDevice) -> AssistPeer? {
        guard d.platform != .mac, !account.statusUnconfirmed else { return nil }
        return phone.session.peers.first { $0.id == d.id && $0.label == d.platformName }
    }
    private func online(_ d: AccountDevice) -> Bool {
        if d.platform != .mac {
            // A ReplayKit extension may continue sharing after the main
            // iPhone app has left the foreground and the idle roster.
            return peer(d) != nil || (phone.session.stage == .viewing && phone.session.peer?.id == d.id)
        }
        return !account.statusUnconfirmed && account.directory?.isOnline(d, at:now) == true
    }
    private func phoneStatus(_ d: AccountDevice) -> String {
        if account.relayController != nil { return "本机受控中" }
        if account.statusUnconfirmed { return "同步中" }
        if phone.session.peer?.id == d.id { return phone.session.stage == .requesting ? "等待确认" : "协助中" }
        switch phone.session.availability {
        case .connecting: return "正在连接"
        case .otherWindow: return "其他窗口使用中"
        case .unavailable: return "正在重连"
        case .upgradeServer: return "需更新服务"
        case .ready: break
        }
        guard let item = peer(d) else { return "离线" }
        if item.acceptsMac != true { return "需更新手机端" }
        if item.busy == true { return "忙碌" }
        return d.isAndroid ? "可请求操作" : "可请求观看"
    }
    private func canRequest(_ d:AccountDevice) -> Bool {
        guard canUsePhones, !phone.session.presenting, let item = peer(d) else { return false }
        return item.acceptsMac == true && item.busy != true && phone.session.availability == .ready
    }
    private func requestPhone(_ d:AccountDevice, operate:Bool) {
        guard canUsePhones, let current = devices.first(where:{ $0.id == d.id && $0.platform != .mac }) else { return }
        notice = nil
        account.message = nil
        phone.session.notice = nil
        if phone.session.presenting {
            if phone.session.peer?.id != d.id { notice = "请先结束正在进行的手机协助。"; return }
        } else if !canRequest(current) {
            if phone.session.availability == .upgradeServer {
                notice = "当前账号服务尚不支持 Mac 发起手机协助，请更新账号服务后刷新设备。"
            } else if let target = peer(current) {
                notice = target.acceptsMac == true ? "对方正在协助中，请稍后重试。" : "请将对方的 SoSoRemote 更新到 1.14 或更高版本。"
            } else {
                notice = "请在「" + current.name + "」打开 SoSoRemote 并保持在前台。"
            }
            return
        }
        phone.request(current,operate:operate,registry:account.accountSessions)
    }
    private func refresh() {
        notice = nil
        phone.session.notice = nil
        if phone.session.availability == .unavailable || phone.session.availability == .upgradeServer {
            phone.session.retry += 1
        }
        Task { await account.retryDeviceAccess() }
    }
    private var visible: [AccountDevice] {
        let items: [AccountDevice]
        switch shelf {
        case .all: items = devices
        case .online: items = devices.filter { online($0) }
        case .favorite: items = devices.filter { library.prefs.favorites.contains($0.id) }
        case .recent: items = library.prefs.recent.compactMap { id in devices.first { $0.id == id } }
        case .group(let name): items = devices.filter { library.prefs.groups[name]?.contains($0.id) == true }
        }
        return items.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.displayCode.localizedCaseInsensitiveContains(query) }
    }
    private func row(_ item: Shelf, _ icon: String, _ count: Int) -> some View {
        Label(item.title, systemImage: icon).badge(count).tag(item)
    }
    private var sidebar: some View {
        List(selection:$selection) {
            Section {
                row(.all,"desktopcomputer",devices.count)
                row(.online,"dot.radiowaves.left.and.right",devices.filter { online($0) }.count)
                row(.favorite,"star",devices.filter { library.prefs.favorites.contains($0.id) }.count)
                row(.recent,"clock",devices.filter { library.prefs.recent.contains($0.id) }.count)
            }
            Section("分组") {
                ForEach(groups,id:\.self) { name in
                    row(.group(name),"folder",devices.filter { library.prefs.groups[name]?.contains($0.id) == true }.count)
                        .contextMenu {
                            Button("删除分组，保留设备",role:.destructive) {
                                if shelf == .group(name) { selection = .all }
                                library.prefs.groups[name] = nil
                            }
                        }
                }
                Button { groupName = ""; creating = true } label: { Label("新建分组",systemImage:"plus") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min:175,ideal:218,max:280)
        .safeAreaInset(edge:.bottom) {
            VStack(alignment:.leading,spacing:14) {
                Button { setup = true } label: {
                    if account.hostAccess == .waitingForPermission {
                        Label("检查远控权限",systemImage:"pause.circle").foregroundStyle(.orange)
                    } else {
                        Label(account.publishing ? "本机允许远控" : "启用本机远控", systemImage:account.publishing ? "checkmark.shield.fill" : "macwindow.badge.plus")
                            .foregroundStyle(account.publishing ? Color.green : Color.secondary)
                    }
                }
                Divider()
                Button { settings = true } label: {
                    HStack(spacing:10) {
                        Text(String(login.email.prefix(1)).uppercased()).font(.headline).foregroundStyle(.white)
                            .frame(width:32,height:32).background(.blue.gradient,in:Circle())
                        VStack(alignment:.leading,spacing:3) {
                            Text(login.email).fontWeight(.medium).lineLimit(1)
                            Text("账号与设置").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName:"gearshape").foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }
            }.buttonStyle(.plain).padding(16)
        }
    }
    private func open(_ target: DeviceAccount.Destination?) {
        guard !model.isLocked, let target, account.login?.session.deviceID == local else { return }
        NativeDesktopWindow.open(target,library:library)
    }
    private func connect(_ d: AccountDevice, viewing: Bool = false) {
        notice = nil
        account.message = nil
        guard !model.isLocked, let current = devices.first(where:{ $0.id == d.id }) else { return }
        if current.platform != .mac { requestPhone(current,operate:false); return }
        let status = state(current,at:.now)
        if status == .local { setup = true; return }
        guard status == .ready else { notice = status.help(for:current); return }
        lookup.start(current,account:account,relay:true,viewing:viewing,open:open)
    }
    private func favorite(_ id: UUID) {
        if library.prefs.favorites.contains(id) { library.prefs.favorites.remove(id) }
        else { library.prefs.favorites.insert(id) }
    }
    @ViewBuilder private func actions(_ d: AccountDevice) -> some View {
        if d.id == local {
            Button("本机远控",systemImage:"desktopcomputer") { setup = true }
            if account.hostAccess != .disabled {
                Button("停止访问",systemImage:"stop.circle",role:.destructive) { Task { await account.setPublishing(false) } }
            }
        } else if d.platform == .mac {
            Button(state(d) == .ready ? "进入桌面" : "查看连接说明",systemImage:"desktopcomputer") { connect(d) }
            if state(d) == .ready {
                Button("仅观看",systemImage:"eye") { connect(d,viewing:true) }
                    .accessibilityIdentifier("internet.startViewing")
            }
            Button("设备信任管理",systemImage:"checkmark.shield") { verify = d }
            ConnectionQualityMenu(preference:Binding(
                get:{ library.prefs.quality[d.id] ?? .balanced },
                set:{ library.prefs.quality[d.id] = $0 }))
        } else if canRequest(d) {
            Button("查看屏幕",systemImage:"eye") { requestPhone(d,operate:false) }
            if d.isAndroid {
                Button("请求操作",systemImage:"hand.tap") { requestPhone(d,operate:true) }
            }
        } else {
            Button(phone.session.peer?.id == d.id ? "返回协助" : "查看连接说明",systemImage:"iphone") { connect(d) }
        }
        Divider()
        Button(library.prefs.favorites.contains(d.id) ? "取消收藏" : "收藏",systemImage:"star") { favorite(d.id) }
        Button("重命名",systemImage:"pencil") { rename = d }
        Menu("分组",systemImage:"folder") {
            ForEach(groups,id:\.self) { name in
                Toggle(name,isOn:Binding(get:{ library.prefs.groups[name]?.contains(d.id) == true },set:{ on in
                    if on { library.prefs.groups[name]?.insert(d.id) }
                    else { library.prefs.groups[name]?.remove(d.id) }
                }))
            }
            Button("新建分组…") { groupName = ""; creating = true }
        }
    }
    private func status(_ d: AccountDevice) -> String {
        if d.platform != .mac { return d.platformName + " · " + phoneStatus(d) }
        guard d.id == local else { return state(d).title }
        if account.relayController != nil { return "本机 · 正在接受控制" }
        if account.hostAccess == .waitingForPermission { return "本机 · 等待授权" }
        if !online(d) { return "本机 · 正在同步" }
        if !account.publishing { return "本机 · 仅控制端" }
        return d.canHost && d.relayStatus == .ready ? "本机 · 等待连接" : "本机 · 正在准备"
    }

    @ViewBuilder private func primaryAction(_ d: AccountDevice) -> some View {
        if d.platform != .mac {
            if canRequest(d) {
                HStack(spacing:6) {
                    Button("查看屏幕") { requestPhone(d,operate:false) }
                        .accessibilityLabel("查看" + d.name + "的屏幕")
                        .accessibilityIdentifier("phone.view." + d.displayCode)
                    if d.isAndroid {
                        Button("请求操作") { requestPhone(d,operate:true) }
                            .buttonStyle(.borderedProminent)
                            .accessibilityLabel("请求操作" + d.name)
                            .accessibilityIdentifier("phone.control." + d.displayCode)
                    }
                }.controlSize(compact ? .small : .regular).fixedSize()
            } else if phone.session.peer?.id == d.id {
                Button("返回协助") { connect(d) }
            } else {
                Button("连接说明") { connect(d) }.buttonStyle(.borderless)
            }
        } else {
            macAction(d)
        }
    }
    @ViewBuilder private func macAction(_ d: AccountDevice) -> some View {
        switch state(d) {
        case .local:
            Button(account.hostAccess == .waitingForPermission ? "检查权限" : account.publishing ? "管理远控" : "启用远控") { setup = true }
                .buttonStyle(.bordered).accessibilityIdentifier("internet.hostSetup")
        case .ready:
            Button("进入桌面") { connect(d) }.buttonStyle(.borderedProminent)
                .accessibilityLabel("进入" + d.name + "的桌面")
        case .controller:
            EmptyView()
        default:
            Button("查看原因") { connect(d) }.buttonStyle(.borderless)
        }
    }
    private func card(_ d: AccountDevice) -> some View {
        let star = library.prefs.favorites.contains(d.id)
        return VStack(alignment:.leading,spacing:9) {
            DeviceArtwork(device:d,local:d.id == local,preview:library.previews[d.id])
                .overlay(alignment:.topTrailing) {
                    Button { favorite(d.id) } label: {
                        Image(systemName:star ? "star.fill" : "star")
                            .foregroundStyle(star ? Color.yellow : Color.white)
                            .frame(width:26,height:26).background(.black.opacity(0.22),in:Circle())
                    }.buttonStyle(.plain).padding(10).help(star ? "取消收藏" : "收藏")
                }
                .overlay(alignment:.bottomLeading) {
                    HStack(spacing:6) {
                        Circle().fill(state(d) == .ready || ((d.id == local || d.platform != .mac) && online(d)) ? Color.mint : Color.white.opacity(0.65)).frame(width:7,height:7)
                        Text(status(d)).font(.caption.weight(.medium))
                    }.foregroundStyle(.white).padding(.horizontal,10).padding(.vertical,5)
                        .background(.black.opacity(0.34),in:Capsule()).padding(10)
                }
                .overlay(RoundedRectangle(cornerRadius:16).stroke(selected == d.id ? Color.accentColor : .white.opacity(0.14),lineWidth:selected == d.id ? 3 : 1))
            HStack {
                Text(d.name).font(.headline).lineLimit(1).truncationMode(.middle).help(d.name)
                Spacer(minLength:2)
                Menu { actions(d) } label: { Image(systemName:"ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("设备选项")
            }
            HStack {
                if !compact {
                    Text(d.displayCode).font(.system(.caption,design:.monospaced)).foregroundStyle(.secondary)
                }
                Spacer(minLength:0)
                primaryAction(d)
            }.frame(minHeight:24)
        }
        .contentShape(Rectangle())
        .onTapGesture(count:2) { connect(d) }
        .onTapGesture {
            selected = d.id
            if d.platform == .mac && d.id != local && state(d) != .ready { notice = state(d).help(for:d) }
            else { notice = nil }
        }
        .contextMenu { actions(d) }
        .accessibilityAction(named:"打开设备") { connect(d) }
    }
    private var content: some View {
        VStack(spacing:0) {
            AccountLookupBanner(lookup:lookup,account:account,open:open)
            if let text = notice ?? phone.session.notice ?? account.message {
                HStack {
                    Text(text).foregroundStyle(.secondary)
                    Spacer()
                    Button("刷新",action:refresh)
                    Button("关闭") { notice = nil; phone.session.notice = nil; account.message = nil }
                }.padding()
            }
            if account.statusUnconfirmed {
                Label("暂时无法确认设备状态，正在自动重试。",systemImage:"wifi.exclamationmark")
                    .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,24).padding(.top,14)
                    .foregroundStyle(.secondary)
            }
            if account.directory?.revision == nil && !account.statusUnconfirmed {
                Spacer()
                ProgressView("正在同步设备")
                Spacer()
            } else if visible.isEmpty {
                ContentUnavailableView(query.isEmpty ? "这里还没有设备" : "没有匹配的设备",systemImage:"desktopcomputer",
                    description: Text(query.isEmpty ? "在其他电脑、手机或平板上登录同一账号，或从设备菜单管理收藏和分组。" : "请尝试其他名称或设备编号。"))
            } else {
                ScrollView {
                    if shelf == .all && query.isEmpty && !hasAnotherMac && !account.statusUnconfirmed {
                        HStack(spacing:14) {
                            Image(systemName:"macbook.and.iphone").font(.title).foregroundStyle(Color.accentColor)
                            VStack(alignment:.leading,spacing:4) {
                                if hasPhones {
                                    Text("手机协助").font(.headline)
                                    Text("在对方设备上打开 SoSoRemote。机主同意后可查看屏幕，Android 还可以请求点按和滑动。")
                                        .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                                } else {
                                    Text(account.publishing ? "从其他设备连接这台 Mac" : "开始第一次连接").font(.headline)
                                    Text(account.publishing
                                         ? "在另一台 Mac、iPhone、iPad 或 Android 设备上登录同一账号，找到本机并点「进入桌面」。"
                                         : "要控制另一台 Mac，请在那台 Mac 登录同一账号并点「启用远控」。")
                                        .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                                }
                            }
                            Spacer(minLength:0)
                        }.padding(16).background(.blue.opacity(0.07),in:RoundedRectangle(cornerRadius:14))
                            .padding(.horizontal,24).padding(.top,18)
                    }
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:compact ? 164 : 236),spacing:22)],spacing:28) {
                        ForEach(visible) { d in card(d) }
                    }.padding(24)
                }
            }
        }
        .navigationTitle(shelf.title)
        .toolbar {
            ToolbarItemGroup {
                Label(account.statusUnconfirmed ? "重新连接中" : "互联网",systemImage:"globe")
                    .labelStyle(.titleAndIcon).foregroundStyle(.secondary).help(login.server.absoluteString)
                Button(action:refresh) { Image(systemName:"arrow.clockwise") }
                    .disabled(account.busy).help("刷新设备")
                Button { compact.toggle() } label: { Image(systemName:compact ? "square.grid.2x2" : "square.grid.3x3") }
                    .help("切换卡片大小")
            }
        }
        .searchable(text:$query,placement:.toolbar,prompt:"搜索设备")
    }
    var body: some View {
        NavigationSplitView { sidebar } detail: { content }
            .task {
                await account.watchDevices()
            }
            .task {
                while !Task.isCancelled {
                    now = .now
                    do { try await Task.sleep(for:.seconds(5)) } catch { break }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                now = .now
                Task { await account.refresh() }
            }
            .onAppear {
                NativeHostIndicator.shared.available = { [weak account, weak library] in
                    guard let account, let directory = account.directory, !account.statusUnconfirmed,
                          let login = account.login, let library else { return [] }
                    let now = Date.now, local = login.session.deviceID
                    return directory.internetDevices(local:local,at:now,confirmed:true,recent:library.prefs.recent)
                        .filter { directory.internetState($0,local:local,at:now,confirmed:true) == .ready }
                        .prefix(5).map { .init(epoch:directory.sessionID,id:$0.id,name:$0.name) }
                }
            }
            .task(id:phoneTask) {
                guard phoneTask != nil else { phone.close(); return }
                await phone.session.listen(account:account,login:login)
            }
            .onChange(of:account.directory?.devices) {
                if let members = account.directory?.devices { phone.session.checkMembers(members) }
            }
            .onChange(of:phone.session.stage) {
                if phone.session.stage == .viewing, let peer = phone.session.peer { library.connected(peer.id) }
                if !phone.session.presenting { phone.close() }
            }
            .onChange(of:canUsePhones) { if !canUsePhones { phone.close() } }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.willSleepNotification)) { _ in phone.close() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.screensDidSleepNotification)) { _ in phone.close() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.sessionDidResignActiveNotification)) { _ in phone.close() }
            .onDisappear { phone.close(); lookup.cancel(); NativeHostIndicator.shared.available = nil }
            .onChange(of:model.isLocked) { if model.isLocked { lookup.cancel() } }
            .onReceive(NotificationCenter.default.publisher(for:NativeHostIndicator.connectRequest)) { note in
                guard let target = note.object as? NativeHostIndicator.Target, !model.isLocked,
                      account.directory?.sessionID == target.epoch,
                      let device = devices.first(where:{ $0.id == target.id }) else { return }
                connect(device)
            }
            .sheet(isPresented:$setup) { HostSetup(account:account) }
            .onChange(of:shelf) { query = ""; selected = nil }
            .onReceive(NotificationCenter.default.publisher(for:NativeHostIndicator.settingsRequest)) { _ in
                if !model.isLocked { settings = true }
            }
            .sheet(isPresented:$settings) {
                AccountPanel(account:account) { target in settings = false; open(target) }
                    .frame(width:660,height:570)
            }
            .sheet(item:$rename) { RenameAccountDevice(account:account,device:$0) }
            .sheet(item:$verify) { DeviceTrustSheet(account:account,login:login,device:$0) }
            .alert("新建分组",isPresented:$creating) {
                TextField("分组名称",text:$groupName)
                Button("取消",role:.cancel) {}
                Button("创建") { library.prefs.groups[cleanName] = []; selection = .group(cleanName) }
                    .disabled(cleanName.isEmpty || groups.contains(cleanName))
            }
    }
}

#endif

struct DeviceArtwork: View {
    let device: AccountDevice
    let local: Bool
    let preview: CGImage?
    private var colors: [Color] {
        if local { return [Color(red:0.31,green:0.69,blue:0.99),Color(red:0.15,green:0.33,blue:0.73)] }
        switch device.id.uuid.0 % 3 {
        case 0: return [.pink,.purple]
        case 1: return [.orange,Color(red:0.78,green:0.24,blue:0.35)]
        default: return [.teal,Color(red:0.08,green:0.29,blue:0.57)]
        }
    }
    var body: some View {
        Color.clear.aspectRatio(1.62,contentMode:.fit)
            .overlay {
                if let preview {
                    Image(decorative:preview,scale:1).resizable().scaledToFill()
                } else {
                    ZStack {
                        LinearGradient(colors:colors,startPoint:.topLeading,endPoint:.bottomTrailing)
                        GeometryReader { geo in
                            let w = geo.size.width
                            Circle().fill(.white.opacity(0.11)).frame(width:w*1.25).offset(x:-w*0.56,y:-w*0.79)
                            Circle().fill(.black.opacity(0.08)).frame(width:w*1.15).offset(x:w*0.31,y:w*0.24)
                        }
                        Image(systemName:device.platform == .mac ? (local ? "laptopcomputer" : "desktopcomputer") : device.isAndroid ? "rectangle.portrait" : device.platform == .iPhone ? "iphone" : "ipad")
                            .font(.system(size:45,weight:.medium)).foregroundStyle(.white)
                            .shadow(color:.black.opacity(0.18),radius:6,y:4)
                    }
                }
            }.clipShape(RoundedRectangle(cornerRadius:16,style:.continuous))
    }
}

#if os(macOS)
import SwiftUI
import OpenScreensCore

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

struct InternetLibrary: View {
    let account: DeviceAccount
    var body: some View {
        if let login = account.login {
            InternetGrid(account:account, login:login).id(login.session.deviceID)
        } else {
            AccountPanel(account:account) { _ in }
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
    @State private var rename: AccountDevice?
    @State private var verify: AccountDevice?
    @State private var creating = false
    @State private var groupName = ""
    @State private var lookup = AccountLookup()
    @State private var notice: String?
    @State private var compact = false
    @State private var selected: UUID?
    @State private var now = Date.now

    init(account: DeviceAccount, login: DeviceAccount.Login) {
        self.account = account
        self.login = login
        _library = State(initialValue: InternetCollection(login.session.accountID))
    }
    private var devices: [AccountDevice] { account.directory?.devices ?? [] }
    private var shelf: Shelf { selection ?? .all }
    private var local: UUID { login.session.deviceID }
    private var groups: [String] { library.prefs.groups.keys.sorted() }
    private var cleanName: String { groupName.trimmingCharacters(in:.whitespacesAndNewlines) }
    private func online(_ d: AccountDevice) -> Bool {
        !account.statusUnconfirmed && account.directory?.isOnline(d, at:now) == true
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
                Button { settings = true } label: {
                    Label(account.publishing ? "本机允许远控" : "启用本机远控", systemImage:account.publishing ? "checkmark.shield.fill" : "macwindow.badge.plus")
                        .foregroundStyle(account.publishing ? Color.green : Color.secondary)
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
    private func connect(_ d: AccountDevice) {
        notice = nil
        account.message = nil
        if d.id == local { settings = true; return }
        guard d.platform == .mac else { notice = "这台移动设备只能作为控制端。"; return }
        guard online(d), d.canHost else { notice = "请在「" + d.name + "」打开新版应用并启用远程控制。"; return }
        if account.busy { notice = "正在刷新设备，请稍后重试。"; return }
        lookup.start(d,account:account,relay:true,open:open)
    }
    private func favorite(_ id: UUID) {
        if library.prefs.favorites.contains(id) { library.prefs.favorites.remove(id) }
        else { library.prefs.favorites.insert(id) }
    }
    @ViewBuilder private func actions(_ d: AccountDevice) -> some View {
        if d.id == local {
            Button("本机设置",systemImage:"gearshape") { settings = true }
        } else if d.platform == .mac {
            Button("远程控制",systemImage:"desktopcomputer") { connect(d) }
            Button("设备信任管理",systemImage:"checkmark.shield") { verify = d }
            ConnectionQualityMenu(preference:Binding(
                get:{ library.prefs.quality[d.id] ?? .balanced },
                set:{ library.prefs.quality[d.id] = $0 }))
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
        if d.id == local {
            guard online(d) else { return "本机 · 正在同步" }
            return account.publishing ? "本机 · 允许远控" : "本机 · 仅控制端"
        }
        if account.statusUnconfirmed { return "状态待确认" }
        if !online(d) { return "离线" }
        if d.relayStatus == .busy { return "控制中" }
        if d.relayStatus == .ready { return "可连接" }
        return d.canHost ? "正在准备" : "在线 · 仅控制端"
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
                        Circle().fill(online(d) ? Color.mint : Color.white.opacity(0.65)).frame(width:7,height:7)
                        Text(status(d)).font(.caption.weight(.medium))
                    }.foregroundStyle(.white).padding(.horizontal,10).padding(.vertical,5)
                        .background(.black.opacity(0.34),in:Capsule()).padding(10)
                }
                .overlay(RoundedRectangle(cornerRadius:16).stroke(selected == d.id ? Color.accentColor : .white.opacity(0.14),lineWidth:selected == d.id ? 3 : 1))
            HStack {
                VStack(alignment:.leading,spacing:4) {
                    Text(d.name).font(.headline).lineLimit(1)
                    Text(d.displayCode).font(.system(.caption,design:.monospaced)).foregroundStyle(.secondary)
                }
                Spacer()
                if d.id != local && d.canHost && online(d) {
                    Button { connect(d) } label: { Image(systemName:"arrow.up.right.circle.fill").font(.title2) }
                        .buttonStyle(.plain).foregroundStyle(Color.accentColor).help("远程控制")
                }
                Menu { actions(d) } label: { Image(systemName:"ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("设备选项")
            }.padding(.horizontal,3)
        }
        .contentShape(Rectangle())
        .onTapGesture(count:2) { connect(d) }
        .onTapGesture { selected = d.id }
        .contextMenu { actions(d) }
        .accessibilityAction(named:"打开设备") { connect(d) }
    }
    private var content: some View {
        VStack(spacing:0) {
            AccountLookupBanner(lookup:lookup,account:account,open:open)
            if let text = notice ?? account.message {
                HStack {
                    Text(text).foregroundStyle(.secondary)
                    Spacer()
                    Button("关闭") { notice = nil; account.message = nil }
                }.padding()
            }
            if account.directory?.revision == nil && !account.statusUnconfirmed {
                Spacer()
                ProgressView("正在同步设备")
                Spacer()
            } else if visible.isEmpty {
                ContentUnavailableView(query.isEmpty ? "这里还没有设备" : "没有匹配的设备",systemImage:"desktopcomputer",
                    description: Text(query.isEmpty ? "在其他 Mac 上登录同一账号，或从设备菜单管理收藏和分组。" : "请尝试其他名称或设备编号。"))
            } else {
                ScrollView {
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
                Button { Task { await account.retryDeviceAccess() } } label: { Image(systemName:"arrow.clockwise") }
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
            .onDisappear { lookup.cancel() }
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

private struct DeviceArtwork: View {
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
                        Image(systemName:device.platform == .mac ? (local ? "laptopcomputer" : "desktopcomputer") : device.platform == .iPhone ? "iphone" : "ipad")
                            .font(.system(size:45,weight:.medium)).foregroundStyle(.white)
                            .shadow(color:.black.opacity(0.18),radius:6,y:4)
                    }
                }
            }.clipShape(RoundedRectangle(cornerRadius:16,style:.continuous))
    }
}
#endif

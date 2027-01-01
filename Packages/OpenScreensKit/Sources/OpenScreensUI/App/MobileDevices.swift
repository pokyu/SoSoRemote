#if os(iOS)
import SwiftUI
import OpenScreensCore

/// Every window for one account must mutate the same preference object.
/// Weak values let the last window release the collection on sign-out.
private enum MobileLibraries {
    private static let values = NSMapTable<NSUUID,InternetCollection>.strongToWeakObjects()
    static func forAccount(_ id: UUID) -> InternetCollection {
        if let value = values.object(forKey:id as NSUUID) { return value }
        let value = InternetCollection(id)
        values.setObject(value,forKey:id as NSUUID)
        return value
    }
}

struct MobileDevices: View {
    let account: DeviceAccount
    let login: DeviceAccount.Login
    @Binding var selected: MobileTarget?
    @State private var library: InternetCollection
    @State private var shelf = MobileShelf.all
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var query = ""
    @State private var searching = false
    @State private var scroll = ScrollPosition(edge:.top)
    @FocusState private var searchFocused: Bool
    @State private var explanation: MobileTarget?
    @State private var pendingConnection: MobileTarget?
    @State private var rename: AccountDevice?
    @State private var managesAccount = false
    @State private var forget = false
    @State private var creating = false
    @State private var groupName = ""
    @State private var adding: UUID?
    @State private var deleting: String?
    @State private var clearHistory = false
    @State private var assistance = PhoneAssistance()
    @Environment(\.scenePhase) private var phase
    @Environment(AppModel.self) private var model
    private var listening: Bool {
        phase != .background && !model.isLocked && selected == nil &&
            account.login?.session.deviceID == local && !managesAccount
    }
    private var available: Bool {
        listening && phase == .active && rename == nil && explanation == nil && !creating &&
            deleting == nil && !forget && !clearHistory && account.directory?.revision != nil
    }
    private var listener: String? {
        listening ? local.uuidString+"-"+String(assistance.retry) : nil
    }
    private func shelves(_ index:MobileInventory) -> [MobileShelf] {
        guard index.controllers().contains(where:{ $0.id != local }) else { return MobileShelf.standard }
        return [.all,.phones,.ready,.favorites,.recent]
    }
    private func count(_ item:MobileShelf, _ index:MobileInventory) -> Int {
        let phones = index.controllers().filter { $0.id != local }.count
        return index.hosts(item).count + (item == .all || item == .phones ? phones : 0)
    }
    @AppStorage("mobileQuality") private var quality = NativeQuality.balanced
    @AppStorage("internet.listLayout") private var list = false
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var type

    init(account: DeviceAccount, login: DeviceAccount.Login, selected: Binding<MobileTarget?>) {
        self.account = account
        self.login = login
        _selected = selected
        _library = State(initialValue:MobileLibraries.forAccount(login.session.accountID))
    }

    private var local: UUID { login.session.deviceID }
    private var groups: [String] { library.prefs.groups.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    private var cleanName: String? { MobileShelf.newGroup(groupName,existing:groups) }
    private var filtering: Bool { !query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
    private var isGroup: Bool { if case .group = shelf { return true }; return false }
    private func state(_ d: AccountDevice, _ now: Date) -> InternetDeviceState {
        account.directory?.internetState(d,local:local,at:now,confirmed:!account.statusUnconfirmed) ?? .unknown
    }
    private func choose(_ d: AccountDevice, viewing: Bool = false) {
        present(MobileTarget(device:d,viewing:viewing))
    }
    private func present(_ request: MobileTarget) {
        guard account.login?.session.deviceID == local, selected == nil,
              let fresh = request.refreshed(in:account.directory,local:local,at:.now,confirmed:!account.statusUnconfirmed)
        else { return }
        searchFocused = false
        if fresh.state == .ready {
            account.message = nil
            selected = fresh.target
        } else { explanation = fresh.target }
    }
    private func select(_ target: MobileShelf) {
        shelf = target
        hideSearch()
    }
    private func hideSearch() {
        searchFocused = false
        query = ""
        searching = false
    }
    private func createGroup(for id: UUID? = nil) {
        groupName = ""
        adding = id
        creating = true
    }
    private func toggleFavorite(_ id: UUID) {
        if library.prefs.favorites.contains(id) { library.prefs.favorites.remove(id) }
        else { library.prefs.favorites.insert(id) }
    }
    private func refresh() { Task { await account.retryDeviceAccess() } }

    var body: some View {
        GeometryReader { bounds in
            let wide = UIDevice.current.userInterfaceIdiom == .pad && sizeClass == .regular &&
                       bounds.size.width >= 760 && !type.isAccessibilitySize
            TimelineView(.periodic(from:.now,by:5)) { time in
                let index = MobileInventory(directory:account.directory,local:local,at:time.date,
                                            confirmed:!account.statusUnconfirmed,favorites:library.prefs.favorites,
                                            recent:library.prefs.recent,groups:library.prefs.groups)
                if wide {
                    NavigationSplitView(columnVisibility:$columns) {
                        sidebar(index)
                            .navigationSplitViewColumnWidth(min:200,ideal:226,max:282)
                    } detail: {
                        content(index,now:time.date,wide:true)
                    }.navigationSplitViewStyle(.balanced)
                } else {
                    NavigationStack { content(index,now:time.date,wide:false) }
                }
            }
        }
        .onChange(of:available,initial:true) { assistance.permissions(available:available) }
        .onChange(of:account.directory?.devices) {
            if let devices = account.directory?.devices {
                assistance.checkMembers(devices)
                if shelf == .phones && !devices.contains(where:{ $0.id != local && $0.platform != .mac }) {
                    select(.all)
                }
            }
        }
        .onChange(of:model.isLocked) { if model.isLocked { assistance.end() } }
        .task(id:listener) {
            guard listening else { return }
            await assistance.listen(account:account,login:login)
        }
        .fullScreenCover(isPresented:Binding(get:{ assistance.presenting },set:{ if !$0 { assistance.end() } })) {
            PhoneSession(assistance:assistance)
        }
        .onChange(of:groups) {
            if case .group(let name) = shelf, !groups.contains(name) { select(.all) }
        }
        .sheet(isPresented:$managesAccount) { AccountPanel(account:account,connect:nil) }
        .sheet(item:$rename) { RenameAccountDevice(account:account,device:$0) }
        .sheet(item:$explanation,onDismiss:{
            if let destination = pendingConnection {
                pendingConnection = nil
                present(destination)
            }
        }) { target in
            MobileAvailability(account:account,target:target,local:local) { next in
                pendingConnection = next
                explanation = nil
            }.presentationDetents([.medium,.large]).presentationDragIndicator(.visible)
        }
        .alert("新建分组",isPresented:$creating) {
            TextField("分组名称", text:$groupName).autocorrectionDisabled()
            Button("取消",role:.cancel) {}
            Button("创建") {
                guard let name = cleanName else { return }
                if let id = adding, account.directory?.devices.contains(where:{ $0.id == id }) == true {
                    library.prefs.groups[name] = [id]
                } else { library.prefs.groups[name] = [] }
                if adding == nil { select(.group(name)) }
            }.disabled(cleanName == nil)
        } message: { Text("在这台设备上整理电脑。名称最多 30 个字，不能与已有分组重复。") }
        .alert("删除分组？",isPresented:Binding(get:{ deleting != nil },set:{ if !$0 { deleting = nil } }),
               presenting:deleting) { name in
            Button("取消",role:.cancel) {}
            Button("删除分组",role:.destructive) {
                if shelf == .group(name) { select(.all) }
                library.prefs.groups.removeValue(forKey:name)
            }
        } message: { name in Text("删除「" + name + "」会保留账号中的所有电脑。") }
        .alert("清空最近连接？",isPresented:$clearHistory) {
            Button("取消",role:.cancel) {}
            Button("清空记录",role:.destructive) { library.prefs.recent = [] }
        } message: { Text("只清空这台设备上的连接记录，保留所有电脑和收藏。") }
        .fullScreenCover(item:$selected) { target in
            MobileSession(target:target,account:account,quality:library.prefs.quality[target.device.id] ?? quality,library:library)
        }
    }

    // MARK: Navigation

    private func sidebar(_ index: MobileInventory) -> some View {
        ScrollView {
            VStack(alignment:.leading,spacing:4) {
                ForEach(shelves(index),id:\.self) { item in
                    sideButton(item,count:count(item,index))
                }
                HStack {
                    Text("分组").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Button { createGroup() } label: {
                        Image(systemName:"plus").frame(width:44,height:44)
                    }.accessibilityLabel("新建分组")
                }.padding(.leading,13).padding(.top,12)
                if groups.isEmpty {
                    Text("在电脑的更多菜单中，将它加入分组。")
                        .font(.footnote).foregroundStyle(.secondary)
                        .padding(.horizontal,13).fixedSize(horizontal:false,vertical:true)
                }
                ForEach(groups,id:\.self) { name in
                    sideButton(.group(name),count:index.hosts(.group(name)).count)
                        .contextMenu {
                            Button("删除分组",systemImage:"trash",role:.destructive) { deleting = name }
                        }
                }
            }.padding(.horizontal,12).padding(.vertical,14)
        }
        .navigationTitle("SoSoRemote").navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge:.bottom) {
            accountMenu(expanded:true).padding(14)
        }
    }

    private func sideButton(_ item: MobileShelf, count: Int) -> some View {
        let chosen = shelf == item
        return Button { select(item) } label: {
            HStack(spacing:10) {
                Image(systemName:item.symbol).frame(width:24)
                Text(item.title).lineLimit(1)
                Spacer(minLength:0)
                Text(String(count)).font(.footnote).monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.body.weight(chosen ? .semibold : .regular))
            .foregroundStyle(chosen ? Color.accentColor : Color.primary)
            .padding(.horizontal,12).frame(minHeight:47)
            .background(chosen ? Color.accentColor.opacity(0.13) : .clear,in:RoundedRectangle(cornerRadius:14))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(chosen ? .isSelected : [])
            .accessibilityIdentifier("internet.shelf." + item.identifier)
    }

    private func compactFilters(_ index: MobileInventory) -> some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing:8) {
                    ForEach(shelves(index),id:\.self) { item in
                        let chosen = item == shelf
                        Button { select(item) } label: {
                            HStack(spacing:5) {
                                Text(item == .all ? "全部" : item == .favorites ? "收藏" : item == .recent ? "最近" : item.title)
                                if item == .ready {
                                    Text(String(index.hosts(.ready).count)).font(.caption.bold()).monospacedDigit()
                                }
                            }.font(.subheadline.weight(.semibold)).lineLimit(1)
                                .padding(.horizontal,12).frame(minHeight:37)
                                .foregroundStyle(chosen ? Color.white : Color.secondary)
                                .background(chosen ? Color.accentColor : Color(uiColor:.secondarySystemGroupedBackground),in:Capsule())
                                .frame(minHeight:44)
                        }
                        .id(item).buttonStyle(.plain)
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                        .accessibilityIdentifier("internet.shelf." + item.identifier)
                    }
                    Menu {
                        ForEach(groups,id:\.self) { name in
                            Button(name,systemImage:shelf == .group(name) ? "checkmark" : "folder") { select(.group(name)) }
                                .accessibilityIdentifier("internet.shelf." + MobileShelf.group(name).identifier)
                        }
                        Button("新建分组",systemImage:"folder.badge.plus") { createGroup() }
                    } label: {
                        HStack(spacing:4) {
                            Image(systemName:"folder")
                            if isGroup { Text(shelf.title).font(.subheadline).lineLimit(1).frame(maxWidth:154) }
                            Image(systemName:"chevron.down").font(.caption2)
                        }.foregroundStyle(isGroup ? Color.white : Color.secondary)
                            .padding(.horizontal,12).frame(minHeight:37)
                            .background(isGroup ? Color.accentColor : Color(uiColor:.secondarySystemGroupedBackground),in:Capsule())
                            .frame(minHeight:44)
                    }.id("groups").accessibilityLabel("分组").accessibilityIdentifier("internet.groups")
                }
            }.scrollIndicators(.hidden)
            .onChange(of:shelf,initial:true) {
                if isGroup { reader.scrollTo("groups",anchor:.trailing) }
                else { reader.scrollTo(shelf) }
            }
        }
    }

    private func accountMenu(expanded: Bool) -> some View {
        Menu {
            Text(login.email)
            Button("管理设备与密码",systemImage:"person.badge.key.fill") { managesAccount = true }
                .accessibilityIdentifier("internet.manage")
            ConnectionQualityMenu(preference:$quality)
        } label: {
            if expanded {
                HStack(spacing:11) {
                    Image(systemName:"person.fill").font(.headline).foregroundStyle(.white).frame(width:36,height:36)
                        .background(.blue.gradient,in:Circle())
                    VStack(alignment:.leading,spacing:3) {
                        Text("账号与设置").font(.subheadline.weight(.semibold))
                        Text("此 iPad").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength:0)
                    Image(systemName:"chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
                }.foregroundStyle(.primary).padding(.horizontal,7).frame(minHeight:52).contentShape(Rectangle())
            } else {
                Image(systemName:"person.crop.circle")
            }
        }
        .accessibilityLabel("账号与设置").accessibilityIdentifier("internet.account")
    }

    private var search: some View {
        HStack {
            HStack(spacing:10) {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索电脑名称或设备编号",text:$query)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.search).focused($searchFocused)
                    .accessibilityIdentifier("internet.query")
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary).frame(width:35,height:44)
                    }.accessibilityLabel("清除搜索")
                }
            }.padding(.horizontal,14).frame(minHeight:46)
                .background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:15))
            Button("取消") { hideSearch() }.frame(minHeight:44)
        }.onAppear { searchFocused = true }
    }

    // MARK: Computer library

    private func content(_ index: MobileInventory, now: Date, wide: Bool) -> some View {
        let devices = index.hosts(shelf,query:query)
        let controllers = index.controllers(query:query)
        let isList = list && !type.isAccessibilitySize
        let grid = isList || type.isAccessibilitySize ?
            [GridItem(.flexible())] : [GridItem(.adaptive(minimum:260,maximum:520),spacing:16)]
        return ScrollView {
            VStack(alignment:.leading,spacing:16) {
                if searching { search }
                if !wide { compactFilters(index) }
                notifications
                if let message = assistance.notice {
                    HStack {
                        Text(message).font(.subheadline).foregroundStyle(.secondary)
                        Spacer()
                        Button { assistance.notice = nil } label: {
                            Image(systemName:"xmark.circle.fill").frame(width:44,height:44)
                        }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("关闭提示")
                    }
                }
                if account.directory?.revision == nil && !account.statusUnconfirmed {
                    ProgressView("正在同步设备").frame(maxWidth:.infinity).padding(.top,60)
                } else {
                    if !devices.isEmpty {
                        LazyVGrid(columns:grid,spacing:isList ? 10 : 18) {
                            ForEach(devices) { d in
                                let availability = state(d,now)
                                MobileComputerCard(device:d,state:availability,isFavorite:library.prefs.favorites.contains(d.id),
                                                   isRecent:library.prefs.recent.first == d.id,list:isList,
                                                   open:{ choose(d) },watch:{ choose(d,viewing:true) },toggleFavorite:{ toggleFavorite(d.id) }) {
                                    options(d,available:availability == .ready)
                                }
                            }
                        }
                    } else if (shelf != .all && shelf != .phones) || (filtering && controllers.isEmpty) ||
                                (shelf == .all && !filtering && controllers.allSatisfy({ $0.id == local })) {
                        empty
                    }
                    if (shelf == .all || shelf == .phones) && (!controllers.isEmpty || (!filtering && shelf == .phones)) {
                        PhoneSection(assistance:assistance,devices:controllers,local:local,filtering:filtering,
                                     showAll:shelf == .phones) { rename = $0 }.padding(.top,6)
                    }
                }
            }.padding(.horizontal,wide ? 22 : 16).padding(.top,wide ? 14 : 4).padding(.bottom,24)
                .frame(maxWidth:.infinity,alignment:.leading)
        }
        .background(Color(uiColor:.systemGroupedBackground))
        .navigationTitle(wide ? shelf.title : "我的设备")
        .navigationBarTitleDisplayMode(.large)
        .scrollDismissesKeyboard(.interactively)
        .scrollPosition($scroll)
        .onChange(of:shelf) { scroll.scrollTo(edge:.top) }
        .onChange(of:searching) { if searching { scroll.scrollTo(edge:.top) } }
        .refreshable { await account.retryDeviceAccess() }
        .toolbar {
            ToolbarItemGroup(placement:.topBarTrailing) {
                Button {
                    if searching { hideSearch() }
                    else { searching = true }
                } label: { Image(systemName:"magnifyingglass") }
                .accessibilityLabel("搜索设备").accessibilityIdentifier("internet.search")
                if wide {
                    Button(action:refresh) { Image(systemName:"arrow.clockwise") }.accessibilityLabel("刷新设备")
                }
                Menu {
                    if !type.isAccessibilitySize {
                        Button(list ? "切换网格" : "切换列表",systemImage:list ? "square.grid.2x2" : "list.bullet") {
                            list.toggle()
                        }.accessibilityIdentifier("internet.layout")
                    }
                    if !wide { Button("刷新设备",systemImage:"arrow.clockwise",action:refresh) }
                    Button("新建分组",systemImage:"folder.badge.plus") { createGroup() }
                    if case .group(let name) = shelf {
                        Button("删除分组",systemImage:"trash",role:.destructive) { deleting = name }
                    }
                    if shelf == .recent && !library.prefs.recent.isEmpty {
                        Button("清空最近连接",systemImage:"clock.badge.xmark",role:.destructive) { clearHistory = true }
                    }
                } label: { Image(systemName:"ellipsis") }
                .accessibilityLabel("设备显示与管理").accessibilityIdentifier("internet.display")
                if !wide || columns == .detailOnly { accountMenu(expanded:false) }
            }
        }
    }

    @ViewBuilder private var notifications: some View {
        if let message = account.message {
            HStack {
                Text(message).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("关闭") { account.message = nil }.fixedSize()
            }
        }
        if account.failedSignOut == local {
            Button("仅清除本机登录",role:.destructive) { forget = true }
                .confirmationDialog("无法联系服务。仅在本机退出？",isPresented:$forget,titleVisibility:.visible) {
                    Button("仅在本机退出",role:.destructive) { Task { await account.forgetLocalLogin(local) } }
                } message: { Text("账号中将保留原设备记录，可从其他设备移除。") }
        }
        if account.statusUnconfirmed {
            HStack {
                Label("设备状态待确认，正在重试",systemImage:"wifi.exclamationmark")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("刷新",action:refresh)
            }
        }
    }

    @ViewBuilder private var empty: some View {
        if filtering {
            ContentUnavailableView {
                Label("未找到设备",systemImage:"magnifyingglass")
            } description: {
                Text("请检查设备名称、编号或当前分类。")
            } actions: { Button("清除搜索") { hideSearch() } }
        } else if shelf == .all && !account.statusUnconfirmed {
            VStack(spacing:14) {
                MobileDisplay(companion:true).frame(height:108).padding(.bottom,8)
                Text("连接第一台 Mac").font(.title2.bold())
                Text("在 Mac 上打开 SoSoRemote，登录同一账号，在本机卡片上点「启用远控」。")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth:310)
                Button("刷新设备",action:refresh).buttonStyle(.bordered)
            }.frame(maxWidth:.infinity).padding(26)
                .background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:22))
        } else if shelf != .all {
            ContentUnavailableView {
                Label(shelf == .favorites ? "尚未收藏电脑" : shelf == .recent ? "暂无连接记录" :
                        shelf == .ready ? "没有可连接的电脑" : "这个分组还是空的",systemImage:shelf.symbol)
            } description: {
                Text(shelf == .favorites ? "点电脑卡片上的星标，即可在这里找到它。" :
                     shelf == .recent ? "打开过的远程桌面会按时间出现在这里。" :
                     shelf == .ready ? "请在已登录的 Mac 上启用远控并保持唤醒。" : "在电脑的更多菜单中选择「加入分组」。")
            } actions: { Button("查看全部电脑") { select(.all) }.buttonStyle(.bordered) }
        }
    }

    @ViewBuilder private func options(_ d: AccountDevice, available: Bool) -> some View {
        if available {
            Button("进入桌面",systemImage:"arrow.up.right") { choose(d) }
            Button("仅观看",systemImage:"eye") { choose(d,viewing:true) }
                .accessibilityIdentifier("internet.startViewing")
        }
        Button("设备详情",systemImage:"info.circle") { explanation = MobileTarget(device:d,viewing:false) }
        Divider()
        Button(library.prefs.favorites.contains(d.id) ? "取消收藏" : "收藏",systemImage:"star") { toggleFavorite(d.id) }
        Button("重命名",systemImage:"pencil") { rename = d }
        Menu("加入分组",systemImage:"folder") {
            ForEach(groups,id:\.self) { name in
                Toggle(name,isOn:Binding(get:{ library.prefs.groups[name]?.contains(d.id) == true },set:{ value in
                    if value { library.prefs.groups[name]?.insert(d.id) }
                    else { library.prefs.groups[name]?.remove(d.id) }
                }))
            }
            Button("新建分组",systemImage:"folder.badge.plus") { createGroup(for:d.id) }
                .accessibilityIdentifier("internet.createGroupForDevice")
        }
        Menu("连接画质",systemImage:"display") {
            Picker("下次连接这台 Mac", selection:Binding(
                get:{ library.prefs.quality[d.id] },set:{ library.prefs.quality[d.id] = $0 })) {
                Text("跟随默认设置").tag(nil as NativeQuality?)
                Text("自动").tag(NativeQuality.balanced as NativeQuality?)
                Text("省流量").tag(NativeQuality.saver as NativeQuality?)
                Text("高清").tag(NativeQuality.sharp as NativeQuality?)
            }.pickerStyle(.inline)
        }
        if library.prefs.recent.contains(d.id) {
            Button("从最近连接中移除",systemImage:"clock.badge.xmark") {
                library.prefs.recent.removeAll { $0 == d.id }
            }
        }
    }

}

private struct MobileAvailability: View {
    let account: DeviceAccount
    let target: MobileTarget
    let local: UUID
    let connect: (MobileTarget) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var refreshing = false

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from:.now,by:3)) { clock in
                if let fresh = target.refreshed(in:account.directory,local:local,at:clock.date,confirmed:!account.statusUnconfirmed) {
                    let current = fresh.target.device
                    let state = fresh.state
                    ScrollView {
                        VStack(spacing:16) {
                            Label(state.title,systemImage:state == .ready ? "checkmark.circle.fill" : "info.circle.fill")
                                .font(.headline).foregroundStyle(state.mobileTint)
                            Text(current.name).font(.title2.weight(.semibold))
                            Text(state.help(for:current)).foregroundStyle(.secondary)
                            if let seen = current.lastSeenAt {
                                Text("上次在线 " + seen.formatted(.dateTime.year().month().day().hour().minute().locale(Locale(identifier:"zh_CN")))).font(.footnote).foregroundStyle(.secondary)
                            }
                            Text("设备编号 " + current.displayCode).font(.footnote.monospaced()).foregroundStyle(.secondary)
                                .textSelection(.enabled)
                            if state == .ready {
                                Button(target.viewing ? "仅观看" : "进入桌面") { connect(fresh.target) }
                                    .buttonStyle(.borderedProminent)
                                if !target.viewing {
                                    Button("仅观看") { connect(MobileTarget(device:current,viewing:true)) }.buttonStyle(.bordered)
                                }
                            } else {
                                Button(refreshing ? "正在刷新…" : "刷新状态") {
                                    refreshing = true
                                    Task { await account.retryDeviceAccess(); refreshing = false }
                                }.disabled(refreshing).buttonStyle(.bordered)
                            }
                        }.multilineTextAlignment(.center).frame(maxWidth:420).padding(24)
                            .frame(maxWidth:.infinity)
                    }
                } else {
                    ContentUnavailableView("设备已移除",systemImage:"desktopcomputer.trianglebadge.exclamationmark")
                }
            }.navigationTitle("设备详情").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { dismiss() } }
        }
    }
}
#endif

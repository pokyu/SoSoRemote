import OpenScreensCore
import SwiftUI

/// The library: every saved computer, organised by the sidebar.
public struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    #endif

    @State private var filter: LibraryFilter?
    @State private var searchText = ""
    @State private var selection = Set<Computer.ID>()
    @State private var editor: ComputerEditor.Request?
    @State private var taggingComputer: Computer?
    @State private var collapsedTagSections: Set<String> = []
    @Environment(\.scenePhase) private var accountPhase
    @State private var accountTarget: DeviceAccount.Destination?
    @State private var showsAccount = false
    private let account = DeviceAccount.shared
    @State private var showsQuickConnect = false
    @State private var pendingExternalTarget: ConnectionTarget?
    @State private var pendingDeletion: Set<Computer.ID> = []
    @State private var showsDeleteConfirmation = false
    #if os(iOS)
    @State private var presented: PresentedSession?
    @State private var showsSettings = false
    /// Whether Settings was closed to open the demo computer.
    @State private var opensDemoNext = false
    @State private var filesComputer: Computer?
    #endif

    /// - Parameter section: The section of the library to open at.
    public init(showing section: LibraryFilter = .all) {
        _filter = State(initialValue: section)
    }

    private var activeFilter: LibraryFilter { filter ?? .all }

    private var visibleComputers: [Computer] {
        let matching = activeFilter.computers(in: model.library).filter { $0.matches(searchText) }
        return activeFilter.hasIntrinsicOrder ? matching : model.settings.librarySort.sorted(matching)
    }

    public var body: some View {
        NavigationSplitView {
            LibrarySidebar(filter: $filter)
                .navigationSplitViewColumnWidth(min: 190, ideal: 224, max: 320)
        } detail: {
            content
                .safeAreaInset(edge: .top, spacing: 0) {
                    if activeFilter == .all, !model.isLocked, let local = account.login?.session.deviceID {
                        AccountMacStrip(account: account, local: local, search: searchText) { target in
                            guard !model.isLocked, !showsSession, !showsAccount else { return }
                            guard let target else { showsAccount = true; return }
                            if let session = model.sessions.openAccount(target) { present(session) }
                        }
                    }
                }
                .libraryNotices()
                .updateBanner()
                .supportCard()
                .navigationTitle(activeFilter.title(in: model.library))
                .toolbar { toolbar }
        }
        .searchable(text: $searchText, prompt: "Search Computers")
        .sheet(isPresented: $showsAccount, onDismiss: {
            guard let target = accountTarget else { return }
            accountTarget = nil
            guard !model.isLocked, let session = model.sessions.openAccount(target) else { return }
            present(session)
        }) {
            AccountPanel(account: account) { target in
                guard showsAccount, !model.isLocked else { return }
                accountTarget = target
                showsAccount = false
            }
        }
        #if DEBUG && (targetEnvironment(simulator) || os(macOS))
        .task {
            if !model.isLocked, await account.startAccountDemo() { showsAccount = true }
        }
        #endif
        .task(id: visibleDirectory) {
            guard visibleDirectory != nil else { return }
            await account.watchDevices()
        }
        .task(id: accountPhase) {
            #if os(iOS)
            guard accountPhase == .active else { return }
            #endif
            while !Task.isCancelled {
                #if os(macOS)
                if !account.publishing { await account.refresh() }
                #else
                await account.refresh()
                #endif
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
            }
        }
        .sheet(item: $editor) { request in
            ComputerEditor(request: request)
        }
        .sheet(item: $taggingComputer) { computer in
            AddTagSheet(computerID: computer.id)
        }
        .sheet(isPresented: $showsQuickConnect) {
            QuickConnectView { target in
                connect(to: target)
            }
        }
        .confirmationDialog(
            deletionTitle,
            isPresented: $showsDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                model.delete(pendingDeletion)
                selection.subtract(pendingDeletion)
                pendingDeletion = []
            }
            Button("Cancel", role: .cancel) {
                pendingDeletion = []
            }
        } message: {
            Text("Saved passwords for the deleted computers are removed from the keychain too.")
        }
        .environment(\.libraryActions, actions)
        .asksToConnect(to: $pendingExternalTarget, isInFront: !showsSession) {
            connect(to: $0)
        }
        .onOpenURL { url in
            if let link = AppLink(url: url) {
                open(link)
            }
        }
        .onChange(of: model.pendingLink, initial: true) { _, link in
            guard let link, !model.isLocked else { return }
            model.pendingLink = nil
            open(link)
        }
        .onChange(of: model.isLocked) { _, locked in
            guard !locked, let link = model.pendingLink else { return }
            model.pendingLink = nil
            open(link)
        }
        .onChange(of: model.lock.isAuthenticating) { _, authenticating in
            // A link waits for the lock to open. When the attempt ends with
            // the lock still shut, the link goes, rather than being followed
            // the next time the app is unlocked for something else.
            if !authenticating, model.isLocked {
                model.pendingLink = nil
            }
        }
        #if DEBUG
        .task {
            DebugSampleData.seedIfRequested(model: model)
            if let section = DebugAutomation.requestedSection {
                filter = section
            }
            DebugAutomation.runIfRequested(model: model) { present($0) }
            DebugAutomation.runFilesIfRequested(model: model) { browseFiles(on: $0) }
            if ProcessInfo.processInfo.environment["OPENSCREENS_EDIT"] == "first",
               let computer = model.library.computers.first {
                editor = .edit(computer)
            }
            if ProcessInfo.processInfo.environment["OPENSCREENS_SETTINGS"] != nil {
                #if os(macOS)
                openSettings()
                #else
                showsSettings = true
                #endif
            }
            #if os(macOS)
            DebugAutomation.writeMenusIfRequested()
            #endif
        }
        #endif
        #if os(iOS)
        .fullScreenCover(item: $presented) { presented in
            let session = presented.session
            SessionScreen(session: session) {
                model.sessions.close(session)
                // One that was ended for another says so too.
                if self.presented?.session === session {
                    self.presented = nil
                }
            }
            .id(session.id)
            .onChange(of: model.sessions.sessions.contains { $0 === session }, initial: true) { _, active in
                if !active, self.presented?.session === session { self.presented = nil }
            }
            .asksToConnect(to: $pendingExternalTarget, isInFront: true) {
                connect(to: $0)
            }
            .environment(model)
        }
        .sheet(isPresented: $showsSettings) {
            // One thing takes the place of another here once it is gone.
            if opensDemoNext {
                opensDemoNext = false
                present(model.sessions.openDemo())
            }
        } content: {
            SettingsView { opensDemoNext = true }
                .environment(model)
        }
        .sheet(item: $filesComputer) { computer in
            FileBrowserView(computer: computer)
                .environment(model)
        }
        #endif
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        let computers = visibleComputers
        if activeFilter == .nearby {
            NearbyContent(searchText: searchText)
        } else if activeFilter == .tailscale {
            TailscaleContent(searchText: searchText)
        } else if model.library.computers.isEmpty, activeFilter == .all, account.login != nil {
            if searchText.isEmpty {
                ContentUnavailableView {
                    Label("本地收藏", systemImage: "star")
                } description: {
                    Text("同账号的在线 Mac 会显示在上方。也可以手动添加其他电脑。")
                } actions: {
                    Button("管理账号设备") { showsAccount = true }
                    Button("添加电脑") { addComputer() }
                }
            } else {
                emptySearch
            }
        } else if model.library.computers.isEmpty {
            EmptyLibraryView(
                onAccount: { showsAccount = true },
                onAdd: { addComputer() },
                onQuickConnect: { showsQuickConnect = true },
                onDemo: { present(model.sessions.openDemo()) })
        } else {
            VStack(spacing: 0) {
                if let group = activeGroup {
                    let groupTags = model.library.tags(in: group.id)
                    if !groupTags.isEmpty {
                        groupTagBar(group: group, tags: groupTags)
                    }
                }
                if computers.isEmpty {
                    if searchText.isEmpty {
                        ContentUnavailableView(
                            "Nothing Here Yet",
                            systemImage: activeFilter.symbolName,
                            description: Text(emptyDescription))
                    } else {
                        emptySearch
                    }
                } else {
                    switch model.settings.libraryLayout {
                    case .grid:
                        grid(computers)
                    case .list:
                        list(computers)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var emptySearch: some View {
        if activeFilter == .all, let local = account.login?.session.deviceID,
           account.directory?.availableHosts(excluding: local, at: .now, matching: searchText).isEmpty == false {
            Color.clear
        } else {
            ContentUnavailableView.search(text: searchText)
        }
    }

    private var activeGroup: ComputerGroup? {
        switch activeFilter {
        case .group(let id), .groupTag(let id, _):
            model.library.group(id)
        default:
            nil
        }
    }

    private func groupTagBar(group: ComputerGroup, tags: [String]) -> some View {
        let activeTag: String? = if case .groupTag(_, let tag) = activeFilter { tag } else { nil }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                groupTagChip(title: String(localized: "All"), isSelected: activeTag == nil) {
                    filter = .group(group.id)
                }
                ForEach(tags, id: \.self) { tag in
                    let isSelected = activeTag?.caseInsensitiveCompare(tag) == .orderedSame
                    groupTagChip(title: "#\(tag)", isSelected: isSelected) {
                        filter = isSelected ? .group(group.id) : .groupTag(group.id, tag)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private func groupTagChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary),
                    in: .capsule)
                .foregroundStyle(isSelected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    private var emptyDescription: LocalizedStringKey {
        switch activeFilter {
        case .favorites: "Mark a computer as a favorite to keep it here."
        case .recents: "Computers you connect to will appear here."
        case .group: "Drag computers here, or choose Move to Group from a computer's menu."
        default: "No computers match."
        }
    }

    /// The tags whose computers are not shown.
    private var foldedSections: Set<LibraryTagSection.ID> {
        model.settings.groupsLibraryByTag ? collapsedTagSections : []
    }

    private func grid(_ computers: [Computer]) -> some View {
        let isCompact = model.settings.libraryCardSize == .compact
        let spacing: CGFloat = isCompact ? 8 : 12
        return ScrollView {
            if model.settings.groupsLibraryByTag {
                let sections = LibraryTagSection.group(computers)
                VStack(alignment: .leading, spacing: isCompact ? 14 : 18) {
                    ForEach(sections) { section in
                        let isCollapsed = collapsedTagSections.contains(section.id)
                        VStack(alignment: .leading, spacing: 10) {
                            Button {
                                withAnimation(.snappy(duration: 0.2)) {
                                    if isCollapsed {
                                        collapsedTagSections.remove(section.id)
                                    } else {
                                        collapsedTagSections.insert(section.id)
                                    }
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 12)
                                    Text(section.title)
                                        .font(.headline)
                                    Text("\(section.computers.count)")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(.quaternary, in: .capsule)
                                    Spacer()
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)

                            if !isCollapsed {
                                LazyVGrid(columns: gridColumns, spacing: spacing) {
                                    ForEach(section.computers) { computer in
                                        gridCard(computer, isCompact: isCompact, in: computers, allowsReorder: false)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(16)
            } else {
                LazyVGrid(columns: gridColumns, spacing: spacing) {
                    ForEach(computers) { computer in
                        gridCard(computer, isCompact: isCompact, in: computers, allowsReorder: canReorder)
                    }
                }
                .padding(16)
            }
        }
        #if os(macOS)
        .background {
            // Clicking empty space clears the selection.
            Color.clear
                .contentShape(.rect)
                .onTapGesture { selection = [] }
        }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.return) {
            guard let id = selection.visible(among: computers, folded: foldedSections).first,
                  let computer = model.library.computer(id) else {
                return .ignored
            }
            connect(to: computer)
            return .handled
        }
        .onDeleteCommand {
            requestDeletion(selection.visible(among: computers, folded: foldedSections))
        }
        #endif
    }

    @ViewBuilder
    private func gridCard(
        _ computer: Computer,
        isCompact: Bool,
        in computers: [Computer],
        allowsReorder: Bool
    ) -> some View {
        let card = ComputerCard(
            computer: computer,
            isSelected: selection.contains(computer.id),
            isCompact: isCompact)
            #if os(macOS)
            .onTapGesture(count: 2) { connect(to: computer) }
            .simultaneousGesture(TapGesture().onEnded { select(computer.id) })
            #else
            .onTapGesture { connect(to: computer) }
            #endif
            .contextMenu { ComputerMenu(computer: computer) }
            .draggable(computer.id.uuidString)

        if allowsReorder {
            card.dropDestination(for: String.self) { items, _ in
                guard let raw = items.first, let draggedID = UUID(uuidString: raw),
                      draggedID != computer.id else { return false }
                model.library.move(computers.map(\.id), moving: draggedID, to: computer.id)
                return true
            }
        } else {
            card
        }
    }

    private var gridColumns: [GridItem] {
        LibraryGrid.columns(model.settings.libraryCardSize, isNarrow: sizeClass == .compact)
    }

    private func list(_ computers: [Computer]) -> some View {
        List(selection: $selection) {
            ForEach(computers) { computer in
                ComputerRow(computer: computer)
                    .tag(computer.id)
                    .contextMenu { ComputerMenu(computer: computer) }
                    #if os(iOS)
                    .onTapGesture { connect(to: computer) }
                    .swipeActions(edge: .trailing) {
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            requestDeletion([computer.id])
                        }
                        Button("Edit", systemImage: "pencil") {
                            editor = .edit(computer)
                        }
                        .tint(.blue)
                    }
                    .swipeActions(edge: .leading) {
                        Button(
                            computer.isFavorite ? "Unfavorite" : "Favorite",
                            systemImage: computer.isFavorite ? "star.slash" : "star"
                        ) {
                            model.library.toggleFavorite(computer.id)
                        }
                        .tint(.yellow)
                    }
                    #endif
            }
            .onMove(perform: canReorder ? { offsets, destination in
                model.library.move(computers.map(\.id), fromOffsets: offsets, toOffset: destination)
            } : nil)
        }
        #if os(macOS)
        .contextMenu(forSelectionType: Computer.ID.self) { _ in
        } primaryAction: { ids in
            if let id = ids.first, let computer = model.library.computer(id) {
                connect(to: computer)
            }
        }
        .onDeleteCommand {
            requestDeletion(selection.visible(among: computers))
        }
        #endif
    }

    /// Manual order only means something when the whole section is visible
    /// in that order.
    private var canReorder: Bool {
        model.settings.librarySort == .manual && searchText.isEmpty && !activeFilter.hasIntrinsicOrder
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button("账号与设备", systemImage: "person.crop.circle") { showsAccount = true }
                .accessibilityIdentifier("account.devices")
            Button("Quick Connect", systemImage: "bolt") {
                showsQuickConnect = true
            }
            .help("Connect to an address without saving it")

            Button("Add Computer", systemImage: "plus") {
                addComputer()
            }
            .help("Add a computer to the library")
        }

        #if os(iOS)
        ToolbarItem(placement: .topBarLeading) {
            Button("Settings", systemImage: "gearshape") {
                showsSettings = true
            }
        }
        #endif

        ToolbarItem(placement: .secondaryAction) {
            @Bindable var settings = model.settings
            Menu("View Options", systemImage: "line.3.horizontal.decrease") {
                Picker("Layout", selection: $settings.libraryLayout) {
                    ForEach(LibraryLayout.allCases) { layout in
                        Label(layout.title, systemImage: layout.symbolName).tag(layout)
                    }
                }
                .pickerStyle(.inline)
                if settings.libraryLayout == .grid {
                    Picker("Card Size", selection: $settings.libraryCardSize) {
                        ForEach(LibraryCardSize.allCases) { size in
                            Text(size.title).tag(size)
                        }
                    }
                    .pickerStyle(.inline)
                    Toggle("Group by Tag", isOn: $settings.groupsLibraryByTag)
                }
                Picker("Sort By", selection: $settings.librarySort) {
                    ForEach(LibrarySort.allCases) { sort in
                        Text(sort.title).tag(sort)
                    }
                }
                .pickerStyle(.inline)
            }
        }
    }

    // MARK: - Actions

    private var actions: LibraryActions {
        LibraryActions(
            connect: { computer, configure in connect(to: computer, configure: configure) },
            open: { connect(to: $0) },
            browseFiles: { browseFiles(on: $0) },
            edit: { editor = .edit($0) },
            addTag: { taggingComputer = $0 },
            delete: { requestDeletion($0) },
            add: { addComputer($0) })
    }

    private func select(_ id: Computer.ID) {
        #if os(macOS)
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            if selection.contains(id) {
                selection.remove(id)
            } else {
                selection.insert(id)
            }
            return
        }
        #endif
        selection = [id]
    }

    private func addComputer(_ template: Computer? = nil) {
        var computer = template ?? Computer(name: "", host: "", settings: model.settings.defaultConnection)
        if template == nil {
            switch activeFilter {
            case .group(let id):
                computer.groupID = id
            case .groupTag(let id, let tag):
                computer.groupID = id
                computer.tags = [tag]
            case .tag(let tag):
                computer.tags = [tag]
            default:
                break
            }
        }
        editor = .new(computer)
        if template == nil, activeFilter.isDiscovery {
            // A computer added by hand goes to the library, not to a list
            // of what was found.
            filter = .all
        }
    }

    private func requestDeletion(_ ids: Set<Computer.ID>) {
        guard !ids.isEmpty else { return }
        pendingDeletion = ids
        showsDeleteConfirmation = true
    }

    private var deletionTitle: String {
        if pendingDeletion.count == 1,
           let id = pendingDeletion.first,
           let computer = model.library.computer(id) {
            return String(localized: "Delete “\(computer.displayName)”?")
        }
        return String(localized: "Delete \(pendingDeletion.count) Computers?")
    }

    private func connect(
        to computer: Computer,
        configure: ((inout ConnectionSettings) -> Void)? = nil
    ) {
        present(model.sessions.open(computer, configure: configure))
    }

    private func connect(to target: ConnectionTarget) {
        present(model.sessions.open(target))
    }

    private func browseFiles(on computer: Computer) {
        #if os(macOS)
        openWindow(id: WindowID.files, value: computer)
        #else
        filesComputer = computer
        #endif
    }

    private func open(_ link: AppLink) {
        if model.isLocked {
            model.pendingLink = link
            Task { await model.lock.unlock() }
            return
        }
        switch link {
        case .computer(let id):
            if let computer = model.library.computer(id) {
                connect(to: computer)
            }
        case .target(let target):
            pendingExternalTarget = target
        }
    }

    private func present(_ session: RemoteSession) {
        #if os(macOS)
        openWindow(id: WindowID.session, value: session.id)
        #else
        // The one on screen would run on with nowhere to see it or end it.
        if let current = presented?.session, current !== session {
            model.sessions.close(current)
        }
        presented = PresentedSession(session: session)
        #endif
    }

    /// Only poll while the library can display account shortcuts.
    private var visibleDirectory: UUID? {
        guard accountPhase == .active, !model.isLocked, activeFilter == .all,
              !showsSession, !showsAccount else { return nil }
        return account.directory?.sessionID
    }

    /// Whether a session is on screen in place of the library.
    private var showsSession: Bool {
        #if os(iOS)
        presented != nil
        #else
        false
        #endif
    }
}

#if os(iOS)
/// The session on screen. Every one has the same identity, so that another
/// takes its place on the screen that is up. A screen brought up while the
/// one before it was going stayed black, its controls at the very top.
private struct PresentedSession: Identifiable {
    let id = 0
    let session: RemoteSession
}
#endif

// MARK: - Links

/// Asks whether to connect to the address a link came with.
private struct LinkQuestion: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var target: ConnectionTarget?
    let isInFront: Bool
    let connect: (ConnectionTarget) -> Void

    func body(content: Content) -> some View {
        content.alert(
            "Connect to \(target?.host ?? "")?",
            isPresented: Binding(
                get: { isInFront && target != nil },
                set: { if !$0 { target = nil } }),
            presenting: target
        ) { target in
            Button("Connect") {
                self.target = nil
                connect(target)
            }
            Button("Cancel", role: .cancel) {
                self.target = nil
            }
        } message: { target in
            if model.library.existingComputer(host: target.host, port: target.port) != nil {
                Text("A link asked to connect to \(target.address), which is in your library. The settings and password saved for it are used.")
            } else {
                Text("A link asked to connect to \(target.address). Connect only to a computer you trust.")
            }
        }
    }
}

extension View {
    /// - Parameter isInFront: Whether this is what is on screen. A question
    ///   from a view behind has what is in front of it put away.
    fileprivate func asksToConnect(
        to target: Binding<ConnectionTarget?>, isInFront: Bool,
        connect: @escaping (ConnectionTarget) -> Void
    ) -> some View {
        modifier(LinkQuestion(target: target, isInFront: isInFront, connect: connect))
    }
}

// MARK: - Actions shared with child views

/// What rows, cards and menus can ask the library to do. Passed through the
/// environment so deeply nested views do not need a chain of closures.
struct LibraryActions {
    var connect: (Computer, ((inout ConnectionSettings) -> Void)?) -> Void = { _, _ in }
    /// Connects to an address that is not in the library.
    var open: (ConnectionTarget) -> Void = { _ in }
    /// Shows a computer's files.
    var browseFiles: (Computer) -> Void = { _ in }
    var edit: (Computer) -> Void = { _ in }
    var addTag: (Computer) -> Void = { _ in }
    var delete: (Set<Computer.ID>) -> Void = { _ in }
    var add: (Computer?) -> Void = { _ in }
}

/// Adds a new tag to a computer from its context menu, optionally scoped to
/// the computer's group so it does not clutter other groups.
private struct AddTagSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let computerID: UUID

    @State private var tagText = ""
    @State private var groupOnly = true

    private var computer: Computer? { model.library.computer(computerID) }
    private var group: ComputerGroup? { computer.flatMap { model.library.group(of: $0) } }

    private var enteredTags: [String] { Computer.tags(from: tagText) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Tag", text: $tagText, prompt: Text("SQL, Backup, Print"))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .onSubmit(save)
                    if let group {
                        Toggle("Only in \(group.name)", isOn: $groupOnly)
                    }
                } footer: {
                    if let group {
                        Text("Group tags appear only inside \(group.name). Turn off to make the tag global across groups.")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Add Tag")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add", action: save)
                        .disabled(enteredTags.isEmpty)
                }
            }
        }
        #if os(macOS)
        .frame(width: 380, height: 210)
        #endif
    }

    private func save() {
        let tags = enteredTags
        guard !tags.isEmpty else { return }
        for tag in tags {
            if groupOnly, let group {
                model.library.addGroupTag(tag, to: group.id)
            }
            model.library.addTag(tag, to: computerID)
        }
        dismiss()
    }
}

extension EnvironmentValues {
    @Entry var libraryActions = LibraryActions()
}

// MARK: - Empty state

private struct EmptyLibraryView: View {
    let onAccount: () -> Void
    let onAdd: () -> Void
    let onQuickConnect: () -> Void
    let onDemo: () -> Void

    var body: some View {
        // A scroll view, so that the text is never squeezed and a short
        // window still reaches all of it. It also keeps the height this
        // needs from becoming the least height of the split view: on the
        // Mac, a split view taller than its window is centred in it, which
        // puts the top of the sidebar out of sight.
        if #available(macOS 15, *) {
            ScrollView { paddedMessage }
                .defaultScrollAnchor(.center, for: .alignment)
                .scrollBounceBehavior(.basedOnSize)
        } else {
            // Centre content that fits, but keep the top reachable initially
            // in short windows where Sonoma only supports one scroll anchor.
            GeometryReader { bounds in
                ScrollView { paddedMessage.frame(minHeight: bounds.size.height) }
                    .scrollBounceBehavior(.basedOnSize)
            }
        }
    }

    private var paddedMessage: some View {
        message.padding(32).frame(maxWidth: .infinity)
    }

    private var message: some View {
        VStack(spacing: 24) {
            VStack(spacing: 14) {
                Image(systemName: "macbook.and.iphone")
                    .font(.system(size: 52, weight: .light))
                    .foregroundStyle(.white)
                    .frame(width: 106, height: 90)
                    .background(Color.indigo.gradient, in: RoundedRectangle(cornerRadius: 24))
                    .shadow(color: .indigo.opacity(0.2), radius: 12, y: 6)
                    .accessibilityHidden(true)
                Text("SoSoRemote")
                    .font(.largeTitle.weight(.bold))
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                Text("在不同设备登录同一账号，随时查看你的 Mac。")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Button(action: onAccount) {
                Label("登录或创建账号", systemImage: "person.crop.circle")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 34)
            }
            .glassProminentButtonStyle()
            .controlSize(.large)
            .frame(maxWidth: 340)
            .accessibilityIdentifier("account.welcome")
            VStack(alignment: .leading, spacing: 14) {
                tip("checkmark.circle", "登录后自动添加本机，无需扫码。")
                tip("desktopcomputer", "在被控 Mac 开启屏幕共享和同账号发现。")
                tip("network", "两端连接同一局域网，或使用 Tailscale 私有网络。")
            }
            .padding(18)
            .frame(maxWidth: 390, alignment: .leading)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 18))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    quickConnectButton
                    addButton
                }
                VStack(spacing: 10) {
                    addButton
                    quickConnectButton
                }
            }
            Button("体验演示电脑", systemImage: "play.desktopcomputer", action: onDemo)
                .buttonStyle(.borderless)
                .font(.body.weight(.medium))
        }
        .frame(maxWidth: 440)
    }

    private var quickConnectButton: some View {
        Button(action: onQuickConnect) {
            Label("Quick Connect", systemImage: "bolt")
                .lineLimit(1)
                .fixedSize()
        }
        .glassButtonStyle()
    }

    private var addButton: some View {
        Button(action: onAdd) {
            Label("Add Computer", systemImage: "plus")
                .lineLimit(1)
                .fixedSize()
        }
        .glassButtonStyle()
    }

    private func tip(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(.tint)
                .frame(width: 22)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

private extension AccountDevice {
    var connectionSubtitle: String {
        let route = network?.label ?? "账号在线"
        return "\(route) · \(displayCode)"
    }
    var connectionLabel: String {
        "连接 \(name) \(connectionSubtitle)" + (relayStatus.map { "，" + $0.label } ?? "")
    }
}

/// A shortcut to published hosts. Only the device ID enters the lookup.
/// The session manager rechecks the login and monitors revocation.
private struct AccountMacStrip: View {
    let account: DeviceAccount
    let local: UUID
    let search: String
    let open: (DeviceAccount.Destination?) -> Void
    @State private var lookup = AccountLookup()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { tick in
            let hosts = account.directory?.availableHosts(excluding: local, at: tick.date, matching: search) ?? []
            if lookup.device != nil {
                AccountLookupBanner(lookup: lookup, account: account, open: open)
            } else if account.statusUnconfirmed {
                HStack {
                    Label("设备状态待确认", systemImage: "wifi.exclamationmark")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("重新同步") { Task { await account.refresh(force: true) } }
                        .disabled(account.busy)
                        .accessibilityIdentifier("account.retrySync")
                }
                .font(.subheadline)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            } else if !hosts.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(hosts) { device in
                            Button {
                                lookup.start(device, account: account, open: open)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "desktopcomputer")
                                        .font(.title2).foregroundStyle(.tint)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(device.name).font(.headline).lineLimit(1)
                                        HStack(spacing: 5) {
                                            Circle().fill(.green).frame(width: 6, height: 6)
                                            Text(device.connectionSubtitle)
                                                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                        }
                                        if let status = device.relayStatus, status == .ready || status == .busy {
                                            Label(status.label, systemImage: "lock.shield")
                                                .font(.caption2).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                    Image(systemName: "arrow.right.circle.fill")
                                        .font(.title2).foregroundStyle(.tint)
                                }
                                .padding(12)
                                .frame(width: 248)
                                .background(.tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(account.busy)
                            .accessibilityLabel(device.connectionLabel)
                            .accessibilityIdentifier("account.connect." + device.id.uuidString)
                            .contextMenu {
                                if let login = account.login {
                                    if login.server.scheme == "https", device.relayStatus == .ready {
                                        Button("通过加密中继连接", systemImage: "lock.desktopcomputer") {
                                            lookup.start(device, account: account, relay: true, open: open)
                                        }
                                    }
                                    AccountPictureMenu(accountID: login.session.accountID, device: device)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onDisappear { lookup.cancel() }
        .onChange(of: phase) { if phase == .background { lookup.cancel() } }
        .onChange(of: local) { lookup.cancel() }
    }
}

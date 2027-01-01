#if os(macOS)
import AppKit
import OpenScreensCore
import SwiftUI

/// Identifiers of the app's windows.
public enum WindowID {
    public static let library = "library"
    public static let session = "session"
    public static let files = "files"
}

/// Every scene of the Mac app: the library, one window per session, and
/// Settings. The app target only has to create the model and return this.
public struct OpenScreensScenes: Scene {
    @Environment(\.openWindow) private var openWindow
    private let model: AppModel

    public init(model: AppModel) {
        self.model = model
        // Let AppKit offer Show Tab Bar, Merge All Windows and tab dragging
        // for session windows. Non-session windows opt out individually.
        NSWindow.allowsAutomaticWindowTabbing = true
    }

    public var body: some Scene {
        Window("SoSoRemote", id: WindowID.library) {
            Group {
                if DirectoryClient.internetOnly {
                    InternetLibrary(account: DeviceAccount.shared)
                        .onChange(of: model.isLocked) {
                            if model.isLocked { DeviceAccount.shared.accountSessions.revokeAll() }
                        }
                } else {
                    LibraryView()
                }
            }
                .background {
                    if DirectoryClient.internetOnly { LibraryStatusBridge() }
                }
                .disallowsWindowTabbing()
                .updateNotices()
                .appLock()
                .environment(model)
                .frame(minWidth: 720, minHeight: 440)
                .onReceive(NotificationCenter.default.publisher(
                    for: NSApplication.didBecomeActiveNotification)) { _ in
                    // Look for computers and catch up with iCloud whenever
                    // the app comes to the front; both are no-ops when
                    // there is nothing new.
                    model.becomeActive()
                }
                .task {
                    model.becomeActive()
                }
                .onWindowVisibilityChange { model.isLibraryVisible = $0 }
        }
        .defaultSize(width: DirectoryClient.internetOnly ? 1120 : 980, height: 680)
        // Always start with the library on screen, whichever windows were
        // open when the app last quit.
        .showLibraryOnLaunch()
        // Before macOS 15 a launch without an Open Application event may
        // create only the menu bar item. Present the unique library once.
        .onChange(of: ObjectIdentifier(model), initial: true) {
            if #unavailable(macOS 15) { openWindow(id: WindowID.library) }
        }
        .commands {
            if !DirectoryClient.internetOnly { LibraryCommands(model: model) }
        }
        .onChange(of: model.pendingLink) {
            // The library takes a link in as soon as it sees it. One that is
            // still there after a moment has found its window closed, or the
            // app locked.
            Task {
                try? await Task.sleep(for: .milliseconds(50))
                if !DirectoryClient.internetOnly { openWaitingLink() }
            }
        }

        WindowGroup(id: WindowID.session, for: RemoteSession.ID.self) { $sessionID in
            SessionWindow(sessionID: sessionID)
                .appLock()
                .environment(model)
        }
        .defaultSize(width: 1280, height: 800)
        .excludeFromRestoration()
        .commands {
            SessionCommands(model: model)
        }

        WindowGroup("Files", id: WindowID.files, for: Computer.self) { $computer in
            if let computer {
                FileBrowserView(computer: computer)
                    .disallowsWindowTabbing()
                    .appLock()
                    .environment(model)
                    .frame(minWidth: 520, minHeight: 360)
            }
        }
        .defaultSize(width: 720, height: 520)
        .excludeFromRestoration()

        Settings {
            SettingsView()
                // The switch for the lock is in here too.
                .appLock()
                .environment(model)
        }

        MenuBarExtra(
            "SoSoRemote",
            systemImage: "macbook.and.iphone",
            isInserted: Binding(
                get: { !DirectoryClient.internetOnly && model.settings.showsMenuBarItem },
                set: { model.settings.showsMenuBarItem = $0 })
        ) {
            MenuBarContent()
                .environment(model)
        }
    }

    private func openWaitingLink() {
        switch model.pendingLink {
        case .computer(let id) where !model.isLocked:
            // As from the menu bar, where the library stays closed as well.
            model.pendingLink = nil
            guard let computer = model.library.computer(id) else { return }
            openWindow(id: WindowID.session, value: model.sessions.open(computer).id)
        case .some:
            // Whether to connect to an address is the library's to ask, and
            // it is where the app is unlocked.
            openWindow(id: WindowID.library)
        case nil:
            break
        }
    }
}

// SceneBuilder supports a single availability branch but no if/else. Use
// its public availability wrappers to keep the same window ID on either OS.
// On Sonoma we present the library above and AppKit opts transient
// windows out of restoration when they attach.
private extension Scene {
    func showLibraryOnLaunch() -> some Scene {
        let scene = if #available(macOS 15, *) {
            SceneBuilder.buildLimitedAvailability(defaultLaunchBehavior(.presented))
        } else {
            SceneBuilder.buildLimitedAvailability(self)
        }
        return SceneBuilder.buildOptional(scene)
    }

    func excludeFromRestoration() -> some Scene {
        let scene = if #available(macOS 15, *) {
            SceneBuilder.buildLimitedAvailability(restorationBehavior(.disabled))
        } else {
            SceneBuilder.buildLimitedAvailability(self)
        }
        return SceneBuilder.buildOptional(scene)
    }
}

private extension View {
    @ViewBuilder func sessionToolbarVisibility(always: Bool) -> some View {
        if #available(macOS 15, *) {
            windowToolbarFullScreenVisibility(always ? .visible : .onHover)
        } else {
            self
        }
    }
}

/// The menu bar item: favourites and recents, one click from anywhere.
private struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        // A locked app does not list its computers here either.
        let favorites: [Computer] = model.isLocked ? [] : model.library.favorites
        let recents: [Computer] = model.isLocked
            ? []
            : Array(model.library.recents.filter { !$0.isFavorite }.prefix(6))

        if model.isLocked {
            Text("SoSoRemote Is Locked")
        } else if favorites.isEmpty, recents.isEmpty {
            Text("No Favorites or Recent Computers")
        }
        if !favorites.isEmpty {
            Section("Favorites") {
                ForEach(favorites) { computer in
                    button(for: computer)
                }
            }
        }
        if !recents.isEmpty {
            Section("Recents") {
                ForEach(recents) { computer in
                    button(for: computer)
                }
            }
        }
        Divider()
        Button("Show Library") {
            openWindow(id: WindowID.library)
            NSApp.activate()
        }
        SettingsLink {
            Text("Settings…")
        }
        Divider()
        Button("退出 SoSoRemote") {
            NSApp.terminate(nil)
        }
    }

    private func button(for computer: Computer) -> some View {
        Button {
            let session = model.sessions.open(computer)
            openWindow(id: WindowID.session, value: session.id)
            NSApp.activate()
        } label: {
            Label(computer.displayName, systemImage: computer.kind.symbolName)
        }
    }
}

/// The window that hosts one session.
struct SessionWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismissWindow) private var dismissWindow
    let sessionID: RemoteSession.ID?
    @State private var isFullScreen = false

    var body: some View {
        if let session = model.sessions.session(sessionID) {
            SessionView(session: session) {
                close(session)
            }
            // Where the toolbar is not there to say it.
            .overlay(alignment: .top) {
                if isFullScreen, !model.settings.alwaysShowsToolbarInFullScreen {
                    MicrophoneBadge(session: session)
                        .padding(.top, 6)
                }
            }
            .animation(.smooth(duration: 0.25), value: session.microphoneUse)
            .onWindowFullScreenChange { isFullScreen = $0 }
            .navigationTitle(session.computer.displayName)
            .navigationSubtitle(subtitle(for: session))
            .sessionToolbar(for: session)
            // In full screen the remote screen gets all of it: the title and
            // toolbar come back with the menu bar when the pointer goes to
            // the top, unless they are to stay.
            .sessionToolbarVisibility(always: model.settings.alwaysShowsToolbarInFullScreen)
            .focusedSceneValue(\.activeSession, session)
            .keepsDisplayAwake(session.isConnected && model.settings.keepsDisplayAwake)
            .frame(minWidth: 480, minHeight: 320)
            // Close the session only when the window itself closes, never when
            // switching to another tab in the same window.
            .sessionWindowTabbing(
                opensInTabs: model.settings.opensSessionsInTabs,
                tabToolTip: session.isDemo ? session.computer.displayName : session.computer.displayAddress
            ) {
                model.sessions.close(session)
            }
        } else {
            // A session window restored without its session has nothing to show.
            Color.black
                .onAppear {
                    dismissWindow(id: WindowID.session, value: sessionID)
                }
        }
    }

    private func subtitle(for session: RemoteSession) -> String {
        switch session.phase {
        case .connected:
            let size = session.remoteSize
            guard size.width > 0 else { return session.modeTitle }
            return "\(session.modeTitle) — \(Int(size.width)) × \(Int(size.height))"
        case .connecting, .idle: return String(localized: "Connecting…")
        case .reconnecting: return String(localized: "Reconnecting…")
        case .awaitingCredentials: return String(localized: "Waiting for sign in")
        case .awaitingHostKey(let prompt):
            return prompt.subject == .sshServer
                ? String(localized: "Verifying the SSH server")
                : String(localized: "Verifying the computer")
        case .awaitingSessionChoice: return String(localized: "Choosing a session")
        case .failed: return String(localized: "Not connected")
        case .ended: return ""
        }
    }

    private func close(_ session: RemoteSession) {
        model.sessions.close(session)
        dismissWindow(id: WindowID.session, value: session.id)
    }
}

// MARK: - Focused session

struct ActiveSessionKey: FocusedValueKey {
    typealias Value = RemoteSession
}

extension FocusedValues {
    /// The session in the key window, for menu commands to act on.
    var activeSession: RemoteSession? {
        get { self[ActiveSessionKey.self] }
        set { self[ActiveSessionKey.self] = newValue }
    }
}
#endif

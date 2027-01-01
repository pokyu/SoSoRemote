import OpenScreensCore
#if os(macOS)
import SystemConfiguration
#endif
import Security
import SwiftUI

@MainActor @Observable
final class DeviceAccount {
    static let shared = DeviceAccount()
    struct Login: Codable {
        let server: URL
        let email: String
        let session: DirectorySession
    }
    private(set) var login: Login?
    private(set) var needsServiceChange = false
    private(set) var needsNewIdentity = false
    private var publishedIdentity: UUID?
    @ObservationIgnored private var identityInFlight: UUID?
    private var identityAccessPaused = false

    func retryDeviceAccess() async {
        if identityAccessPaused {
            publishedIdentity = nil
            identityAccessPaused = false
            message = nil
        }
        await refresh(force:true)
    }
    let accountSessions = AccountSessionRegistry()
    private(set) var directory: AccountDirectory?

    @discardableResult
    private func apply(_ snapshot: AccountSnapshot, sessionID: UUID) -> Bool {
        let previous = directory?.devices ?? []
        guard directory?.apply(snapshot, sessionID: sessionID) == true, let directory else { return false }
        if let login, login.server.scheme == "https", !previous.isEmpty {
            let removed = Set(previous.map(\.id)).subtracting(snapshot.devices.map(\.id))
            #if os(macOS)
            if let peer = relayController, removed.contains(peer) { stopRelay() }
            #endif
            if !removed.isEmpty, let client = try? DirectoryClient(endpoint: login.server) {
                Task {
                    for id in removed {
                        try? await client.forgetDeviceTrust(id, session: login.session)
                    }
                }
            }
        }
        for device in snapshot.devices where device.pictureKey != nil {
            AccountPicturePreset.migrate(account: snapshot.accountID, device: device)
        }
        accountSessions.reconcile(directory)
        return true
    }

    private(set) var busy = false {
        didSet {
            #if os(macOS)
            // A stop requested during a heartbeat must withdraw even if that heartbeat was in flight.
            if !busy, let pending = pendingPublication {
                pendingPublication = nil
                Task { [weak self] in
                    guard let self, self.directory?.sessionID == pending else { return }
                    await self.refreshPublication()
                }
            }
            #endif
        }
    }
    private(set) var storageAvailable = true
    var message: String?
    #if os(macOS)
    private let heartbeat = MacPublicationHeartbeat()
    @ObservationIgnored private var pendingPublication: UUID?
    @ObservationIgnored private var sleeping = false
    private var acceptsTickets = false
    private func refreshPublication() async {
        if busy { pendingPublication = directory?.sessionID }
        else { await refresh(force:true) }
    }
    let hostPower = HostWakefulness()
    private(set) var keepOnlineOnPower = true
    // Quit is distinct from explicitly disabling host access. Keep the owner's
    // preference, stop local input now, and give the withdrawal a bounded grace period.
    func endInternetSessions() -> Task<Void,Never>? {
        guard DirectoryClient.internetOnly else { return nil }
        accountSessions.revokeAll()
        heartbeat.stop()
        // Ignore late sync results during termination. Keep the stored opt-in.
        hostAccess = .disabled
        pendingPublication = nil
        guard publishing, let login else { return nil }
        publishing = false
        return Task {
            let client = try? Self.client(login.server)
            _ = try? await client?.snapshot(login.session, heartbeat:false)
        }
    }
    func setKeepOnlineOnPower(_ enabled: Bool) {
        guard DirectoryClient.internetOnly, let login, publishing else { return }
        UserDefaults.standard.set(enabled, forKey:"keepOnlineOnPower." + login.session.deviceID.uuidString)
        keepOnlineOnPower = enabled
        updateHostPower()
    }

    private func updateHostPower() {
        hostPower.update(enabled: DirectoryClient.internetOnly && publishing && keepOnlineOnPower)
    }

    private func wokeUp() async {
        sleeping = false
        guard let id = directory?.sessionID else { return }
        startPresence()
        recheckHostAccess()
        updateHostPower()
        for delay in [0,2,5] {
            if delay > 0 { try? await Task.sleep(for:.seconds(delay)) }
            guard directory?.sessionID == id else { return }
            if sleeping { return }
            if busy { pendingPublication = id; continue }
            await refresh(force:true)
            if !statusUnconfirmed && (!publishing || inbox != nil) { return }
        }
    }

    private static var macName: String? {
        guard DirectoryClient.internetOnly else { return nil }
        return SCDynamicStoreCopyLocalHostName(nil) as String?
    }

    // Presence belongs to the login. Receiving input requires a separate opt-in.
    private func startPresence() {
        heartbeat.start { [weak self] in
            guard let self, self.login != nil, DirectoryClient.internetOnly || self.publishing else { return }
            await self.refresh(force: true)
        }
    }
    @ObservationIgnored private var inbox: Task<Void, Never>?

    private(set) var relayEnabled = false
    private(set) var relayController: UUID? {
        didSet {
            if DirectoryClient.internetOnly { NativeHostIndicator.shared.show(relayController != nil) }
        }
    }
    @ObservationIgnored private var relayTask: Task<Void, Never>?

    func setRelay(_ enabled: Bool) {
        guard let login, let client = try? Self.client(login.server) else { return }
        guard !enabled || (publishing && sharingStatus == .apple && login.server.scheme == "https") else { return }
        relayEnabled = enabled
        stopRelay()
        let restart = inbox != nil
        inbox?.cancel()
        inbox = nil
        if restart { updateInbox(enabled: publishing, client: client, session: login.session) }
    }

    private func stopRelay() {
        relayTask?.cancel()
        relayTask = nil
        relayController = nil
    }

    private func beginRelay(_ grant: DirectoryClient.AcceptedConnection, client: DirectoryClient, session: DirectorySession) {
        recheckHostAccess()
        guard !sleeping, relayEnabled, publishing, relayController == nil, login?.session.deviceID == grant.hostID else { return }
        // End local phone viewing before a remote desktop starts capturing
        // this Mac. Do not depend on SwiftUI updating a hidden library first.
        accountSessions.endPhoneAssistance()
        relayController = grant.controllerID
        relayTask = Task { [weak self] in
            do {
                if DirectoryClient.internetOnly {
                    try await NativeDesktop.host(client, grant: grant, session: session)
                } else {
                    try await client.shareLocalScreen(grant, session: session)
                }
            }
            catch {
                if !Task.isCancelled { self?.message = "远程连接已结束。请检查设备信任、网络与本机权限。" }
            }
            guard !Task.isCancelled, let self else { return }
            self.relayController = nil
            self.relayTask = nil
            // Replace the direct-only poll immediately after a relay closes.
            if self.relayEnabled, self.inbox != nil, self.login?.session.deviceID == session.deviceID {
                self.inbox?.cancel()
                self.inbox = nil
                self.updateInbox(enabled: self.publishing, client: client, session: session)
            }
        }
    }

    private func updateInbox(enabled: Bool, client: DirectoryClient, session: DirectorySession) {
        guard enabled && !sleeping else {
            inbox?.cancel()
            inbox = nil
            return
        }
        guard inbox == nil else { return }
        inbox = Task { [weak self] in
            while !Task.isCancelled, self?.publishing == true, self?.login?.session.deviceID == session.deviceID {
                do {
                    if self?.relayEnabled == true, self?.relayController == nil, self?.identityAccessPaused != true {
                        let grant = try await client.answerNextTicket(session: session) { controller in
                            let verified = try? await client.allowDesktop(controller, session: session)
                            return verified == true && !Task.isCancelled
                        }
                        if let grant, grant.relayID != nil, !Task.isCancelled {
                            self?.beginRelay(grant, client: client, session: session)
                        }
                    } else {
                        _ = try await client.answerNextTicket(session: session)
                    }
                } catch DirectoryClient.Failure.status(401) {
                    if !Task.isCancelled, self?.login?.session.deviceID == session.deviceID {
                        self?.report(DirectoryClient.Failure.status(401))
                    }
                    return
                } catch {
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                }
            }
        }
    }

    private(set) var sharingStatus: LocalSharingCheck?
    // Check once per publication attempt. A periodic TCP probe could interrupt
    // an active desktop or produce recurring connection notifications.
    private(set) var publishing = false {
        didSet {
            updateHostPower()
            if publishing {
                sharingStatus = nil
                startPresence()
            } else {
                inbox?.cancel()
                inbox = nil
                relayEnabled = false
                acceptsTickets = false
                stopRelay()
                if !DirectoryClient.internetOnly { heartbeat.stop() }
                setRestoreDiscovery(false)
            }
        }
    }
    private(set) var restoreDiscovery = false
    func setRestoreDiscovery(_ enabled: Bool) {
        if enabled, publishing, let login {
            let mode: MacDiscoveryPreference = useTailscale ? .tailscale : .lan
            mode.save(server: login.server, session: login.session)
            restoreDiscovery = true
        } else {
            MacDiscoveryPreference.clear()
            restoreDiscovery = false
        }
    }

    private(set) var hostAccess: MacHostAccess = .disabled
    private var authorizedToHost: Bool {
        CGPreflightScreenCaptureAccess() && AXIsProcessTrusted()
    }

    private func applyHostAccess(_ next: MacHostAccess) {
        hostAccess = next
        let enabled = next == .enabled
        if publishing != enabled { publishing = enabled }
        relayEnabled = enabled
    }

    // Called after returning from Privacy & Security, even with a sync in
    // flight. Withdraw locally now and queue the directory update if needed.
    func recheckHostAccess() {
        guard DirectoryClient.internetOnly, login != nil else { return }
        let next = hostAccess.rechecked(authorized:authorizedToHost)
        guard next != hostAccess else { return }
        applyHostAccess(next)
        Task { [weak self] in await self?.refreshPublication() }
    }

    private func resumeDiscovery(_ saved: Login) {
        if DirectoryClient.internetOnly {
            let key = "keepOnlineOnPower." + saved.session.deviceID.uuidString
            keepOnlineOnPower = UserDefaults.standard.object(forKey:key) as? Bool ?? true
            applyHostAccess(.restore(server:saved.server, session:saved.session, authorized:authorizedToHost))
            startPresence()
            Task { [weak self] in await self?.refresh(force: true) }
            return
        }
        guard let mode = MacDiscoveryPreference.load(server: saved.server, session: saved.session) else { return }
        useTailscale = !DirectoryClient.internetOnly && mode == .tailscale
        restoreDiscovery = true
        publishing = true
        Task { [weak self] in
            guard let self, self.publishing, self.login?.session.deviceID == saved.session.deviceID else { return }
            await self.refresh(force: true)
        }
    }

    var useTailscale = false
    private var hostname: String? {
        if DirectoryClient.internetOnly {
            guard publishing, let login else { return nil }
            return login.session.deviceID.uuidString.lowercased() + ".relay.invalid"
        }
        guard publishing, let label = SCDynamicStoreCopyLocalHostName(nil) as String? else { return nil }
        return label + ".local"
    }
    func checkSharing() async {
        guard !busy, let id = directory?.sessionID else { return }
        busy = true
        let result = await LocalSharingCheck.run()
        busy = false
        guard !Task.isCancelled, directory?.sessionID == id else { return }
        sharingStatus = result
        if publishing && !result.allowsDiscovery { await setPublishing(false) }
    }

    func setPublishing(_ enabled: Bool) async {
        if DirectoryClient.internetOnly {
            guard let login else { return }
            if enabled {
                guard authorizedToHost else {
                    message = "请先允许屏幕录制和辅助功能，再启用远控。"
                    recheckHostAccess()
                    return
                }
                MacHostAccess.enable(server:login.server, session:login.session)
            } else {
                MacHostAccess.clear(session:login.session)
            }
            applyHostAccess(enabled ? .enabled : .disabled)
            await refreshPublication()
            return
        }
        guard !busy, login != nil else { return }
        publishing = enabled
        if enabled && !useTailscale && hostname == nil {
            publishing = false
            message = "无法获取本机局域网名称。"
            return
        }
        await refresh(force: true)
    }
    #else
    private var hostname: String? { nil }
    #endif

    struct Destination {
        let publication: DirectoryClient.Publication
        let deviceID: UUID
        let name: String
        var relay = false
        var viewing = false
    }

    func resolve(_ device: AccountDevice, relay: Bool = false) async -> Destination? {
        // Internet lookup is a read. A background heartbeat must not eat a tap.
        let independent = DirectoryClient.internetOnly
        guard independent || !busy, let login, let epoch = directory?.sessionID else { return nil }
        if !independent { busy = true }
        defer { if !independent { busy = false } }
        do {
            let client = try Self.client(login.server)
            let host = try await client.resolve(device.id, session: login.session)
            guard !Task.isCancelled, directory?.sessionID == epoch else { return nil }
            if independent && (statusUnconfirmed || directory?.devices.contains(where: { $0.id == device.id && $0.canHost }) != true) {
                message = "设备状态已变化，请刷新后再连接。"
                return nil
            }
            let relay = relay || DirectoryClient.internetOnly || host.hostname.hasSuffix(".relay.invalid")
            if relay && !DirectoryClient.internetOnly {
                guard host.responds == true, try await client.verifyDevice(device.id, session: login.session)?.trusted == true else {
                    message = "首次连接请在两台 Mac 的对方设备菜单中选择「核对设备身份」并互相信任。"
                    return nil
                }
                guard !Task.isCancelled, self.login?.session.deviceID == login.session.deviceID else { return nil }
            }
            message = nil
            return Destination(publication: host, deviceID: login.session.deviceID, name: device.name, relay: relay)
        } catch {
            guard !Task.isCancelled, self.login?.session.deviceID == login.session.deviceID else { return nil }
            switch error {
            case DirectoryClient.Failure.status(404):
                message = "请唤醒「" + device.name + "」，打开应用并确认已启用远控。"
            case DirectoryClient.Failure.status(403):
                message = "账号无权访问此设备。"
            case DirectoryClient.Failure.status(502), DirectoryClient.Failure.status(503),
                 DirectoryClient.Failure.status(504), URLError.timedOut:
                message = "账号服务暂时未响应，请稍后重试。"
            case URLError.notConnectedToInternet, URLError.networkConnectionLost:
                message = "网络已断开，请检查网络连接。"
            default: report(error)
            }
        }
        return nil
    }

    private(set) var statusUnconfirmed = false
    @ObservationIgnored private var readingSession: UUID?
    private var lastSync: Date?
    private var ephemeralDemo: Bool {
        #if DEBUG && os(macOS)
        StorageLocation.isIsolated && Bundle.main.bundleIdentifier == "dev.pokyu.sosoremote.triomac"
        #else
        false
        #endif
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "SoSoRemote") + ".directory",
         kSecAttrAccount as String: "current"]
    }

    init() {
        #if os(macOS)
        if DirectoryClient.internetOnly {
            _ = NotificationCenter.default.addObserver(forName:NSApplication.didBecomeActiveNotification,
                object:nil, queue:.main) { [weak self] _ in
                MainActor.assumeIsolated { self?.recheckHostAccess() }
            }
            let center = NSWorkspace.shared.notificationCenter
            _ = center.addObserver(forName:NSWorkspace.willSleepNotification,object:nil,queue:.main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.sleeping = true
                    self?.heartbeat.stop()
                    self?.inbox?.cancel()
                    self?.inbox = nil
                    self?.stopRelay()
                }
            }
            for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
                _ = center.addObserver(forName:name,object:nil,queue:.main) { [weak self] _ in
                    Task { @MainActor in await self?.wokeUp() }
                }
            }
            // DeviceAccount owns presence even with the library window closed.
            for notification in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.willSleepNotification] {
                _ = NSWorkspace.shared.notificationCenter.addObserver(forName: notification, object:nil, queue:.main) { _ in
                    Task { await DirectoryClient.clearRelaySessionCache() }
                }
            }
        }
        if MacLANProfile.enabled && MacLANService.shared.host { MacLANService.shared.launch() }
        #endif
        #if DEBUG && targetEnvironment(simulator)
        // Simulator uninstall retains the keychain. Only this disposable test
        // target gets a fresh account on every launch.
        if Bundle.main.bundleIdentifier == "dev.pokyu.sosoremote.mobilelab" {
            SecItemDelete(query as CFDictionary)
            return
        }
        #endif
        guard !ephemeralDemo else { return }
        var request = query
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let code = SecItemCopyMatching(request as CFDictionary, &result)
        guard code != errSecItemNotFound else { return }
        guard code == errSecSuccess, let data = result as? Data,
              let saved = try? JSONDecoder().decode(Login.self, from: data) else {
            storageAvailable = false
            message = "无法读取钥匙串，请解锁设备后重新打开应用。"
            return
        }
        let restored: Login
        if DirectoryClient.internetOnly {
            guard let endpoint = DirectoryClient.restoredInternetEndpoint(saved.server) else {
                needsServiceChange = true
                return
            }
            guard DirectoryClient.canReuseInternetIdentity(saved.server) else {
                needsServiceChange = true
                needsNewIdentity = true
                return
            }
            restored = Login(server:endpoint, email:saved.email, session:saved.session)
        } else { restored = saved }
        login = restored
        directory = AccountDirectory(accountID: restored.session.accountID)
        #if os(macOS)
        if LocalDirectory.shared.manages(restored.server) { LocalDirectory.shared.start() }
        resumeDiscovery(restored)
        #endif
    }

    func forgetPreviousService() {
        guard needsServiceChange, !busy, login == nil else { return }
        clear()
        needsServiceChange = !storageAvailable
    }

    private(set) var failedSignOut: UUID?

    func forgetLocalLogin(_ deviceID: UUID) async {
        guard failedSignOut == deviceID, login?.session.deviceID == deviceID,
              await reserveAccountChange() else { return }
        defer { busy = false }
        guard failedSignOut == deviceID else { return }
        clear()
        if storageAvailable { message = "本机已退出。请在其他已登录设备上检查并移除原设备记录。" }
    }

    private func clear() {
        accountSessions.revokeAll()
        failedSignOut = nil
        let status = ephemeralDemo ? errSecSuccess : SecItemDelete(query as CFDictionary)
        if let login, login.server.scheme == "https", let client = try? DirectoryClient(endpoint: login.server) {
            Task { [weak self] in
                do { try await client.retireRelayIdentity(session: login.session) }
                catch {
                    if self?.login == nil { self?.message = "本机已退出，部分旧设备密钥未能清除。" }
                }
            }
        }
        #if os(macOS)
        if let login { MacHostAccess.clear(session:login.session) }
        hostAccess = .disabled
        if let login {
            UserDefaults.standard.removeObject(forKey:"keepOnlineOnPower." + login.session.deviceID.uuidString)
            UserDefaults.standard.removeObject(forKey:"closedDisplay." + login.session.deviceID.uuidString)
        }
        keepOnlineOnPower = true
        heartbeat.stop()
        publishing = false
        useTailscale = false
        sharingStatus = nil
        #endif
        login = nil
        identityInFlight = nil
        publishedIdentity = nil
        identityAccessPaused = false
        directory = nil
        lastSync = nil
        statusUnconfirmed = false
        storageAvailable = status == errSecSuccess || status == errSecItemNotFound
        message = storageAvailable ? nil : "钥匙串清理失败，请重新打开应用。"
    }

    static func client(_ url: URL) throws -> DirectoryClient {
        #if os(macOS)
        if LocalDirectory.shared.manages(url) {
            return try DirectoryClient(endpoint: url) {
                try await LocalDirectory.shared.requireReady()
            }
        }
        #endif
        return try DirectoryClient(endpoint: url)
    }

    private func report(_ error: Error) {
        switch error {
        #if os(macOS)
        case is LocalDirectory.Failure:
            message = "内置账号服务未就绪，请检查服务状态后重试。"
        #endif
        case DirectoryClient.Failure.status(401):
            if login != nil { clear(); if storageAvailable { message = "登录已失效，请重新登录。" } }
            else { message = "用户名或密码不正确。" }
        case DirectoryClient.Failure.status(403):
            message = login == nil ? "注册未开放或邀请码无效。请使用新的邀请码，已有账号可直接登录。" : "当前账号没有此操作权限。"
        case DirectoryClient.Failure.status(409): message = "用户名已注册，请登录。"
        case DirectoryClient.Failure.status(429): message = "操作频繁，请稍后重试。"
        case DirectoryClient.Failure.status(400): message = "请检查用户名和密码。"
        case DirectoryClient.Failure.invalidEndpoint: message = "请使用 HTTPS 服务地址。"
        default: message = "无法同步设备，请检查账号服务和网络。"
        }
    }

    #if DEBUG && (targetEnvironment(simulator) || os(macOS))
    // Only an isolated demo build consumes this one-shot local fixture.
    func startAccountDemo() async -> Bool {
        #if os(macOS)
        guard Bundle.main.bundleIdentifier == "dev.pokyu.sosoremote.triomac",
              let root = StorageLocation.overrideDirectory else { return false }
        let file = root.appendingPathComponent("demo-login.json")
        let register = false
        #else
        guard let identifier = Bundle.main.bundleIdentifier,
              ["dev.pokyu.sosoremote.accountdemo", "dev.pokyu.sosoremote.trio", "dev.pokyu.sosoremote.desk"].contains(identifier)
        else { return false }
        let file = URL.documentsDirectory.appendingPathComponent("demo-login.json")
        let register = UIDevice.current.userInterfaceIdiom == .phone
        #endif
        guard let data = try? Data(contentsOf: file),
              let fields = try? JSONDecoder().decode([String:String].self, from: data),
              let port = fields["port"].flatMap(UInt16.init), port > 0,
              let secret = fields["secret"], UUID(uuidString: secret) != nil else { return false }
        do { try FileManager.default.removeItem(at: file) } catch { return false }
        if login != nil { clear() }
        await signIn(server: "http://127.0.0.1:" + String(port), email: "demo@example.invalid",
                     password: secret, register: register)
        if let marker = fields["marker"].flatMap(UUID.init(uuidString:)), let session = login?.session {
            let output = file.deletingLastPathComponent().appendingPathComponent(marker.uuidString + ".json")
            Task { @MainActor [weak self] in
                for _ in 0..<300 {
                    guard self?.login?.session.deviceID == session.deviceID else { return }
                    if let devices = self?.directory?.devices, devices.count == 3,
                       let local = devices.first(where: { $0.id == session.deviceID }) {
                        let report = ["account": session.accountID.uuidString,
                                      "local": local.id.uuidString, "platform": local.platform.rawValue,
                                      "devices": devices.map { $0.id.uuidString }.sorted().joined(separator: ",")]
                        try? JSONEncoder().encode(report).write(to: output, options: .atomic)
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
        }
        return true
    }
    #endif

    func signIn(server: String, email: String, password: String, register: Bool, invitation: String? = nil) async {
        guard !busy, login == nil, storageAvailable, !needsServiceChange else { return }
        busy = true
        defer { busy = false }
        do {
            let url = try DirectoryClient.loginEndpoint(server)
            let client = try Self.client(url)
            #if os(macOS)
            if LocalDirectory.shared.manages(url) { LocalDirectory.shared.start() }
            #endif
            #if os(macOS)
            let platform = AccountDevice.Platform.mac
            #else
            let platform: AccountDevice.Platform = UIDevice.current.userInterfaceIdiom == .pad ? .iPad : .iPhone
            #endif
            let installation = try DirectoryClient.installationID(for: url)
            let model = platform == .mac ? "Mac" : platform.rawValue
            let fallback = model + " · " + installation.uuidString.prefix(4)
            #if os(macOS)
            let name = Self.macName ?? fallback
            #else
            let name = fallback
            #endif
            let session = try await client.signIn(email: email, password: password, name: name,
                                                  platform: platform, register: register, installation: installation,
                                                  invitation: invitation)
            let saved = Login(server: url, email: email, session: session)
            var item = query
            #if os(iOS)
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            #endif
            item[kSecValueData as String] = try JSONEncoder().encode(saved)
            guard ephemeralDemo || SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
                try? await client.remove(session.deviceID, session: session)
                message = "无法保存登录凭证，请检查钥匙串权限。"
                return
            }
            login = saved
            #if os(macOS)
            if DirectoryClient.internetOnly { startPresence() }
            if MacLANProfile.enabled { MacLANService.shared.didLogin() }
            #endif
            directory = AccountDirectory(accountID: session.accountID)
            message = nil
            try await sync(saved)
        } catch { report(error) }
    }

    private func sync(_ saved: Login) async throws {
        let client = try Self.client(saved.server)
        var host = hostname
        var machineName: String?
        var issue: String?
        #if os(macOS)
        machineName = Self.macName
        // Send the withdrawal before stopping the task that initiated it.
        guard let attempt = directory?.sessionID else { return }
        defer { if issue != nil && directory?.sessionID == attempt { publishing = false } }
        if DirectoryClient.internetOnly {
            let next = hostAccess.rechecked(authorized:authorizedToHost)
            if next != hostAccess {
                applyHostAccess(next)
                host = hostname
            }
        } else if publishing && sharingStatus == nil {
            let result = await LocalSharingCheck.run()
            try Task.checkCancellation()
            guard directory?.sessionID == attempt else { return }
            sharingStatus = result
        }
        if !DirectoryClient.internetOnly && publishing && sharingStatus?.allowsDiscovery != true {
            host = nil
            issue = "已暂停发现。请确认本机屏幕共享可用后重新开启发现。"
        } else if publishing && useTailscale {
            let devices = try? await TailscaleLocalSource(timeout: .seconds(4)).devices()
            try Task.checkCancellation()
            let dns = devices?.first(where: { $0.isSelf && $0.isOnline })?.dnsName.lowercased()
            if let dns, dns.hasSuffix(".ts.net"), DirectoryClient.validPublicationHost(dns) {
                host = dns
            } else {
                host = nil
                issue = "未找到在线的本机 Tailscale 地址。请检查连接和 MagicDNS 后重新开启发现。"
            }
        }
        #endif
        guard let id = directory?.sessionID else { return }
        let snapshot = try await client.snapshot(saved.session, heartbeat: host != nil, hostname: host, responds: host != nil, machineName: machineName)
        guard directory?.sessionID == id else { return }
        #if os(macOS)
        if publishing != (host != nil), DirectoryClient.internetOnly { return }
        acceptsTickets = publishing && host != nil && snapshot.ticketInbox == true
        // The directory reports ready as soon as the first inbox poll begins.
        // It must already have our public identity when the first viewer calls.
        updateInbox(enabled: acceptsTickets && (!DirectoryClient.internetOnly || publishedIdentity == saved.session.deviceID),
                    client: client, session: saved.session)
        #endif
        apply(snapshot, sessionID: id)
        statusUnconfirmed = false
        lastSync = Date()
        if issue != nil || !DirectoryClient.internetOnly { message = issue }
        if saved.server.scheme == "https", publishedIdentity != saved.session.deviceID,
           identityInFlight != id, !identityAccessPaused {
            identityInFlight = id
            Task { [weak self] in
                defer { if self?.identityInFlight == id { self?.identityInFlight = nil } }
                do {
                    try await client.publishIdentity(session:saved.session)
                    guard let self, self.directory?.sessionID == id else { return }
                    self.publishedIdentity = saved.session.deviceID
                    #if os(macOS)
                    if DirectoryClient.internetOnly, self.publishing, self.acceptsTickets {
                        self.updateInbox(enabled:true,client:client,session:saved.session)
                    }
                    #endif
                } catch is SecretStorageError where DirectoryClient.internetOnly {
                    guard self?.directory?.sessionID == id else { return }
                    // Never let presence heartbeats trigger another password dialog.
                    self?.identityAccessPaused = true
                    self?.message = "钥匙串访问已暂停。解锁后刷新设备可重试。"
                } catch DirectoryClient.Failure.status(409) where DirectoryClient.internetOnly {
                    guard self?.directory?.sessionID == id else { return }
                    self?.identityAccessPaused = true
                    self?.message = "本机身份已变化，请退出账号后重新登录。"
                } catch {
                    // A later heartbeat retries transient failures. Do not display a ready host yet.
                }
            }
        }
    }

    // A visible panel can read more often than we publish presence. Avoid
    // disabling controls or overwriting a newer session during a slow read.
    func watchDevices() async {
        var wait = false
        var retrySeconds = 1
        while !Task.isCancelled {
            let revision = directory?.revision
            let started = ContinuousClock.now
            // After an outage ask for immediate confirmation. A long poll
            // could otherwise hide recovery for another eight seconds.
            await readDevices(wait: wait && !statusUnconfirmed)
            if statusUnconfirmed {
                do { try await Task.sleep(for: .seconds(retrySeconds)) }
                catch { return }
                retrySeconds = min(4, retrySeconds * 2)
                wait = false
                continue
            }
            retrySeconds = 1
            // Re-arm after a change. Pace old servers that ignore Prefer and
            // avoid tight retries when a foreground operation owns the model.
            if wait && revision == directory?.revision {
                do { try await Task.sleep(until: started + .seconds(4), clock: .continuous) }
                catch { return }
            }
            wait = true
        }
    }

    private func readDevices(wait: Bool) async {
        guard !busy, let login, let id = directory?.sessionID, readingSession != id else { return }
        readingSession = id
        defer { if readingSession == id { readingSession = nil } }
        let revision = directory?.revision
        do {
            let client = try Self.client(login.server)
            let snapshot = try await client.changes(login.session, since: revision, wait: wait)
            guard !Task.isCancelled, !busy, directory?.sessionID == id,
                  directory?.revision == revision else { return }
            // HTTP 204 confirms the cached revision without extending any lease.
            if let snapshot { apply(snapshot, sessionID: id) }
            statusUnconfirmed = false
        } catch {
            guard !Task.isCancelled, !busy, directory?.sessionID == id,
                  directory?.revision == revision else { return }
            if case DirectoryClient.Failure.status(401) = error { report(error) }
            else { statusUnconfirmed = true }
        }
    }

    func refresh(force: Bool = false) async {
        #if os(macOS)
        guard !sleeping else { return }
        #endif
        guard let login, !busy, force || Date().timeIntervalSince(lastSync ?? .distantPast) >= 14 else { return }
        busy = true
        defer { busy = false }
        do { try await sync(login) }
        catch {
            if !Task.isCancelled {
                if case DirectoryClient.Failure.status(401) = error {
                    report(error)
                } else {
                    statusUnconfirmed = true
                }
            }
        }
    }

    // User-confirmed mutations must not be silently swallowed by a heartbeat.
    // A queued click belongs to one login only, never to the next account.
    private func reserveAccountChange() async -> Bool {
        guard let epoch = directory?.sessionID else { return false }
        let deadline = ContinuousClock.now + .seconds(16)
        while busy {
            guard directory?.sessionID == epoch, !Task.isCancelled else { return false }
            guard ContinuousClock.now < deadline else {
                message = "同步时间过长，刚才的操作未执行，请稍后重试。"
                return false
            }
            do { try await Task.sleep(for:.milliseconds(60)) } catch { return false }
        }
        guard !Task.isCancelled, directory?.sessionID == epoch else { return false }
        busy = true
        return true
    }

    func rename(_ id: UUID, name: String) async {
        guard let login, let sessionID = directory?.sessionID, await reserveAccountChange() else { return }
        defer { busy = false }
        do {
            let client = try Self.client(login.server)
            let snapshot = try await client.rename(id, name: name, session: login.session)
            guard apply(snapshot, sessionID: sessionID) else {
                message = "设备列表已变更，请刷新。"
                return
            }
            message = nil
        } catch DirectoryClient.Failure.status(404) {
            message = "设备已移除或服务版本过旧，请刷新设备并检查服务版本。"
        } catch { report(error) }
    }

    func changePassword(current: String, replacement: String, local: UUID) async -> String? {
        guard let login, login.session.deviceID == local, let id = directory?.sessionID else {
            return "登录已变化，请重新打开账号面板。"
        }
        guard await reserveAccountChange() else { return "登录已变化或同步超时，请重试。" }
        defer { busy = false }
        do {
            let client = try Self.client(login.server)
            let snapshot = try await client.changePassword(current: current, replacement: replacement, session: login.session)
            guard directory?.sessionID == id else { return "登录已变化，请重新打开账号面板。" }
            accountSessions.revokeAll()
            apply(snapshot, sessionID: id)
            statusUnconfirmed = false
            message = nil
            return nil
        } catch DirectoryClient.Failure.status(403) {
            return "当前密码不正确。"
        } catch DirectoryClient.Failure.status(401) {
            if directory?.sessionID == id { clear() }
            return "登录已失效，请重新登录。"
        } catch DirectoryClient.Failure.status(404) {
            return "请先升级账号服务再修改密码。"
        } catch DirectoryClient.Failure.status(429) {
            return "操作频繁，请稍后重试。"
        } catch {
            return "无法确认修改结果，请检查网络后核对登录状态。"
        }
    }

    func revokeOthers(membership: String, local: UUID) async {
        guard let login, login.session.deviceID == local, let sessionID = directory?.sessionID,
              await reserveAccountChange() else { return }
        defer { busy = false }
        do {
            let client = try Self.client(login.server)
            let updated = try await client.revokeOthers(membership: membership, session: login.session)
            guard apply(updated, sessionID: sessionID) else {
                message = "请刷新设备列表以确认退出结果。"
                return
            }
            accountSessions.revokeAll()
            message = nil
        } catch DirectoryClient.Failure.status(409) {
            message = "设备列表已变化，未退出其他设备。请刷新后重新确认。"
        } catch { report(error) }
    }

    func remove(_ id: UUID) async {
        guard let login, let epoch = directory?.sessionID else { return }
        let signingOut = id == login.session.deviceID
        if signingOut {
            // This is the owner's confirmed local sign-out. End access before
            // waiting for an in-flight heartbeat or a potentially offline API.
            #if os(macOS)
            if DirectoryClient.internetOnly {
                MacHostAccess.clear(session:login.session)
                applyHostAccess(.disabled)
            }
            #endif
            accountSessions.revokeAll()
        }
        guard await reserveAccountChange() else {
            if signingOut && directory?.sessionID == epoch { failedSignOut = id }
            return
        }
        defer { busy = false }
        guard directory?.sessionID == epoch else { return }
        do {
            let client = try Self.client(login.server)
            do { try await client.remove(id, session: login.session) }
            catch DirectoryClient.Failure.status(404) {}
            if signingOut { clear() }
            else {
                accountSessions.revoke(host: id)
                try await sync(login)
            }
        } catch {
            report(error)
            if self.login?.session.deviceID == id { failedSignOut = id }
        }
    }
}

private struct AccountPasswordSheet: View {
    let account: DeviceAccount
    let local: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var replacement = ""
    @State private var confirmation = ""
    @State private var saving = false
    @State private var error: String?
    @State private var changed = false

    var body: some View {
        NavigationStack {
            Form {
                if changed {
                    Label("密码已修改，其他设备已退出。本机保持登录。", systemImage: "checkmark.circle")
                } else {
                    Section {
                        SecureField("当前密码", text: $current)
                        SecureField("新密码", text: $replacement)
                        SecureField("确认新密码", text: $confirmation)
                    } footer: {
                        Text("新密码不能为空。修改后仅保留本机登录，其他设备需使用新密码重新登录。")
                    }
                    if !confirmation.isEmpty && confirmation != replacement {
                        Text("两次输入的新密码不一致。").foregroundStyle(.red)
                    } else if !replacement.isEmpty && replacement == current {
                        Text("新密码不能与当前密码相同。").foregroundStyle(.red)
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                    Button("修改密码并退出其他设备", role: .destructive) {
                        saving = true
                        Task {
                            error = await account.changePassword(current: current, replacement: replacement, local: local)
                            current = ""
                            replacement = ""
                            confirmation = ""
                            saving = false
                            changed = error == nil
                        }
                    }
                    .disabled(account.busy || current.isEmpty || replacement == current ||
                              !(1...256).contains(replacement.utf16.count) || confirmation != replacement)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("修改密码")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(changed ? "返回账号" : "取消") { dismiss() }
                }
            }
            .disabled(saving)
            .interactiveDismissDisabled(saving)
        }
        #if os(macOS)
        .frame(width: 420, height: 360)
        #endif
    }
}

extension AccountDevice.RelayStatus {
    var label: String {
        switch self {
        case .ready: "中继可用"
        case .busy: "中继占用中"
        case .off: "中继未开启"
        case .unsupported: "服务未启用中继"
        }
    }
}

extension AccountDevice.Network {
    var label: String { self == .lan ? "局域网" : "Tailscale" }
    var advice: String {
        switch self {
        case .lan: "请确认两端在同一局域网，已允许本地网络访问，并检查 Mac 是否已唤醒并开启屏幕共享。"
        case .tailscale: "请确认两端已连接同一个 Tailscale 网络，MagicDNS 可用，且 Mac 已唤醒并开启屏幕共享。"
        }
    }
}

/// Each visible entry point owns its lookup. Leaving it cancels the request
/// and prevents a late response from opening a desktop in another context.
@MainActor @Observable
final class AccountLookup {
    private(set) var device: AccountDevice?
    private(set) var failure: String?
    private(set) var relay = false
    private(set) var viewing = false
    @ObservationIgnored private var task: Task<Void, Never>?

    func cancel() {
        task?.cancel()
        task = nil
        device = nil
        failure = nil
    }

    func start(_ target: AccountDevice, account: DeviceAccount, relay: Bool = false,
               viewing: Bool = false, open: @escaping (DeviceAccount.Destination?) -> Void) {
        guard DirectoryClient.internetOnly || !account.busy, let session = account.directory?.sessionID else { return }
        cancel()
        device = target
        self.relay = relay
        self.viewing = viewing
        task = Task { @MainActor in
            guard !Task.isCancelled, account.directory?.sessionID == session else { return }
            let result = await account.resolve(target, relay: relay)
            guard !Task.isCancelled else { return }
            task = nil
            guard account.directory?.sessionID == session else {
                device = nil
                if account.login == nil { open(nil) }
                return
            }
            if var result {
                device = nil
                result.viewing = viewing
                open(result)
            } else {
                failure = account.message ?? "设备状态已变化，请重试。"
                account.message = nil
            }
        }
    }
}

struct AccountLookupBanner: View {
    let lookup: AccountLookup
    let account: DeviceAccount
    let open: (DeviceAccount.Destination?) -> Void

    var body: some View {
        if let device = lookup.device {
            HStack(spacing: 12) {
                if lookup.failure == nil { ProgressView().controlSize(.small) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name).font(.headline).lineLimit(1)
                    Text(lookup.failure ?? "正在确认设备状态…")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if lookup.failure != nil {
                    Button("重试") { lookup.start(device, account: account, relay: lookup.relay, viewing: lookup.viewing, open: open) }
                        .disabled(account.busy && !DirectoryClient.internetOnly)
                        .accessibilityIdentifier("account.retryLookup")
                }
                Button(lookup.failure == nil ? "取消" : "关闭") { lookup.cancel() }
                    .accessibilityIdentifier("account.cancelLookup")
            }
            .buttonStyle(.bordered)
            .padding(12)
            .background(.regularMaterial)
        }
    }
}

struct AccountPanel: View {
    @State private var lookup = AccountLookup()
    @State private var verifying: AccountDevice?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    let account: DeviceAccount
    // A management-only sheet never opens a session behind the sheet.
    let connect: ((DeviceAccount.Destination) -> Void)?
    @State private var email = ""
    @State private var password = ""
    private var lanEdition: Bool {
        #if os(macOS)
        MacLANProfile.enabled
        #else
        false
        #endif
    }
    private static let defaultServer: String = {
        #if os(macOS)
        if MacLANProfile.enabled { return "" }
        #endif
        if let value = Bundle.main.object(forInfoDictionaryKey: "SoSoRemoteDirectoryURL") as? String,
           let url = URL(string: value), url.scheme == "https",
           (try? DirectoryClient(endpoint: url)) != nil { return value }
        #if os(macOS) || targetEnvironment(simulator)
        return "http://127.0.0.1:8787"
        #else
        return ""
        #endif
    }()
    @State private var editingServer = false
    @State private var server = AccountPanel.defaultServer
    @State private var register = false
    @State private var invitation = ""
    #if os(iOS)
    @AppStorage("SoSoRemote.accountDirectTouch") private var directTouch = true
    #endif
    @State private var editingDevice: AccountDevice?
    @State private var removal: AccountDevice?
    private struct OtherDevices {
        let membership: String
        let local: UUID
        let count: Int
    }
    @State private var otherDevices: OtherDevices?
    @State private var confirmForget = false
    @State private var confirmSignOut = false
    @State private var editingPassword = false
    #if os(iOS)
    @State private var showDevices = true
    #else
    @State private var showDevices = !DirectoryClient.internetOnly
    #endif

    var body: some View {
        NavigationStack {
            Form {
                #if os(macOS)
                if lanEdition {
                    let lan = MacLANService.shared
                    MacLANSetup(signedIn: account.login != nil)
                        .onChange(of: lan.address, initial: true) {
                            server = lan.address
                            password = ""
                        }
                        .onChange(of: lan.invitation, initial: true) { register = lan.invitation != nil }
                }
                let local = LocalDirectory.shared
                let endpoint = account.login?.server ?? URL(string: server)
                if local.running || endpoint.map({ local.manages($0) }) == true {
                    Section {
                        let service = LocalDirectory.shared
                        HStack {
                            Label(service.status, systemImage: "server.rack")
                            Spacer()
                            Button(service.running ? "停止服务" : "启动本地服务") {
                                if service.running { service.stop() } else { service.start() }
                            }
                        }
                    } footer: {
                        Text("使用本机地址登录或恢复登录时自动启动。仅限本机和模拟器测试，停止服务会中断账号连接。")
                    }
                }
                #endif
                if let login = account.login {
                    Section {
                        HStack {
                            Label(login.email, systemImage: "person.crop.circle").lineLimit(1)
                            Spacer()
                            Button("修改密码") { editingPassword = true }.buttonStyle(.borderless)
                        }
                        .sheet(isPresented: $editingPassword) {
                            AccountPasswordSheet(account: account, local: login.session.deviceID)
                        }
                        if !DirectoryClient.internetOnly { Text(login.server.absoluteString).foregroundStyle(.secondary) }
                        if account.statusUnconfirmed {
                            Label("设备状态待确认，正在自动重试", systemImage: "wifi.exclamationmark")
                                .font(.callout).foregroundStyle(.secondary)
                                .accessibilityIdentifier("account.recovering")
                        }
                    }
                    #if os(macOS)
                    if DirectoryClient.internetOnly {
                        NativeAccess(account: account)
                    } else {
                        Section {
                            SharingReadinessView(account: account)
                            Picker("连接网络", selection: Bindable(account).useTailscale) {
                                Text("局域网").tag(false)
                                Text("Tailscale 私有网络").tag(true)
                            }
                            .disabled(account.publishing)
                            Toggle("允许同账号设备发现这台 Mac", isOn: Binding(
                                get: { account.publishing },
                                set: { enabled in Task { await account.setPublishing(enabled) } }
                            ))
                            if !lanEdition && login.server.scheme == "https" {
                                let unavailable = account.directory?.devices.first { $0.id == login.session.deviceID }?.relayStatus == .unsupported
                                Toggle("允许已信任设备通过加密中继连接", isOn: Binding(
                                    get: { account.relayEnabled }, set: { account.setRelay($0) }
                                ))
                                .disabled(!account.publishing || account.sharingStatus != .apple || unavailable)
                                if unavailable { Text("当前账号服务未启用中继。").font(.caption).foregroundStyle(.secondary) }
                                Text("仅限系统屏幕共享，仍需 Mac 登录验证。关闭开关立即断开中继，重启应用后默认关闭。")
                                    .font(.caption).foregroundStyle(.secondary)
                                if let peer = account.relayController {
                                    Label("中继连接中 · " + (account.directory?.devices.first { $0.id == peer }?.name ?? "已信任设备"),
                                          systemImage: "lock.shield.fill")
                                }
                            }
                            Toggle("下次打开应用时恢复发现", isOn: Binding(
                                get: { account.restoreDiscovery },
                                set: { account.setRestoreDiscovery($0) }
                            ))
                            .disabled(!account.publishing)
                        } footer: {
                            Text(account.useTailscale
                                ? "请开启屏幕共享，确保两端已加入同一 Tailscale 网络。开启发现后向账号服务提供本机 MagicDNS 名称。"
                                : "请先在系统设置中开启屏幕共享。打开后会向账号服务提供本机 .local 地址。")
                            Text("关闭窗口后仍可发现这台 Mac。退出应用后停止续期。恢复发现仅对当前登录和所选网络方式生效，关闭发现会取消恢复。")
                        }
                    }
                    #endif
                    #if os(iOS)
                    if !DirectoryClient.internetOnly {
                        Section {
                            Toggle("直接点按远程画面", isOn: $directTouch)
                        } footer: {
                            Text("关闭后使用触控板模式。下次从账号连接时生效。")
                        }
                    }
                    #endif
                    Section {
                        if DirectoryClient.internetOnly && connect != nil {
                            Button { showDevices.toggle() } label: {
                                Label("管理登录设备",systemImage:showDevices ? "chevron.down" : "chevron.right")
                            }.buttonStyle(.borderless)
                        }
                        if showDevices {
                            TimelineView(.periodic(from: .now, by: 5)) { time in
                                VStack(spacing: 16) {
                                    ForEach(account.directory?.devices ?? []) { device in
                                        let online = account.directory?.isOnline(device, at: time.date) == true
                                        HStack {
                                            Image(systemName: device.platform == .mac ? "desktopcomputer" :
                                                  device.isAndroid ? "rectangle.portrait" : device.platform == .iPad ? "ipad" : "iphone")
                                                .frame(width: 28)
                                            VStack(alignment: .leading) {
                                                Text(device.name).font(.headline).lineLimit(2).truncationMode(.middle)
                                                Text((account.statusUnconfirmed ? "状态待确认" : (online ? "在线" : "离线")) + " · " + device.platformName + " · " + device.displayCode)
                                                    .foregroundStyle(.secondary).font(.caption)
                                                    .monospacedDigit()
                                                if DirectoryClient.internetOnly, online, !account.statusUnconfirmed, device.id != login.session.deviceID,
                                                   let directory = account.directory {
                                                    Text(directory.internetState(device, local: login.session.deviceID, at: time.date, confirmed: true).title)
                                                        .foregroundStyle(.secondary).font(.caption2)
                                                } else if !DirectoryClient.internetOnly && online && !account.statusUnconfirmed {
                                                    Text(device.platform == .mac
                                                         ? (device.canHost ? "已开启发现" : "未开启发现")
                                                         : "仅控制端")
                                                        .foregroundStyle(.secondary).font(.caption2)
                                                }
                                                if !DirectoryClient.internetOnly && online && !account.statusUnconfirmed, let network = device.network {
                                                    Label(network.label, systemImage: network == .lan ? "network" : "lock.shield")
                                                        .font(.caption2).foregroundStyle(.secondary)
                                                }
                                                if !DirectoryClient.internetOnly, online, device.canHost, !account.statusUnconfirmed, login.server.scheme == "https",
                                                   let status = device.relayStatus {
                                                    Label(status.label, systemImage: status == .ready ? "lock.shield.fill" : "lock.shield")
                                                        .font(.caption2).foregroundStyle(status == .ready ? Color.accentColor : Color.secondary)
                                                }
                                                if !account.statusUnconfirmed, !online, let seen = device.lastSeenAt {
                                                    Text("最后在线 " + seen.formatted(date: .abbreviated, time: .shortened))
                                                        .foregroundStyle(.secondary).font(.caption2)
                                                }
                                            }
                                            Spacer()
                                            if device.id == login.session.deviceID { Text("本机") }
                                            else {
                                                if let connect, !account.statusUnconfirmed && device.canHost && account.directory?.isOnline(device, at: time.date) == true
                                                    && (!DirectoryClient.internetOnly || (device.platform == .mac && device.relayStatus == .ready)) {
                                                    Button(DirectoryClient.internetOnly ? "远程控制" : "连接") {
                                                        lookup.start(device, account: account) { target in
                                                            if let target { connect(target) }
                                                        }
                                                    }
                                                    .buttonStyle(.borderedProminent)
                                                }
                                            }
                                            Menu {
                                                if !DirectoryClient.internetOnly, device.platform == .mac, device.id != login.session.deviceID {
                                                    AccountPictureMenu(accountID: login.session.accountID, device: device)
                                                }
                                                Button("重命名", systemImage: "pencil") {
                                                    editingDevice = device
                                                }
                                                if device.id != login.session.deviceID {
                                                    if login.server.scheme == "https", device.relayStatus != .unsupported {
                                                        if let connect, !DirectoryClient.internetOnly, device.platform == .mac, device.canHost, online, !account.statusUnconfirmed,
                                                           device.relayStatus == .ready || device.relayHint == nil {
                                                            Button("通过加密中继连接", systemImage: "lock.desktopcomputer") {
                                                                lookup.start(device, account: account, relay: true) { target in
                                                                    if let target { connect(target) }
                                                                }
                                                            }
                                                        }
                                                        if !DirectoryClient.internetOnly || device.platform == .mac || connect != nil {
                                                            Button(DirectoryClient.internetOnly ? "管理信任" : "核对设备身份", systemImage: "checkmark.shield") { verifying = device }
                                                        }
                                                    }
                                                    Button("移除", systemImage: "trash", role: .destructive) { removal = device }
                                                }
                                            } label: {
                                                Image(systemName: "ellipsis.circle").accessibilityLabel("管理 " + device.name)
                                            }
                                        }
                                    }
                                }
                            }
                            Button("刷新设备") { Task { await account.refresh(force: true) } }
                        }
                    } header: {
                        if !DirectoryClient.internetOnly { Text("我的设备") }
                        else if connect == nil { Text("已登录设备") }
                    }
                    if let directory = account.directory, let membership = directory.membership,
                       directory.devices.count > 1 {
                        Button("退出其他设备", role: .destructive) {
                            otherDevices = OtherDevices(membership: membership, local: login.session.deviceID,
                                                        count: directory.devices.count - 1)
                        }
                        .confirmationDialog("仅保留本机登录？", isPresented: Binding(
                            get: { otherDevices != nil }, set: { if !$0 { otherDevices = nil } }
                        ), titleVisibility: .visible, presenting: otherDevices) { selection in
                            Button("确认退出其他设备", role: .destructive) {
                                Task { await account.revokeOthers(membership: selection.membership, local: selection.local) }
                            }
                        } message: { selection in
                            Text("其他 \(selection.count) 台设备将退出账号，相关远控会话会断开。")
                        }
                    }
                    Button("退出登录并移除本机", role: .destructive) {
                        if DirectoryClient.internetOnly { confirmSignOut = true }
                        else { Task { await account.remove(login.session.deviceID) } }
                    }
                    .confirmationDialog("退出并从账号移除本机？", isPresented: $confirmSignOut, titleVisibility: .visible) {
                        Button("退出登录", role: .destructive) { Task { await account.remove(login.session.deviceID) } }
                    } message: {
                        Text("本机的远控连接将结束。下次使用时请重新登录。")
                    }
                    if account.failedSignOut == login.session.deviceID {
                        Button("仅在本机退出", role: .destructive) { confirmForget = true }
                            .confirmationDialog("仅清除本机登录？", isPresented: $confirmForget,
                                                titleVisibility: .visible) {
                                Button("清除本机登录", role: .destructive) {
                                    Task { await account.forgetLocalLogin(login.session.deviceID) }
                                }
                            } message: {
                                Text("无法确认服务端已移除此设备。清除本机登录后，请在其他已登录设备上移除原设备记录。")
                            }
                    }
                } else if !lanEdition || !server.isEmpty {
                    Section {
                        TextField("用户名", text: $email)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                        SecureField("密码", text: $password)
                        if DirectoryClient.internetOnly {
                            Label("remote.sosobase.com",systemImage:"lock.fill").foregroundStyle(.secondary)
                        } else if lanEdition {
                            Text(server).foregroundStyle(.secondary)
                        } else if Self.defaultServer.hasPrefix("https://") && !editingServer && server == Self.defaultServer {
                            HStack {
                                Label(String(server.dropFirst(8)), systemImage: "network")
                                    .font(.callout)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer()
                                Button("更改") { editingServer = true }.disabled(DirectoryClient.internetOnly)
                                    .accessibilityIdentifier("account.editServer")
                            }
                            .buttonStyle(.borderless)
                        } else {
                            TextField("账号服务地址", text: $server)
                                .autocorrectionDisabled()
                                #if os(iOS)
                                .keyboardType(.URL).textInputAutocapitalization(.never)
                                #endif
                            if Self.defaultServer.hasPrefix("https://") {
                                Button("恢复预设地址") {
                                    server = Self.defaultServer
                                    editingServer = false
                                }
                                .accessibilityIdentifier("account.usePreset")
                            }
                        }
                        #if os(macOS)
                        if !DirectoryClient.internetOnly && local.available && server != "http://127.0.0.1:8787" {
                            Button("使用本机服务") { server = "http://127.0.0.1:8787" }
                                .accessibilityIdentifier("account.useLocal")
                                .buttonStyle(.bordered)
                        }
                        #elseif targetEnvironment(simulator)
                        if Self.defaultServer.hasPrefix("https://") && server != "http://127.0.0.1:8787" {
                            Button("使用 Mac 本机服务") {
                                server = "http://127.0.0.1:8787"
                                editingServer = false
                            }
                            .accessibilityIdentifier("account.useLocal")
                        }
                        #endif
                        if !lanEdition && register && server.lowercased().hasPrefix("https://") {
                            SecureField("注册邀请码（按服务要求填写）", text: $invitation)
                                .autocorrectionDisabled()
                                #if os(iOS)
                                .textInputAutocapitalization(.never)
                                #endif
                        }
                        if !DirectoryClient.internetOnly { DirectoryProbe(server: server).id(server) }
                    } footer: {
                        #if os(iOS) && !targetEnvironment(simulator)
                        Text("请核对与 Mac 相同的可信 HTTPS 账号服务地址。127.0.0.1 只指向本机。测试期间请勿使用常用密码。")
                        #else
                        Text("使用同一账号管理设备。当前仅开放测试服务，请勿使用常用密码。")
                        #endif
                    }
                    Text("登录后自动将本机加入账号，可在设备列表中改名。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button(register ? "注册账号" : "登录") {
                        var code = invitation.trimmingCharacters(in: .whitespacesAndNewlines)
                        #if os(macOS)
                        if lanEdition { code = MacLANService.shared.invitation ?? "" }
                        #endif
                        invitation = ""
                        let secret = password
                        password = ""
                        Task { await account.signIn(server: server, email: email, password: secret,
                                                     register: register, invitation: code.isEmpty ? nil : code) }
                    }
                    .disabled(server.isEmpty || email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty || password.utf16.count > 256 || !account.storageAvailable)
                    Group {
                        if !lanEdition {
                            Button(register ? "已有账号，去登录" : "创建账号") { invitation = ""; register.toggle() }
                        }
                    }
                    .onChange(of: server) {
                        invitation = ""
                        password = ""
                        account.message = nil
                    }
                }
                if let message = account.message { Text(message).foregroundStyle(.red) }
            }
            .formStyle(.grouped)
            .disabled(account.busy && !DirectoryClient.internetOnly)
            .safeAreaInset(edge: .top) {
                if let connect {
                    AccountLookupBanner(lookup: lookup, account: account) { target in
                        if let target { connect(target) }
                    }
                }
            }
            .onDisappear { lookup.cancel() }
            .onChange(of: phase) { if phase == .background { lookup.cancel() } }
            .onChange(of: account.directory?.sessionID) {
                lookup.cancel()
                verifying = nil
                removal = nil
                otherDevices = nil
                editingDevice = nil
                confirmSignOut = false
                confirmForget = false
                editingPassword = false
            }
            .navigationTitle("账号与设备")
            .task(id: phase == .active ? account.directory?.sessionID : nil) {
                guard !DirectoryClient.internetOnly, phase == .active, account.login != nil else { return }
                await account.watchDevices()
            }
            .toolbar {
                if !DirectoryClient.internetOnly || account.login != nil { ToolbarItem(placement: .confirmationAction) { Button("完成") { lookup.cancel(); dismiss() } } }
            }
            .sheet(item: $verifying) { device in
                if let login = account.login {
                    DeviceTrustSheet(account: account, login: login, device: device)
                }
            }
            .sheet(item: $editingDevice) { device in
                RenameAccountDevice(account: account, device: device)
            }
            // Avoid stacking a second anchored popover over the device menu on iPad.
            .alert("从账号移除此设备？", isPresented: Binding(
                get: { removal != nil }, set: { if !$0 { removal = nil } }
            ), presenting: removal) { device in
                Button("取消", role: .cancel) {}
                Button("移除 " + device.name, role: .destructive) { Task { await account.remove(device.id) } }
            } message: { device in
                Text("设备编号 " + device.displayCode + "。该设备的远控连接将结束，再次使用需重新登录。")
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 480)
        #endif
    }
}

#if os(macOS)
private struct SharingReadinessView: View {
    @Environment(\.scenePhase) private var phase
    let account: DeviceAccount
    @State private var checking = false
    @State private var checkID = 0
    @State private var returningFromSettings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button(checking ? "检查中…" : "检查本机屏幕共享") { checkID += 1 }
                    .disabled(checking)
                Spacer()
                Button("打开共享设置") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Sharing-Settings.extension") {
                        returningFromSettings = NSWorkspace.shared.open(url)
                    }
                }
            }
            if !checking, let result = account.sharingStatus {
                switch result {
                case .apple:
                    Label("本机屏幕共享已响应，请确认允许访问的用户。", systemImage: "checkmark.circle")
                case .vnc:
                    Label("检测到 VNC 服务，请确认登录方式和权限。", systemImage: "info.circle")
                case .unexpected:
                    Label("本机 5900 端口返回了无法识别的响应。", systemImage: "exclamationmark.triangle")
                case .unavailable:
                    Label("未收到响应。请在系统设置中开启屏幕共享后重试。", systemImage: "exclamationmark.triangle")
                }
            }
        }
        .task(id: checkID) {
            guard checkID > 0 else { return }
            checking = true
            await account.checkSharing()
            checking = false
        }
        .onChange(of: phase) { _, newValue in
            if newValue == .active && returningFromSettings {
                returningFromSettings = false
                checkID += 1
            }
        }
    }
}
#endif

struct RenameAccountDevice: View {
    @Environment(\.dismiss) private var dismiss
    let account: DeviceAccount
    let device: AccountDevice
    @State private var name: String
    @FocusState private var focused: Bool

    init(account: DeviceAccount, device: AccountDevice) {
        self.account = account
        self.device = device
        _name = State(initialValue: device.name)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("设备名称", text: $name)
                        .accessibilityIdentifier("account.rename")
                        .autocorrectionDisabled()
                        .focused($focused)
                } footer: {
                    Text("同一账号的所有设备都会看到新名称。")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("重命名设备")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task { await account.rename(device.id, name: value) }
                        dismiss()
                    }
                    .disabled(account.busy || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || name.utf16.count > 80 || name == device.name)
                }
            }
            .onAppear { focused = true }
        }
        #if os(macOS)
        .frame(width: 400, height: 200)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }
}

struct AccountPictureMenu: View {
    let accountID: UUID
    let device: AccountDevice

    var body: some View {
        Menu("下次连接画质", systemImage: "display") {
            Picker("下次连接画质", selection: Binding(
                get: { AccountPicturePreset.load(account: accountID, device: device) },
                set: { $0.save(account: accountID, device: device) }
            )) {
                Text("跟随全局设置").tag(AccountPicturePreset.inherit)
                Text("流畅 · 目标 60 fps").tag(AccountPicturePreset.smooth)
                Text("省流量 · 目标 30 fps").tag(AccountPicturePreset.economical)
                Text("无损 · 适合局域网").tag(AccountPicturePreset.lossless)
            }
            .pickerStyle(.inline)
        }
    }
}

private struct DirectoryProbe: View {
    let server: String
    @State private var checking = false
    @State private var response: String?
    @State private var capabilities: String?
    @State private var success = false

    var body: some View {
        Button {
            response = nil
            capabilities = nil
            checking = true
        } label: {
            HStack {
                Label("检查账号服务", systemImage: "network")
                if checking { ProgressView().controlSize(.small) }
            }
        }
        .disabled(server.isEmpty || checking)
        .task(id: checking) {
            guard checking else { return }
            defer { checking = false }
            success = false
            do {
                let endpoint = try DirectoryClient.loginEndpoint(server)
                let status = try await DirectoryClient(endpoint: endpoint).checkService()
                var details: [String] = []
                switch status.registration {
                case "invite": details.append("注册需要邀请码")
                case "closed": details.append("暂停注册，已有账号可登录")
                case "open": details.append("开放注册")
                default: break
                }
                if let relay = status.relay {
                    details.append(relay ? "服务端已开启中继" : "服务端未开启中继")
                }
                capabilities = details.isEmpty ? nil : details.joined(separator: " · ")
                success = true
                response = "账号服务可用"
            } catch DirectoryClient.Failure.invalidEndpoint {
                response = "请填写有效的 HTTPS 服务地址。"
            } catch DirectoryClient.Failure.status(401), DirectoryClient.Failure.status(404) {
                response = "请核对地址。旧版服务可能不支持检查，仍可尝试登录。"
            } catch let error as URLError {
                switch error.code {
                case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate,
                     .serverCertificateNotYetValid, .secureConnectionFailed:
                    response = "无法建立可信连接，请核对域名和服务证书。"
                case .cannotFindHost, .dnsLookupFailed:
                    response = "无法解析服务域名，请检查地址或网络。"
                case .timedOut, .cannotConnectToHost, .notConnectedToInternet, .networkConnectionLost:
                    response = "无法连接，请检查网络、端口和服务是否已启动。"
                default: response = "无法确认账号服务，请核对地址和版本。"
                }
            } catch {
                response = "无法确认账号服务，请核对地址和版本。"
            }
        }
        if let response {
            Text(response).font(.footnote).foregroundStyle(success ? Color.green : Color.orange)
            if let capabilities {
                Text(capabilities).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

struct DeviceTrustSheet: View {
    let account: DeviceAccount
    let login: DeviceAccount.Login
    let device: AccountDevice
    @Environment(\.dismiss) private var dismiss
    @State private var check: DeviceVerification?
    @State private var message: String?
    @State private var busy = false
    @State private var action = Action.load
    @State private var revision = 0
    @State private var confirmingRemoval = false
    private enum Action { case load, approve, forget }

    private func run(_ next: Action) {
        action = next
        revision += 1
    }

    private var current: Bool {
        account.login?.session.deviceID == login.session.deviceID &&
        account.directory?.devices.contains(where: { $0.id == device.id }) == true
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Image(systemName: check?.trusted == true ? "checkmark.shield.fill" : "lock.shield")
                    .font(.system(size: 42)).foregroundStyle(Color.accentColor)
                Text(device.name).font(.title2.bold()).lineLimit(2)
                if busy {
                    ProgressView("正在核对设备身份")
                } else if let check {
                    Text(check.trusted ? "本机已信任此设备" : (DirectoryClient.internetOnly ? "同账号设备首次连接时自动验证。若已取消信任，可在此恢复。" : "请在另一台设备上打开本机的「核对设备身份」，逐组比较下方号码。"))
                        .foregroundStyle(.secondary)
                    Text(check.code).font(.system(.title3, design: .monospaced).bold())
                        .lineLimit(1).minimumScaleFactor(0.65).padding(14)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                    if check.trusted {
                        Button("取消本机信任", role: .destructive) { confirmingRemoval = true }
                    } else {
                        Button("号码完全一致，信任此设备") { run(.approve) }
                            .buttonStyle(.borderedProminent)
                        Text(DirectoryClient.internetOnly ? "号码用于可选的人工核对。取消信任后将阻止自动连接。" : "请在两台设备上分别确认。号码不同请关闭窗口。信任不会开启屏幕共享。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else if let message {
                    Text(message).foregroundStyle(.secondary)
                    Button("重新核对") { run(.load) }.buttonStyle(.bordered)
                }
            }
            .padding(24).multilineTextAlignment(.center)
            .navigationTitle("核对设备身份")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .confirmationDialog("取消信任后，下次中继连接前需要重新核对。", isPresented: $confirmingRemoval,
                                titleVisibility: .visible) {
                Button("取消本机信任", role: .destructive) { run(.forget) }
            }
        }
        #if os(macOS)
        .frame(width: 430, height: 390)
        #endif
        .onChange(of: current) { if !current { dismiss() } }
        .task(id: revision) {
            guard current else { dismiss(); return }
            busy = true
            defer { busy = false }
            let previous = check
            check = nil
            do {
                let client = try DeviceAccount.client(login.server)
                if action == .forget {
                    try await client.blockDesktop(device.id, session: login.session)
                    account.accountSessions.revoke(host: device.id)
                    #if os(macOS)
                    if account.relayController == device.id { await account.setPublishing(false) }
                    #endif
                    dismiss()
                    return
                }
                if action == .approve, let previous {
                    try await client.trustDevice(previous, session: login.session)
                }
                check = try await client.verifyDevice(device.id, session: login.session)
                message = "对方尚未发布身份。请在另一台设备打开最新版应用并登录同一账号。"
            } catch DirectoryClient.Failure.status(404) {
                message = "服务未开启中继，或设备已从账号移除。"
            } catch DirectoryClient.Failure.status(409) {
                message = "本机身份已变更。请退出账号后重新登录，再核对身份。"
            } catch {
                message = "暂时无法确认身份。请检查网络和设备登录状态。若身份已变更，请先移除旧设备再重新登录。"
            }
        }
    }
}

#if os(macOS)
import AppKit
import CryptoKit
import UniformTypeIdentifiers

@MainActor @Observable
private final class MacLANService {
    static let shared = MacLANService()
    private(set) var profile = MacLANProfile.current
    private(set) var running = false
    private(set) var starting = false
    private(set) var invitation: String?
    private(set) var host = UserDefaults.standard.bool(forKey: "lan.host")
    var issue: String?
    @ObservationIgnored private var child: Process?
    @ObservationIgnored private var buffer = Data()
    private struct Reply: Decodable {
        let profile: MacLANProfile?
        let invitation: String?
        let error: String?
    }

    var address: String { profile?.address ?? "" }
    static func fingerprint(_ value: MacLANProfile) -> String {
        SHA256.hash(data: value.certificate).prefix(8).map { String(format: "%02X", $0) }.joined()
    }
    private func save(_ value: MacLANProfile) throws {
        let data = try JSONEncoder().encode(value)
        _ = try MacLANProfile.validated(data)
        try FileManager.default.createDirectory(at: MacLANProfile.root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: MacLANProfile.file, options: .atomic)
        profile = value
    }

    func launch() {
        guard MacLANProfile.enabled, child == nil else { return }
        issue = nil
        let task = Process()
        let pipe = Pipe()
        let root = MacLANProfile.root.appendingPathComponent("Private")
        task.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/node")
        task.arguments = [Bundle.main.resourceURL!.appendingPathComponent("LAN/lan.mjs").path, root.path]
        task.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = pipe
        buffer.removeAll()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            Task { @MainActor [weak self] in
                guard let self, self.child === task else { return }
                self.buffer.append(data)
                guard let reply = try? JSONDecoder().decode(Reply.self, from: self.buffer) else { return }
                self.buffer.removeAll()
                guard let profile = reply.profile else {
                    self.issue = Self.failure(reply.error)
                    return
                }
                do {
                    try self.save(profile)
                    self.host = true
                    UserDefaults.standard.set(true, forKey: "lan.host")
                    self.invitation = reply.invitation
                    self.running = true
                    self.starting = false
                } catch {
                    self.issue = "无法保存本机配置，请检查磁盘权限。"
                    task.terminate()
                }
            }
        }
        task.terminationHandler = { [weak self] process in
            pipe.fileHandleForReading.readabilityHandler = nil
            Task { @MainActor in
                guard let self, self.child === process else { return }
                self.child = nil
                self.invitation = nil
                self.running = false
                self.starting = false
                if process.terminationReason == .exit && process.terminationStatus != 0 && self.issue == nil {
                    self.issue = Self.failure(nil)
                }
            }
        }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try task.run()
            child = task
            starting = true
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            issue = "无法启动内置服务，请确认应用已完整安装。"
        }
    }

    static func failure(_ code: String?) -> String {
        switch code {
        case "network": "请连接使用私有 IPv4 地址的 Wi-Fi 或以太网。"
        case "identity": "本机名称已更改或证书已到期，请按安装说明更新配置。"
        case "EADDRINUSE": "端口 47871 已占用，请退出重复启动的服务。"
        default: "服务未启动，请检查局域网、电脑名称和端口 47871。"
        }
    }

    func stop() {
        if let child, child.isRunning { child.interrupt() }
    }

    func didLogin() { invitation = nil }

    func exportProfile() {
        guard let profile else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "SoSoRemote-LAN.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try JSONEncoder().encode(profile).write(to: url, options: .atomic) }
        catch { issue = "导出失败，请选择其他文件夹。" }
    }

    func join() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let value = try MacLANProfile.validated(file.read(upToCount: 16384) ?? Data())
            let confirm = NSAlert()
            confirm.messageText = "加入 " + value.host + "？"
            confirm.informativeText = "请与 Mac A 核对证书指纹，完全相同才继续。\n" + Self.fingerprint(value)
            confirm.addButton(withTitle: "指纹一致，加入")
            confirm.addButton(withTitle: "取消")
            guard confirm.runModal() == .alertFirstButtonReturn else { return }
            try save(value)
            issue = nil
        } catch { issue = "无法导入，请选择 Mac A 导出的 SoSoRemote-LAN.json。" }
    }
}

private struct MacLANSetup: View {
    let service = MacLANService.shared
    let signedIn: Bool
    var body: some View {
        Section {
            if service.starting {
                ProgressView("正在启动账号服务…")
            } else if service.host {
                HStack {
                    Label(service.running ? "Mac A · 服务运行中" : "Mac A · 服务已停止",
                          systemImage: "desktopcomputer")
                    Spacer()
                    if service.running {
                        Button("导出给 Mac B") { service.exportProfile() }
                        Button("停止服务") { service.stop() }
                    } else {
                        Button("启动服务") { service.launch() }
                    }
                }.buttonStyle(.bordered)
            } else if !signedIn {
                HStack {
                    if service.profile == nil {
                        Button("Mac A · 创建局域网服务") { service.launch() }
                    }
                    Button("Mac B · 导入配置") { service.join() }
                }.buttonStyle(.bordered)
            }
            if let value = service.profile {
                Text(value.host + " · 指纹 " + MacLANService.fingerprint(value))
                    .font(.callout.monospaced()).textSelection(.enabled)
            }
            if let issue = service.issue { Text(issue).foregroundStyle(.orange) }
        } header: {
            Text("双 Mac · 局域网")
        } footer: {
            Text("A 提供账号服务并保持应用运行。B 导入公开配置后登录相同账号。远控还需 A 开启系统屏幕共享。")
        }
    }
}
#endif

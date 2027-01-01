#if os(iOS) || os(macOS)
import Foundation
import MobileAssist
import Observation
import OpenScreensCore

/// A phone invitation belongs to a single visible library and signed-in
/// device. It never grants access to a Mac or turns on unattended control.
@MainActor @Observable
final class PhoneAssistance {
    enum Stage { case idle, requesting, incoming, preparing, picker, sharing, viewing }
    enum Availability {
        case connecting, ready, unavailable, otherWindow
        #if os(macOS)
        case upgradeServer
        #endif
    }
    private(set) var stage = Stage.idle
    private(set) var availability = Availability.connecting
    private(set) var peers: [AssistPeer] = []
    private(set) var peer: AssistPeer?
    private(set) var image: AssistImage?
    private(set) var operates = false
    private(set) var direct = false
    private(set) var sending = false
    private(set) var shown: ContinuousClock.Instant?
    var notice: String?
    var retry = 0
    @ObservationIgnored private static weak var owner: PhoneAssistance?
    @ObservationIgnored private var socket: AssistConnection?
    @ObservationIgnored private var session: UUID?
    @ObservationIgnored private var offer: AssistOffer?
    @ObservationIgnored private var cipher: AssistCipher?
    @ObservationIgnored private var pixels: AssistPixels?
    @ObservationIgnored private var incomingKey: String?
    @ObservationIgnored private var timer: Task<Void,Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var canInvite = false

    var presenting: Bool { stage != .idle }
    var fresh: Bool { shown.map { .now - $0 < .milliseconds(1800) } ?? false }
    var inputFrame: PhoneInputFrame? {
        guard let session, let image, let shown else { return nil }
        return PhoneInputFrame(session:session,revision:image.revision,sequence:image.sequence,received:shown)
    }
    func mayOperate(_ rendered:PhoneInputFrame) -> Bool {
        guard stage == .viewing, operates, peer?.isAndroid == true,
              image?.allowsInput == true, let latest = inputFrame else { return false }
        return rendered.usable(with:latest)
    }

    func listen(account: DeviceAccount, login: DeviceAccount.Login) async {
        let token = UUID()
        generation = token
        while !Task.isCancelled, let owner = Self.owner, owner !== self {
            availability = .otherWindow
            try? await Task.sleep(for:.seconds(1))
        }
        guard !Task.isCancelled, generation == token else { return }
        Self.owner = self
        defer {
            if generation == token {
                let sameLogin = account.login?.session.deviceID == login.session.deviceID
                reset(preserveBroadcast:Task.isCancelled && sameLogin)
                detach()
                if Self.owner === self { Self.owner = nil }
            }
        }
        var delay = 1
        while !Task.isCancelled, generation == token, account.login?.session.deviceID == login.session.deviceID {
            do {
                let connection = try AssistConnection(endpoint:login.server,credential:.account(login.session.token))
                socket = connection
                try await withTaskCancellationHandler {
                    while !Task.isCancelled {
                        let event = try await connection.next()
                        guard !Task.isCancelled, generation == token, connection === socket,
                              account.login?.session.deviceID == login.session.deviceID else { return }
                        try await handle(event,connection:connection,account:account,login:login)
                        delay = 1
                    }
                } onCancel: { connection.close() }
            } catch {
                guard generation == token, !Task.isCancelled else { return }
                // Only intentional suspension can leave the upload extension
                // active. A foreground network failure revokes local consent
                // even when the extension has a different live socket.
                #if os(iOS)
                let live = BroadcastPermit.current
                if let live { BroadcastPermit.revoke(live) }
                if live != nil || stage == .sharing || stage == .picker {
                    notice = "连接中断，已请求停止共享。若仍有直播指示，请点它并选择「停止」。"
                } else if presenting { notice = "连接中断，请重新发起协助。" }
                #else
                if presenting { notice = "连接中断，请重新发起协助。" }
                #endif
                reset()
                detach()
                availability = .unavailable
                #if os(macOS)
                // Check only after a failed handshake, not on the normal path.
                if delay >= 2, let client = try? DirectoryClient(endpoint:login.server),
                   let status = try? await client.checkService(), status.macViewer != true {
                    guard !Task.isCancelled, generation == token else { return }
                    availability = .upgradeServer
                    delay = 20
                }
                #endif
                try? await Task.sleep(for:.seconds(delay))
                delay = min(delay*2,20)
            }
        }
    }

    func permissions(available: Bool) { canInvite = available }

    func request(_ device:AccountDevice, operate:Bool) {
        guard canInvite, stage == .idle, availability == .ready, let socket,
              let target = peers.first(where:{ $0.id == device.id && $0.busy != true }),
              device.platform != .mac, Self.matches(device,target), !operate || target.isAndroid else { return }
        #if os(macOS)
        guard target.acceptsMac == true else { notice = "请先更新对方的 SoSoRemote，再发起协助。"; return }
        #endif
        let pending = AssistOffer()
        notice = nil
        peer = target
        offer = pending
        operates = operate
        stage = .requesting
        expire(after:target.isAndroid ? 100 : 160)
        Task {
            do { try await socket.request(target.id,operate:operate,key:pending.publicKey) }
            catch { socket.close() }
        }
    }

    #if os(iOS)
    func prepare() {
        guard stage == .incoming, let session, let socket else { return }
        stage = .preparing
        Task {
            do { try await socket.prepare(session) }
            catch { socket.close() }
        }
    }
    #endif
    func end(_ reason: String? = nil) {
        guard presenting else { return }
        if let socket, let session {
            Task {
                do { try await socket.end(session) }
                catch { socket.close() }
            }
        } else { socket?.close() }
        let sharing = stage == .sharing || stage == .picker
        reset()
        notice = sharing ? "已请求停止共享。若屏幕顶部仍有直播指示，请点它并选择「停止」。" : reason
    }
    func checkMembers(_ devices:[AccountDevice]) {
        guard let peer, presenting else { return }
        if !devices.contains(where:{ Self.matches($0,peer) }) { end("对方设备已从账号移除。") }
    }
    private static func matches(_ device: AccountDevice, _ peer: AssistPeer) -> Bool {
        device.id == peer.id && peer.isViewer && device.platformName == peer.label
    }
    private func expire(after seconds:Int) {
        timer?.cancel()
        timer = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(seconds)) } catch { return }
            guard let self else { return }
            end(stage == .viewing ? "未收到新画面，已结束查看。" : "请求已超时，可以重新发起。")
        }
    }
    private func detach() {
        socket?.close()
        socket = nil
        peers = []
        availability = .connecting
    }
    private func reset(preserveBroadcast:Bool = false) {
        #if os(iOS)
        if !preserveBroadcast, let session, stage == .picker || stage == .preparing || stage == .sharing {
            BroadcastPermit.revoke(session)
        }
        #endif
        socket?.disablePath()
        timer?.cancel()
        timer = nil
        stage = .idle
        operates = false
        sending = false
        direct = false
        peer = nil
        session = nil
        offer = nil
        incomingKey = nil
        image = nil
        shown = nil
        pixels = nil
        cipher = nil
    }

    private func handle(_ event:AssistMessage,connection:AssistConnection,
                        account:DeviceAccount,login:DeviceAccount.Login) async throws {
        switch event {
        case .record(let data):
            guard stage == .viewing, let cipher, let pixels, let session, data.count >= 61 else { return }
            let sequence = data.dropFirst(36).prefix(8).reduce(UInt64.zero) { ($0 << 8) | UInt64($1) }
            if let previous = image, sequence <= previous.sequence {
                if sequence == previous.sequence { try await connection.displayed(session,frame:sequence) }
                return
            }
            let record = try cipher.open(data)
            let screen = try await pixels.render(record)
            guard !Task.isCancelled, self.cipher === cipher, connection === socket, stage == .viewing else { return }
            image = screen
            shown = .now
            expire(after:25)
            try await connection.displayed(session,frame:screen.sequence)
        case .route(let id,let active):
            if session == id, stage == .viewing { direct = active }
        case .peerEnded(let id):
            if session == id { end("对方已结束协助。") }
        case .delivered: break
        case .signal(let msg):
            try await signal(msg,connection:connection,account:account,login:login)
        }
    }
    private func signal(_ msg: AssistSignal,connection:AssistConnection,
                        account:DeviceAccount,login:DeviceAccount.Login) async throws {
        let local = login.session.deviceID
        switch msg.type {
        case "roster":
            guard let list = msg.peers, Set(list.map(\.id)).count == list.count,
                  list.allSatisfy({ $0.isPhone && $0.id != local }) else { throw AssistError.peer }
            #if os(iOS)
            // A resumed host receives "starting"/"sharing" before its first
            // roster. Otherwise the old extension is no longer attached.
            if availability != .ready, stage == .idle, let live = BroadcastPermit.current {
                BroadcastPermit.revoke(live)
            }
            #endif
            availability = .ready
            peers = list
        case "pending":
            guard stage == .requesting, session == nil, let id = msg.id,
                  msg.peer?.id == peer?.id, msg.mode == (operates ? "control" : "view") else {
                if let id = msg.id { try await connection.end(id) }
                return
            }
            session = id
        #if os(iOS)
        case "incoming":
            guard let id = msg.id, let remote = msg.peer, remote.id != local,
                  remote.isViewer, let key = msg.key, msg.mode == "view" else { throw AssistError.peer }
            if account.directory?.devices.contains(where:{ Self.matches($0,remote) }) != true {
                // A newly signed-in Mac can invite before the normal directory
                // refresh. Don't turn a throttled refresh into a false decline.
                let until = ContinuousClock.now + .seconds(4)
                while account.busy, ContinuousClock.now < until {
                    try await Task.sleep(for:.milliseconds(100))
                    guard connection === socket, account.login?.session.deviceID == local else { return }
                }
                if account.directory?.devices.contains(where:{ Self.matches($0,remote) }) != true {
                    await account.refresh(force:true)
                }
            }
            guard !Task.isCancelled, connection === socket, account.login?.session.deviceID == local,
                  stage == .idle, canInvite,
                  account.directory?.devices.contains(where:{ Self.matches($0,remote) }) == true else {
                try await connection.end(id)
                return
            }
            notice = nil
            session = id
            peer = remote
            incomingKey = key
            stage = .incoming
            expire(after:94)
        case "prepared":
            guard let id = msg.id, id == session, stage == .preparing, let peer,
                  let key = incomingKey, let ticket = msg.ticket, let ttl = msg.ttl else { return }
            do {
                let permit = try BroadcastPermit(endpoint:login.server,session:id,viewer:peer.id,host:local,
                                                 viewerKey:key,ticket:ticket,ttl:ttl)
                try permit.save()
                stage = .picker
                expire(after:max(1,ttl/1000))
            } catch {
                end("无法开启共享。请用同一签名安装 App 和屏幕直播扩展，在真机上重试。")
            }
        case "starting", "sharing":
            guard let id = msg.id, let remote = msg.peer, remote.id != local, remote.isViewer,
                  (session == nil && stage == .idle) || (session == id && peer?.id == remote.id)
            else { throw AssistError.peer }
            guard BroadcastPermit.approved(id) else {
                try await connection.end(id)
                if session == id { reset() }
                return
            }
            timer?.cancel()
            peer = remote
            session = id
            if msg.type == "sharing" {
                stage = .sharing
            } else {
                stage = .picker
                expire(after:60)
            }
        #endif
        case "connected":
            guard stage == .requesting, let id = msg.id, id == session, let peer, peer.isPhone,
                  msg.peer?.id == peer.id, msg.peer?.platform == peer.platform,
                  let offer, let key = msg.key, let mode = msg.mode, mode == "view" || (mode == "control" && operates && peer.isAndroid),
                  account.directory?.devices.contains(where:{ Self.matches($0,peer) }) == true else {
                if let id = msg.id { try await connection.end(id) }
                reset()
                return
            }
            let active = try offer.session(peer:key,id:id,viewer:local,host:peer.id,mode:mode,isHost:false)
            self.offer = nil
            operates = mode == "control"
            pixels = AssistPixels()
            cipher = active
            stage = .viewing
            connection.enablePath(id,cipher:active,host:false)
            expire(after:25)
        case "ended":
            guard let id = msg.id, id == session else { return }
            reset()
            notice = switch msg.reason {
            case "upgrade": "请先更新对方的 SoSoRemote，再发起协助。"
            case "declined": "对方拒绝了请求。"
            case "cancelled": "对方取消了请求。"
            case "revoked": "设备已从账号移除。"
            case "timeout": "协助已超时，可以重新发起。"
            case "disconnected": "对方已离开，本次协助结束。"
            default: "本次协助已结束。"
            }
        case "unavailable":
            guard stage == .requesting else { return }
            reset()
            notice = switch msg.reason {
            case "slow": "请求太频繁，请稍后再试。"
            case "busy": "对方正在协助中。"
            case "upgrade": "请先更新对方的 SoSoRemote，再发起协助。"
            default: "请在对方设备上重新打开 SoSoRemote。"
            }
        default: throw AssistError.protocolViolation
        }
    }

    struct Touch: Encodable {
        let x, y, toX, toY: Double
        let ms: Int
        let revision: UInt32
        let frame: UInt64
    }
    func gesture(_ touch: Touch, on rendered:PhoneInputFrame) {
        guard !sending, mayOperate(rendered),
              touch.revision == rendered.revision, touch.frame == rendered.sequence,
              [touch.x,touch.y,touch.toX,touch.toY].allSatisfy({ (0...1).contains($0) }),
              (40...700).contains(touch.ms), let socket, let cipher else { return }
        sending = true
        Task {
            defer { if self.cipher === cipher { sending = false } }
            // A disconnect, revocation or window switch may have happened
            // after mouseUp/touchesEnded but before this task was scheduled.
            guard self.cipher === cipher, self.socket === socket, mayOperate(rendered) else { return }
            do {
                let record = try cipher.seal(JSONEncoder().encode(touch))
                try await socket.send(record)
            } catch { socket.close() }
        }
    }
}
#endif

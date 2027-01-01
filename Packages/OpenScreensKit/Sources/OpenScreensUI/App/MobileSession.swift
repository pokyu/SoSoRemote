import Foundation

/// In-memory only. Every suspension invalidates all work, including pending
/// resolutions and decoder callbacks. Returning to the scene never starts a dial.
struct MobileDesktopRun {
    private(set) var token = UUID()
    private(set) var suspended = false
    private(set) var ended = false
    private(set) var rechecking = false
    let directory: UUID?

    func owns(_ request: UUID, current: UUID?) -> Bool {
        !ended && !suspended && request == token && directory != nil && current == directory
    }

    mutating func suspend() {
        guard !ended, !suspended else { return }
        suspended = true
        token = UUID()
    }

    mutating func retry(active: Bool, unlocked: Bool, current: UUID?) {
        guard active, unlocked, !ended, directory != nil, current == directory else { return }
        suspended = false
        rechecking = true
        token = UUID()
    }

    mutating func end() {
        ended = true
        token = UUID()
    }
}

#if os(iOS)
import SwiftUI
import OpenScreensCore
import UIKit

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
        _run = State(initialValue:MobileDesktopRun(directory:account.directory?.sessionID))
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
    @State private var keyboardUp = false
    @State private var extraKeys = false
    @State private var automaticKeys = false
    @State private var zoomed = false
    @State private var remoteSize = CGSize.zero
    @State private var effectiveQuality: NativeQuality = .balanced
    @State private var run: MobileDesktopRun
    @State private var viewing = false
    @State private var immersive = false
    @State private var help = false
    @State private var details = false
    @AppStorage("internet.trackpad") private var trackpad = false
    @AppStorage("internet.hidePad") private var hidePad = false

    private var landscape: Bool {
        UIDevice.current.userInterfaceIdiom == .phone && heightClass == .compact
    }
    private var operating: Bool { ready && !viewing && !run.ended && !run.suspended }
    private var paused: Bool { run.suspended || run.ended || phase != .active || help || details || tip != nil || model.isLocked }
    private var offerKeyboard: Bool { !hardware || keyboardUp }
    private var showKeys: Bool { operating && !immersive && extraKeys }
    private var panelColor: Color { Color(red:0.065,green:0.072,blue:0.092) }

    var body: some View {
        GeometryReader { bounds in
            let side = landscape && ready
            let reserved = CGFloat(54 + 65 + (showKeys ? 50 : 0))
            let available = CGSize(width:bounds.size.width,height:bounds.size.height-reserved)
            let pad = MobileViewport.padHeight(in:available,aspect:remoteSize.width/max(1,remoteSize.height))
            VStack(spacing:0) {
                if !immersive && !side { header(canFitPad:pad > 0) }
                HStack(spacing:0) {
                    desktop
                    if !immersive && side { rail }
                }
                if showKeys {
                    HStack(spacing:0) {
                        MobileKeyStrip(canvas:canvas)
                        if offerKeyboard && (side || bounds.size.width < 580) { paste.padding(.trailing,6) }
                    }
                }
                if !immersive && !side && operating {
                    if pad > 0 && !hidePad && !zoomed && !keyboardUp {
                        MobileTrackpad(canvas:canvas).frame(height:pad)
                    }
                    actionBar(width:bounds.size.width)
                } else if !immersive && !side && viewing && ready && pad > 0 {
                    viewingBar
                }
            }
            .frame(width:bounds.size.width,height:bounds.size.height)
        }
        .background(panelColor.ignoresSafeArea())
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .statusBarHidden(immersive || landscape)
        .overlay {
            if phase != .active || model.isLocked {
                panelColor.ignoresSafeArea().overlay {
                    Image(systemName:"lock.fill").font(.title).foregroundStyle(.secondary)
                }
            }
        }
        .task(id:run.token) { [token = run.token] in await connect(token) }
        .onChange(of:phase,initial:true) { if phase == .background { suspend() } }
        .onChange(of:model.isLocked,initial:true) { if model.isLocked { suspend() } }
        .onChange(of:trackpad) { canvas.setTrackpad(trackpad) }
        .onChange(of:paused) { updateProtection() }
        .sheet(isPresented:$help) { gestures }
        .sheet(isPresented:$details) { connectionDetails }
        .alert("操作提示",isPresented:Binding(get:{ tip != nil },set:{ if !$0 { tip = nil } })) {
            Button("知道了") {}
        } message: { Text(tip ?? "") }
    }

    private var desktop: some View {
        DesktopView(canvas:canvas)
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .background(.black)
            .allowsHitTesting(ready && !paused)
            .accessibilityHidden(!ready || paused)
            .overlay {
                if run.suspended && problem == nil {
                    resumePanel
                } else if let problem {
                    ScrollView {
                        VStack(spacing:16) {
                            Image(systemName:"wifi.exclamationmark").font(.largeTitle).foregroundStyle(.secondary)
                            Text(problem).multilineTextAlignment(.center).frame(maxWidth:340)
                            Button("重新连接",action:retry).buttonStyle(.borderedProminent)
                        }.frame(maxWidth:.infinity).padding(.top,38).padding()
                    }
                } else if !ready {
                    VStack(spacing:18) {
                        MobileDisplay().frame(width:164,height:96)
                        ProgressView(status).tint(.white).font(.callout)
                    }.accessibilityElement(children:.combine)
                }
            }
            .overlay(alignment:.topTrailing) {
                if immersive {
                    Button { immersive = false } label: {
                        Image(systemName:"ellipsis").font(.body.weight(.bold))
                            .frame(width:44,height:44).background(.ultraThinMaterial,in:Circle())
                    }.foregroundStyle(.white).padding(6).accessibilityLabel("显示工具栏")
                        .accessibilityIdentifier("internet.restore")
                }
            }
            .overlay(alignment:.topLeading) {
                if viewing && ready && (immersive || landscape) {
                    Label("仅观看",systemImage:"eye.fill").font(.caption.weight(.semibold))
                        .padding(.horizontal,10).padding(.vertical,6)
                        .background(.black.opacity(0.64),in:Capsule())
                        .foregroundStyle(.orange).padding(8).allowsHitTesting(false)
                }
            }
    }

    private var resumePanel: some View {
        ZStack {
            LinearGradient(colors:[Color.blue.opacity(0.18),panelColor],startPoint:.topLeading,endPoint:.bottomTrailing)
            ScrollView {
                VStack(spacing:14) {
                    Image(systemName:"display").font(.system(size:32,weight:.medium))
                        .foregroundStyle(.cyan).frame(width:72,height:72)
                        .background(.cyan.opacity(0.12),in:RoundedRectangle(cornerRadius:22))
                    Text("桌面已暂停").font(.title2.bold())
                    Label(viewing ? "仅观看" : trackpad ? "指针模式" : "直接点按",
                          systemImage:viewing ? "eye" : trackpad ? "cursorarrow" : "hand.tap")
                        .font(.subheadline).foregroundStyle(viewing ? Color.orange : Color.mint)
                    Text("画面和输入已停止。继续时会重新确认这台 Mac 的访问权限。")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button(action:retry) {
                        Label("继续连接",systemImage:"play.fill")
                            .font(.headline).frame(maxWidth:.infinity,minHeight:36)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .accessibilityIdentifier("internet.resume")
                    Button("返回设备列表") { end(); dismiss() }.frame(minHeight:44)
                }.frame(maxWidth:340).padding(20).frame(maxWidth:.infinity)
            }.defaultScrollAnchor(.center, for:.alignment)
        }
    }

    private var pauseButton: some View {
        Button(action:suspend) {
            Image(systemName:"pause.fill").frame(width:44,height:44)
                .contentShape(Rectangle())
        }.accessibilityLabel("暂停连接").accessibilityIdentifier("internet.pause")
    }

    private func header(canFitPad: Bool) -> some View {
        HStack(spacing:7) {
            disconnectButton
            VStack(alignment:.leading,spacing:2) {
                Text(device.name).font(.subheadline.bold()).lineLimit(1).truncationMode(.middle)
                if ready {
                    HStack(spacing:5) {
                        Circle().fill(viewing ? Color.orange : Color.mint).frame(width:6,height:6)
                        Text(viewing ? "仅观看" : status)
                        if hardware && !viewing { Image(systemName:"keyboard").accessibilityLabel("已连接外接键盘") }
                    }.font(.caption).lineLimit(1).foregroundStyle(viewing ? Color.orange : Color.secondary)
                }
            }
            Spacer(minLength:0)
            if ready {
                if viewing { resumeButton }
                else { pauseButton }
                rotateButton
                tools(canFitPad:canFitPad)
            }
        }
        .padding(.horizontal,8).frame(height:54)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private var disconnectButton: some View {
        Button { end(); dismiss() } label: {
            Image(systemName:"xmark").font(.body.weight(.semibold))
                .frame(width:34,height:34).background(.white.opacity(0.1),in:Circle())
                .frame(width:44,height:44).contentShape(Rectangle())
        }.accessibilityLabel("断开")
    }

    private var rotateButton: some View {
        Button(action:rotate) {
            Image(systemName:"rectangle.portrait.rotate").font(.title3).frame(width:44,height:44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("切换横竖屏").accessibilityIdentifier("internet.rotate")
    }

    private var resumeButton: some View {
        Button { setViewing(false) } label: {
            if landscape {
                Image(systemName:"hand.tap.fill").font(.title3).foregroundStyle(.orange)
                    .frame(width:44,height:44)
            } else {
                Text("恢复操作").font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.8)
                    .padding(.horizontal,13).frame(minHeight:36)
                    .background(.blue,in:Capsule()).frame(minHeight:44)
            }
        }.accessibilityLabel("恢复操作")
    }

    private var rail: some View {
        ScrollView(.vertical) {
            VStack(spacing:0) {
                if keyboardUp && !viewing { keyboardButton(compact:true) }
                disconnectButton
                rotateButton
                if viewing { resumeButton }
                else {
                    if !offerKeyboard { paste }
                    else if !keyboardUp { keyboardButton(compact:true) }
                    modeButton(compact:true)
                    keysButton(compact:true)
                }
                zoomButton(compact:true)
                if !viewing { pauseButton }
                tools(canFitPad:false)
            }.frame(width:52)
        }.frame(width:52).scrollIndicators(.hidden)
    }

    private var viewingBar: some View {
        HStack(spacing:14) {
            Image(systemName:"eye").font(.title3).foregroundStyle(.orange)
            Text("点击和输入已暂停").font(.subheadline).foregroundStyle(.secondary)
                .lineLimit(2).minimumScaleFactor(0.78)
            Spacer(minLength:0)
            zoomButton(compact:true)
            control("全屏","arrow.up.left.and.arrow.down.right",compact:true,active:false) {
                immersive = true
            }.accessibilityLabel("收起工具栏")
        }.padding(.horizontal,18).frame(maxWidth:740).frame(height:65)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private func actionBar(width: CGFloat) -> some View {
        HStack(spacing:2) {
            if !offerKeyboard && width < 580 {
                VStack(spacing:0) {
                    paste
                    Text("本机粘贴").font(.caption2)
                }.frame(maxWidth:.infinity)
            } else if offerKeyboard { keyboardButton(compact:false) }
            modeButton(compact:false)
            keysButton(compact:false)
            if width >= 580 {
                VStack(spacing:0) {
                    paste
                    Text("本机粘贴").font(.caption2)
                }.frame(maxWidth:.infinity)
            }
            zoomButton(compact:false)
            control("全屏","arrow.up.left.and.arrow.down.right",compact:false,active:false) {
                immersive = true
            }.accessibilityIdentifier("internet.fullscreen")
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .padding(.horizontal,8).frame(maxWidth:780).frame(height:65)
    }

    private var paste: some View {
        PasteButton(payloadType:String.self) { [expected = inputSession] strings in
            guard expected == inputSession, !paused, operating, strings.count == 1,
                  let value = strings.first else { return }
            do { try canvas.paste(value) } catch { tip = error.localizedDescription }
        }
        .labelStyle(.iconOnly).controlSize(.regular).frame(width:44,height:42)
        .accessibilityLabel("粘贴本机单行文字到远端")
    }

    private func control(_ name:String, _ symbol:String, compact:Bool, active:Bool,
                         action:@escaping () -> Void) -> some View {
        Button(action:action) {
            VStack(spacing:5) {
                Image(systemName:symbol).font(.system(size:20,weight:.medium)).frame(height:22)
                if !compact {
                    Text(name).font(.caption2.weight(.medium)).minimumScaleFactor(0.75).lineLimit(1)
                }
            }
            .foregroundStyle(active ? Color.cyan : .white.opacity(0.9))
            .frame(minWidth:44,maxWidth:compact ? 44 : .infinity,minHeight:compact ? 44 : 55)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func modeButton(compact: Bool) -> some View {
        control(trackpad ? "指针模式" : "直接点按",trackpad ? "cursorarrow" : "hand.tap",
                compact:compact,active:trackpad) { trackpad.toggle() }
            .accessibilityLabel(trackpad ? "切换到直接点按" : "切换到指针模式")
            .accessibilityIdentifier("internet.pointerMode")
    }
    private func keysButton(compact: Bool) -> some View {
        control("常用键","command",compact:compact,active:extraKeys) { automaticKeys = false; extraKeys.toggle() }
            .accessibilityLabel(extraKeys ? "收起常用键" : "展开常用键")
            .accessibilityIdentifier("internet.keys")
    }
    private func zoomButton(compact: Bool) -> some View {
        control(zoomed ? "还原" : "放大",zoomed ? "minus.magnifyingglass" : "plus.magnifyingglass",
                compact:compact,active:zoomed) { canvas.toggleZoom() }
            .accessibilityLabel("放大或还原").accessibilityIdentifier("internet.zoom")
    }
    private func keyboardButton(compact: Bool) -> some View {
        control(keyboardUp ? "收起键盘" : "键盘",keyboardUp ? "keyboard.chevron.compact.down" : "keyboard",
                compact:compact,active:keyboardUp) { canvas.toggleKeyboard() }
            .accessibilityLabel("显示或隐藏键盘")
    }

    private func tools(canFitPad: Bool) -> some View {
        Menu {
            Button(viewing ? "恢复操作" : "仅观看",systemImage:viewing ? "hand.tap" : "eye") { setViewing(!viewing) }
            Button(zoomed ? "还原画面" : "放大画面",systemImage:zoomed ? "minus.magnifyingglass" : "plus.magnifyingglass") {
                canvas.toggleZoom()
            }
            Button("收起工具栏",systemImage:"arrow.up.left.and.arrow.down.right") { immersive = true }
            if !viewing {
                Divider()
                if canFitPad && !keyboardUp && !zoomed {
                    Button(hidePad ? "显示下方触控板" : "隐藏下方触控板",systemImage:"rectangle.and.hand.point.up.left") {
                        hidePad.toggle()
                    }
                }
                Menu("常用按键",systemImage:"command") {
                    ForEach(MobileKeyAction.shortcuts) { key in
                        Button(key.label) { canvas.key(key.code,flags:key.flags) }
                    }
                    Divider()
                    Button("Esc") { canvas.key(53) }
                    Button("Tab") { canvas.key(48) }
                    Button("回车") { canvas.key(36) }
                }
            }
            Divider()
            if viewing {
                Button("暂停连接",systemImage:"pause.fill",action:suspend)
                    .accessibilityIdentifier("internet.pause")
            }
            Button("连接信息",systemImage:"info.circle") { details = true }
            Button("手势与键盘",systemImage:"questionmark.circle") { help = true }
        } label: {
            Image(systemName:"ellipsis").font(.title3.weight(.semibold))
                .frame(width:44,height:44).contentShape(Rectangle())
        }.accessibilityLabel("桌面工具")
    }

    private var connectionDetails: some View {
        NavigationStack {
            Form {
                LabeledContent("电脑",value:device.name)
                LabeledContent("连接方式",value:status)
                LabeledContent("当前模式",value:viewing ? "仅观看" : trackpad ? "指针模式" : "直接点按")
                LabeledContent("接收画面",value:"\(Int(remoteSize.width)) × \(Int(remoteSize.height))")
                LabeledContent("本次画质",value:effectiveQuality == .sharp ? "高清" : effectiveQuality == .saver ? "省流量" : "均衡")
                if hardware { Label("已连接外接键盘",systemImage:"keyboard") }
                Section {
                    Text("在设备列表中点电脑右上角的更多按钮，可为这台 Mac 选择下次连接的画质。")
                }.font(.callout).foregroundStyle(.secondary)
            }.navigationTitle("连接信息").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { details = false } }
        }.presentationDetents([.medium,.large])
    }

    private var gestures: some View {
        NavigationStack {
            List {
                Section("移动指针") {
                    Label("直接点按时，手指点哪里，Mac 就点哪里。点工具栏的手形图标切换到指针模式。",systemImage:"hand.tap")
                    Label("指针模式可在画面和黑边上滑动，轻点在指针处点击。",systemImage:"cursorarrow")
                    Label("竖屏有足够空间时，画面下方会出现独立触控板。可在桌面工具中隐藏。",systemImage:"hand.draw")
                }
                Section("手指操作") {
                    Label("轻点单击，连续轻点两次双击，长按后移动可拖动。",systemImage:"hand.tap")
                    Label("双指轻点右键，双指滑动滚动。",systemImage:"hand.point.up.left")
                    Label("捏合调整画面，点放大镜可以放大或还原。",systemImage:"plus.magnifyingglass")
                }
                Section("键盘和文字") {
                    Text("点键盘图标直接输入，外接键盘会自动接管。点「常用键」调出按键栏，左右滑动查看更多按键，点左侧分类切换功能键。")
                    Text("⌘C 和 ⌘V 操作远程 Mac 的剪贴板。选择「本机粘贴」只输入本机单行文字，请先选中远程输入位置。")
                }
                Section("仅观看") {
                    Text("暂停发送操作，仍可查看和缩放画面。点「恢复操作」继续。")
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

    private func updateProtection() {
        inputSession = UUID()
        canvas.setViewing(viewing || paused)
    }

    private func setViewing(_ value: Bool) {
        viewing = value
        if value { extraKeys = false; automaticKeys = false }
        updateProtection()
    }

    private func clearDesktop() {
        ready = false
        inputSession = UUID()
        canvas.hardwareChanged = nil
        canvas.zoomChanged = nil
        canvas.keyboardChanged = nil
        canvas.frameSizeChanged = nil
        canvas.setViewing(true)
        canvas.stop()
        keyboardUp = false
        hardware = false
        zoomed = false
        remoteSize = .zero
        immersive = false
        tip = nil
        help = false
        details = false
    }

    private func suspend() {
        guard !run.ended, !run.suspended else { return }
        run.suspend()
        clearDesktop()
    }

    private func retry() {
        run.retry(active:phase == .active,unlocked:!model.isLocked,current:account.directory?.sessionID)
    }

    private func end() {
        run.end()
        clearDesktop()
    }

    private func connect(_ token: UUID) async {
        func current() -> Bool {
            run.owns(token,current:account.directory?.sessionID) &&
                !model.isLocked && !Task.isCancelled
        }
        guard current(), phase != .background, let login = account.login else { return }
        problem = nil
        ready = false
        status = "正在确认设备…"
        let id = UUID()
        account.accountSessions.register(id,host:device.id) {
            guard run.token == token else { return }
            end()
            dismiss()
        }
        defer { account.accountSessions.unregister(id) }
        var last: DirectoryClient.Publication?
        for round in 0...1 {
            do {
                if run.rechecking || round > 0 { await account.refresh(force:true) }
                guard current() else { return }
                let destination = await account.resolve(device,relay:true)
                guard current() else { return }
                guard let target = destination else {
                    problem = account.message ?? "无法连接，请检查被控 Mac 的网络和远控设置。"
                    return
                }
                guard last == nil || target.publication == last else { throw URLError(.resourceUnavailable) }
                last = target.publication
                status = "正在连接…"
                let client = try DeviceAccount.client(login.server)
                effectiveQuality = ConnectionQuality.shared.effective(quality)
                let desktop = try await NativeDesktop.connect(client,host:target.publication,session:login.session,
                                                              quality:effectiveQuality)
                defer {
                    desktop.close()
                    if run.token == token {
                        canvas.hardwareChanged = nil
                        canvas.zoomChanged = nil
                        canvas.keyboardChanged = nil
                        canvas.frameSizeChanged = nil
                        canvas.stop()
                    }
                }
                guard current() else { return }
                inputSession = UUID()
                keyboardUp = false
                if automaticKeys { automaticKeys = false; extraKeys = false }
                zoomed = false
                canvas.hardwareChanged = { hardware = $0 }
                canvas.zoomChanged = { zoomed = $0 }
                canvas.frameSizeChanged = { remoteSize = $0 }
                canvas.keyboardChanged = { shown in
                    guard keyboardUp != shown else { return }
                    keyboardUp = shown
                    if shown && !viewing && !extraKeys {
                        automaticKeys = true
                        extraKeys = true
                    } else if !shown && automaticKeys {
                        automaticKeys = false
                        extraKeys = false
                    }
                }
                canvas.setTrackpad(trackpad)
                canvas.setViewing(viewing || paused)
                canvas.start(desktop)
                status = "正在接收桌面…"
                let decoder = DesktopVideoDecoder()
                let deadline = Task {
                    do { try await Task.sleep(for:.seconds(20)) } catch { return }
                    desktop.close()
                }
                defer { deadline.cancel() }
                try await withTaskCancellationHandler {
                    while current() {
                        let frame = try await desktop.nextMedia()
                        let image: CIImage
                        if frame.video {
                            let surface = try await decoder.decode(frame.data)
                            image = CIImage(cvPixelBuffer:surface.buffer)
                        } else if let jpeg = CIImage(data:frame.data) { image = jpeg }
                        else { throw URLError(.cannotDecodeContentData) }
                        guard current() else { return }
                        canvas.display(image)
                        if !ready {
                            deadline.cancel()
                            library.connected(device.id)
                            ready = true
                        }
                        let path = await desktop.usingDirectPath ? "公网直连" : "加密中继"
                        guard current() else { return }
                        if status != path { status = path }
                    }
                } onCancel: { desktop.close() }
                return
            } catch {
                guard current() else { return }
                let displayed = ready
                ready = false
                immersive = false
                help = false
                details = false
                inputSession = UUID()
                if round == 0 && displayed && phase == .active && DesktopRecovery.canRetry(error) {
                    status = "网络中断，正在重新连接…"
                    do { try await Task.sleep(for:.seconds(2)) } catch { return }
                    guard current() else { return }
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

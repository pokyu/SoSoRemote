#if os(macOS)
@preconcurrency import ApplicationServices
import AppKit
import ServiceManagement
import SwiftUI
import OpenScreensCore

/// Presented only after the owner chooses to make this Mac available.
struct HostSetup: View {
    let account: DeviceAccount
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                NativeAccess(account:account)
                if let message = account.message {
                    Label(message, systemImage:"info.circle").foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("本机远控")
            .toolbar {
                ToolbarItem(placement:.confirmationAction) {
                    Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .frame(width:530, height:500)
    }
}

struct NativeAccess: View {
    let account: DeviceAccount
    private static func hasExternalScreen() -> Bool {
        NSScreen.screens.contains { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
            return CGDisplayIsBuiltin(id.uint32Value) == 0
        }
    }
    @State private var external = NativeAccess.hasExternalScreen()
    @State private var screen = CGPreflightScreenCaptureAccess()
    @State private var input = AXIsProcessTrusted()
    @State private var askedScreen = false
    @State private var askedInput = false
    @State private var advanced = false
    @State private var launchState = SMAppService.mainApp.status
    @State private var launchIssue: String?
    @State private var updatingLaunch = false

    private var installed: Bool {
        let url = Bundle.main.bundleURL.standardizedFileURL
        return FileManager.default.urls(for:.applicationDirectory, in:[.localDomainMask, .userDomainMask])
            .contains { url.path.hasPrefix($0.standardizedFileURL.path + "/") }
    }
    private var state: InternetDeviceState? {
        guard let id = account.login?.session.deviceID,
              let host = account.directory?.devices.first(where: { $0.id == id }) else { return nil }
        guard !account.statusUnconfirmed, account.directory?.isOnline(host,at:.now) == true else { return .unknown }
        if host.relayStatus == .unsupported { return .unsupported }
        return host.canHost && host.relayStatus == .ready ? .ready : .preparing
    }
    var body: some View {
        Section {
            if !account.publishing || !screen || !input {
                if !installed {
                    Label("建议先把应用移到「应用程序」，再从那里打开并授权。", systemImage:"folder")
                        .foregroundStyle(.orange)
                }
                permission("屏幕录制", explanation:"让你的其他设备看见这台 Mac 的桌面", granted:screen) {
                    if askedScreen {
                        settings("Privacy_ScreenCapture")
                    } else {
                        askedScreen = true
                        if !CGRequestScreenCaptureAccess() { settings("Privacy_ScreenCapture") }
                    }
                    check()
                }
                permission("辅助功能", explanation:"允许键盘、鼠标和触控操作", granted:input) {
                    if !askedInput {
                        askedInput = true
                        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                        input = AXIsProcessTrustedWithOptions([prompt:true] as CFDictionary)
                    }
                    if !input { settings("Privacy_Accessibility") }
                }
                if !screen || !input {
                    HStack {
                        Text("在系统设置中勾选 SoSoRemote Internet。找不到时点「＋」从「应用程序」添加。如系统要求退出，请重新打开再继续。")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        Spacer()
                        Button("重新检查") { check() }
                    }
                }
            }
            HStack {
                if account.publishing || account.hostAccess == .waitingForPermission {
                    if account.hostAccess == .waitingForPermission {
                        Label("远控已暂停。补齐权限后自动恢复。",systemImage:"pause.circle").foregroundStyle(.orange)
                            .accessibilityIdentifier("internet.hostPaused")
                    } else if let id = account.relayController {
                        Label("正在接受控制 · " + (account.directory?.devices.first { $0.id == id }?.name ?? "同账号设备"),
                              systemImage:"record.circle.fill").foregroundStyle(.red)
                    } else if !screen || !input {
                        Label("权限不完整，请重新授权", systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
                    } else if state == .ready {
                        Label("已启用，等待其他设备连接", systemImage:"checkmark.shield.fill").foregroundStyle(.green)
                    } else {
                        Label(state == .unknown ? "正在恢复网络连接" : state == .unsupported ? "请检查中继服务" : "已启用，正在准备接收连接",
                              systemImage:"clock")
                    }
                    Spacer()
                    Button("停止访问",role:.destructive) { Task { await account.setPublishing(false) } }
                        .accessibilityIdentifier("internet.stopHost")
                } else {
                    Text(screen && input ? "权限已就绪" : "完成两项授权后即可启用").fontWeight(.medium)
                    Spacer()
                    Button("启用远控") {
                        check()
                        guard screen && input else { return }
                        Task { await account.setPublishing(true) }
                    }.buttonStyle(.borderedProminent).disabled(!screen || !input)
                        .accessibilityIdentifier("internet.enableHost")
                }
            }
            if account.publishing {
                Toggle("接电时保持在线", isOn:Binding(
                    get:{ account.keepOnlineOnPower }, set:{ account.setKeepOnlineOnPower($0) }))
                    .accessibilityIdentifier("internet.keepOnlineOnPower")
                switch account.hostPower.state {
                case .ready:
                    Label("屏幕可自动熄灭和锁定。有人连接时屏幕可能亮起。", systemImage:"powerplug")
                        .font(.callout).foregroundStyle(.secondary)
                case .needsPower:
                    Label("使用电池时允许自动睡眠。接通电源后恢复。", systemImage:"battery.50")
                        .font(.callout).foregroundStyle(.secondary)
                case .off:
                    Text("Mac 自动睡眠后将无法连接。").font(.callout).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("允许其他设备控制这台 Mac")
        } footer: {
            Text("启用后，同账号设备（包括新登录设备）可以控制这台 Mac。应用重开或系统授权恢复后自动继续。选择「停止访问」或退出账号即可关闭。")
        }
        Section {
            DisclosureGroup("登录与合盖", isExpanded:$advanced) {
                Toggle("登录 Mac 后自动打开 SoSoRemote",isOn:Binding(
                    get:{ launchState == .enabled },set:{ changeLaunch($0) }))
                    .disabled(updatingLaunch || (!installed && launchState != .enabled))
                if launchState == .requiresApproval {
                    Button("在系统设置中允许登录项") { SMAppService.openSystemSettingsLoginItems() }
                } else if let launchIssue {
                    Text(launchIssue).foregroundStyle(.secondary)
                } else if !installed {
                    Text("请先从「应用程序」打开，以便设置登录项。").foregroundStyle(.secondary)
                }
                Label(external ? "已检测到外接显示器" : "未检测到外屏，笔记本建议开盖使用",
                      systemImage:external ? "display" : "laptopcomputer")
                Text("合盖前请接好电源、外屏和键鼠，确认合盖后外屏仍显示桌面。整机睡眠期间无法连接，唤醒后自动恢复在线检查。锁屏仍需系统解锁。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didChangeScreenParametersNotification)) { _ in
            external = Self.hasExternalScreen()
        }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in check() }
        .task {
            check()
            while !Task.isCancelled && (!screen || !input) {
                do { try await Task.sleep(for:.seconds(2)) } catch { break }
                check()
            }
        }
    }

    private func permission(_ title:String, explanation:String, granted:Bool, action:@escaping () -> Void) -> some View {
        HStack(spacing:12) {
            Image(systemName:granted ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(granted ? Color.green : Color.secondary).font(.title2)
            VStack(alignment:.leading,spacing:3) {
                Text(title).fontWeight(.medium)
                Text(explanation).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if granted { Text("已允许").foregroundStyle(.secondary) }
            else { Button("去授权", action:action).accessibilityLabel("授权" + title) }
        }.padding(.vertical,2)
    }
    private func check() {
        screen = CGPreflightScreenCaptureAccess()
        input = AXIsProcessTrusted()
        launchState = SMAppService.mainApp.status
        account.recheckHostAccess()
    }
    private func changeLaunch(_ enabled:Bool) {
        guard !updatingLaunch else { return }
        updatingLaunch = true
        launchIssue = nil
        Task {
            defer { updatingLaunch = false; check() }
            do {
                if enabled { try SMAppService.mainApp.register() }
                else { try await SMAppService.mainApp.unregister() }
            } catch {
                launchIssue = "未能更改登录项，请在系统设置的「通用 → 登录项与扩展」中检查。"
            }
        }
    }
    private func settings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane) {
            NSWorkspace.shared.open(url)
        }
    }
}
#endif

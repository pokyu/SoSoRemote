import OpenScreensCore
import SwiftUI

/// The internet edition always uses the bundled service. No network setup or discovery permission.
struct InternetSignIn: View {
    let account: DeviceAccount
    @State private var username = ""
    @State private var password = ""
    @State private var invitation = ""
    @State private var register = false
    @State private var policy: String?
    @State private var probing = false
    @State private var check = 0
    @State private var confirmChange = false
    @FocusState private var focus: Field?
    private enum Field { case name, password, invitation }

    private var name: String { username.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var code: String { invitation.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var needsCode: Bool { register && policy == "invite" }
    private var valid: Bool {
        !account.busy && account.storageAvailable && !account.needsServiceChange &&
        DirectoryClient.internetPreset != nil && !name.isEmpty && !password.isEmpty &&
        password.utf16.count <= 256 && (!register || (!probing && policy != "closed" && (!needsCode || !code.isEmpty)))
    }

    var body: some View {
        Group {
            #if os(iOS)
            MobileWelcome(register:register) {
                VStack(spacing:16) { access }
            }
            #else
            GeometryReader { bounds in
                ScrollView {
                    VStack(spacing: 24) {
                        VStack(spacing: 12) {
                            Image(systemName: "macbook.and.iphone")
                                .font(.system(size: 38, weight: .medium)).foregroundStyle(.white)
                                .frame(width: 80, height: 80)
                                .background(LinearGradient(colors: [.cyan, .blue], startPoint: .topLeading,
                                                           endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 21))
                                .shadow(color: .blue.opacity(0.18), radius: 10, y: 5)
                                .accessibilityHidden(true)
                            Text("SoSoRemote").font(.largeTitle.bold())
                            Text(register ? "只需注册一次，其他设备用同一账号登录" : "登录同一账号，随时连接你的 Mac")
                                .foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                        access
                    }
                    .frame(maxWidth: 356)
                    .padding(.horizontal, 24).padding(.vertical, 28)
                    .frame(maxWidth: .infinity, minHeight: bounds.size.height)
                }
            }
            .background(Color.blue.opacity(0.025))
            #endif
        }
        .task(id: check) {
            guard register, let endpoint = DirectoryClient.internetPreset else { return }
            let result = try? await DirectoryClient(endpoint: endpoint).checkService()
            guard register, !Task.isCancelled else { return }
            policy = result?.registration
            probing = false
        }
    }

    @ViewBuilder private var access: some View {
        if account.needsServiceChange {
            VStack(spacing: 14) {
                Text(account.needsNewIdentity ? "请重新登录一次" : "旧版登录属于其他服务").font(.headline)
                Text(account.needsNewIdentity
                     ? "旧版保存的设备身份与本版不兼容。请清除本机旧登录，再用原账号登录并检查远控设置。"
                     : "请先清除这台设备上的旧登录，再登录当前服务。旧账号和其他设备将保留。")
                Button("清除本机旧登录") { confirmChange = true }
                    .buttonStyle(.bordered)
                    .confirmationDialog("清除这台设备上的旧登录？", isPresented: $confirmChange) {
                        Button("清除旧登录", role: .destructive) { account.forgetPreviousService() }
                    }
            }
        } else if DirectoryClient.internetPreset == nil {
            Text("安装包缺少服务地址，请重新安装互联网版。")
        } else {
            credentials
        }
        if let message = account.message {
            Label(message, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
        }
    }

    private var credentials: some View {
        VStack(spacing: 16) {
            if !register || policy != "closed" {
                VStack(spacing: 10) {
                    TextField("用户名", text: $username)
                        .textContentType(.username).focused($focus, equals: .name)
                        .submitLabel(.next).onSubmit { focus = .password }
                        .accessibilityIdentifier("internet.username")
                        #if os(iOS)
                        .modifier(MobileLoginField(symbol:"person",focused:focus == .name))
                        #endif
                    SecureField("密码", text: $password)
                        .textContentType(register ? .newPassword : .password).focused($focus, equals: .password)
                        .submitLabel(needsCode ? .next : .go)
                        .onSubmit { if needsCode { focus = .invitation } else { submit() } }
                        .accessibilityIdentifier("internet.password")
                        #if os(iOS)
                        .modifier(MobileLoginField(symbol:"lock",focused:focus == .password))
                        #endif
                    if register && !probing && policy != "open" {
                        SecureField(needsCode ? "一次性邀请码" : "邀请码（按需填写）", text: $invitation)
                            .focused($focus, equals: .invitation).submitLabel(.go).onSubmit(submit)
                            .accessibilityIdentifier("internet.invitation")
                            #if os(iOS)
                            .modifier(MobileLoginField(symbol:"ticket",focused:focus == .invitation))
                            #endif
                    }
                }
                .textFieldStyle(.roundedBorder).controlSize(.large).autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                if password.utf16.count > 256 { Text("密码过长，最多 256 个字符。").foregroundStyle(.red) }
            }
            if register {
                Group {
                    if probing { ProgressView("正在检查注册方式…").controlSize(.small) }
                    else if needsCode { Text("请向服务管理员索取邀请码。已有账号直接登录，无需再填。") }
                    else if policy == "closed" { Text("当前暂停新注册，已有账号仍可登录。") }
                    else if policy == nil {
                        HStack {
                            Text("暂时无法确认注册方式。")
                            Button("重新检查") { probing = true; check += 1 }
                        }
                    }
                }.font(.callout).foregroundStyle(.secondary)
            }
            if !register || policy != "closed" {
                Button(action: submit) {
                    Text(account.busy ? "请稍候…" : register ? "注册并登录" : "登录")
                        .fontWeight(.semibold).frame(maxWidth: .infinity).padding(.vertical, 3)
                }
                .buttonStyle(.borderedProminent)
                #if os(iOS)
                .buttonBorderShape(.roundedRectangle(radius:16)).controlSize(.extraLarge)
                #else
                .controlSize(.large)
                #endif
                .disabled(!valid)
                .accessibilityIdentifier("internet.submit")
            }
            Button(register ? "已有账号，直接登录" : "创建账号") {
                password = ""
                invitation = ""
                account.message = nil
                register.toggle()
                probing = register
                policy = nil
                check += 1
                focus = nil
            }
            .buttonStyle(.plain).foregroundStyle(Color.accentColor)
            .accessibilityIdentifier("internet.switch")
            Label("登录后自动添加这台设备", systemImage: "checkmark.shield")
                .font(.caption).foregroundStyle(.secondary)
        }.disabled(account.busy || !account.storageAvailable)
    }

    private func submit() {
        guard valid, let address = DirectoryClient.internetPreset?.absoluteString else { return }
        let user = name, secret = password, creating = register
        let invite = creating && !code.isEmpty && policy != "open" ? code : nil
        focus = nil
        account.message = nil
        Task {
            await account.signIn(server: address, email: user, password: secret, register: creating, invitation: invite)
            if account.login != nil { password = ""; invitation = "" }
        }
    }
}

extension InternetDeviceState {
    var title: String {
        switch self {
        case .local: "本机"
        case .ready: "可连接"
        case .controller: "仅控制端"
        case .disabled: "未启用远控"
        case .busy: "使用中"
        case .preparing: "正在准备"
        case .unsupported: "需要更新"
        case .offline: "离线"
        case .unknown: "状态待确认"
        }
    }

    func help(for device: AccountDevice) -> String {
        let name = "「" + device.name + "」"
        switch self {
        case .local: return "这是你正在使用的设备。请在另一台 Mac 上登录同一账号，并点「启用远控」。"
        case .ready: return "点「进入桌面」连接" + name + "。"
        case .controller: return name + "可以控制 Mac，暂不支持作为被控端。"
        case .disabled: return "请在" + name + "的本机卡片上点「启用远控」，按提示完成授权。"
        case .busy: return name + "正在接受其他设备控制。结束那次连接后即可进入。"
        case .preparing: return name + "正在准备连接。若长时间没有变化，请在这台 Mac 上检查远控授权和网络。"
        case .unsupported: return "请确认" + name + "已安装新版互联网客户端，且账号服务支持加密中继。"
        case .offline: return "请唤醒" + name + "并打开 SoSoRemote，检查网络并登录同一账号。"
        case .unknown: return "暂时无法确认设备状态。请检查本机网络，应用会自动重试。"
        }
    }
}

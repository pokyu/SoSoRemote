#if os(iOS)
import MobileAssist
import OpenScreensCore
import SwiftUI

struct PhoneSection: View {
    let assistance: PhoneAssistance
    let devices: [AccountDevice]
    let local: UUID
    let filtering: Bool
    let showAll: Bool
    let rename: (AccountDevice) -> Void
    @Environment(\.dynamicTypeSize) private var type
    @State private var expanded = false

    private var others: [AccountDevice] { devices.filter { $0.id != local } }
    private func online(_ d:AccountDevice) -> AssistPeer? {
        assistance.peers.first { $0.id == d.id && $0.label == d.platformName }
    }
    private var reachable: [AccountDevice] { others.filter { online($0) != nil } }
    private var remainder: [AccountDevice] { devices.filter { $0.id == local || online($0) == nil } }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack(spacing:8) {
                Label("手机协助",systemImage:"ipad.and.iphone").font(.headline)
                Spacer()
                switch assistance.availability {
                case .connecting: ProgressView().controlSize(.small).accessibilityLabel("正在连接手机协助")
                case .unavailable:
                    Button("重新连接",systemImage:"arrow.clockwise") { assistance.retry += 1 }
                        .font(.subheadline).accessibilityIdentifier("phone.retry")
                case .ready:
                    if !reachable.isEmpty {
                        Text(String(reachable.count)+" 台在线").foregroundStyle(.secondary).font(.subheadline)
                    }
                case .otherWindow: EmptyView()
                }
            }
            if !reachable.isEmpty {
                LazyVGrid(columns:[GridItem(.adaptive(minimum:type.isAccessibilitySize ? 360 : 272,maximum:540),spacing:14)],
                          alignment:.leading,spacing:12) {
                    ForEach(reachable) { device in
                        if let target = online(device) {
                            mobileCard(device,target:target)
                        }
                    }
                }
                Text("每次协助由对方确认。公网直连时双方可见公网地址，直连不通会自动使用加密中继。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if !filtering {
                Text(help).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            if !remainder.isEmpty {
                if !showAll && !filtering && !others.isEmpty {
                    Button { expanded.toggle() } label: {
                        HStack {
                            Text("本机与其他设备")
                            Text(String(remainder.count)).monospacedDigit()
                            Spacer()
                            Image(systemName:expanded ? "chevron.up" : "chevron.down").imageScale(.small)
                        }.font(.subheadline).foregroundStyle(.secondary).contentShape(Rectangle()).frame(minHeight:44)
                    }.buttonStyle(.plain)
                }
                if showAll || expanded || filtering || others.isEmpty {
                    VStack(spacing:0) {
                        ForEach(remainder) { d in
                            if d.id != remainder.first?.id { Divider().padding(.leading,44) }
                            HStack(spacing:10) {
                                Image(systemName:symbol(d)).frame(width:28).foregroundStyle(.secondary)
                                VStack(alignment:.leading,spacing:3) {
                                    Text(d.name).font(.subheadline.weight(.medium)).lineLimit(2).truncationMode(.middle)
                                    Text(d.platformName+" · "+String(d.displayCode.prefix(6))+" · "+status(d))
                                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                }
                                Spacer(minLength:0)
                                renameButton(d)
                            }.padding(.vertical,9)
                        }
                    }.padding(.leading,12).padding(.trailing,4)
                        .background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:18))
                }
            }
        }
    }

    private var help: String {
        switch assistance.availability {
        case .ready: return "在另一台手机或平板上登录同一账号。经对方同意，可操作 Android 或观看 iPhone 和 iPad 的屏幕。"
        case .unavailable: return "暂时无法连接手机协助。请检查互联网连接或稍后重试。"
        case .connecting: return "正在查找同一账号下的手机和平板…"
        case .otherWindow: return "手机协助已在另一个窗口打开。"
        }
    }
    private func status(_ device: AccountDevice) -> String {
        if device.id == local { return "本机" }
        return assistance.availability == .ready ? "未打开协助" : "状态待确认"
    }
    private func symbol(_ device: AccountDevice) -> String {
        device.isAndroid ? "rectangle.portrait" : device.platform == .iPad ? "ipad" : "iphone"
    }
    private func renameButton(_ d: AccountDevice) -> some View {
        Button { rename(d) } label: { Image(systemName:"pencil").frame(width:44,height:44) }
            .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("重命名 "+d.name)
    }
    private func mobileCard(_ device:AccountDevice,target:AssistPeer) -> some View {
        let unavailable = target.busy == true
        return VStack(alignment:.leading,spacing:14) {
            HStack(spacing:12) {
                PhoneSymbol(android:target.isAndroid,symbol:symbol(device),size:50)
                VStack(alignment:.leading,spacing:4) {
                    Text(device.name).font(.headline).lineLimit(2).truncationMode(.middle)
                    Text(target.label+" · "+target.code).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer(minLength:0)
                renameButton(device)
            }
            if unavailable {
                Label("协助中",systemImage:"clock").font(.subheadline).frame(maxWidth:.infinity,minHeight:44)
                    .foregroundStyle(.secondary)
            } else {
                let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(spacing:10)) : AnyLayout(HStackLayout(spacing:10))
                layout {
                    Button { assistance.request(device,operate:false) } label: {
                        Text("查看屏幕").frame(maxWidth:.infinity,minHeight:32)
                    }.buttonStyle(.bordered)
                        .accessibilityLabel("查看 "+target.displayName+" 的屏幕")
                        .accessibilityIdentifier("phone.view."+target.code)
                    if target.isAndroid {
                        Button { assistance.request(device,operate:true) } label: {
                            Text("请求操作").frame(maxWidth:.infinity,minHeight:32)
                        }.buttonStyle(.borderedProminent)
                            .accessibilityLabel("请求操作 "+target.displayName)
                            .accessibilityIdentifier("phone.control."+target.code)
                    } else {
                        Text("由对方操作").font(.footnote).foregroundStyle(.secondary).frame(maxWidth:.infinity)
                    }
                }.font(.subheadline.weight(.semibold)).buttonBorderShape(.roundedRectangle(radius:14))
            }
        }.padding(16)
            .background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:22))
    }
}

struct PhoneSymbol: View {
    let android: Bool
    let symbol: String
    let size: CGFloat
    var body: some View {
        Image(systemName:symbol).font(.system(size:size*0.53,weight:.medium))
            .foregroundStyle(.white).frame(width:size,height:size)
            .background(LinearGradient(colors:android ?
                [Color(red:0.2,green:0.74,blue:0.64),Color(red:0.02,green:0.43,blue:0.50)] :
                [Color(red:0.33,green:0.67,blue:1),Color(red:0.24,green:0.30,blue:0.79)],
                startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:size*0.31,style:.continuous))
            .accessibilityHidden(true)
    }
}
#endif

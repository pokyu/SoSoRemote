#if os(iOS)
import SwiftUI
import OpenScreensCore

extension InternetDeviceState {
    var mobileTint: Color {
        switch self {
        case .ready: .green
        case .busy, .preparing, .unknown: .orange
        case .local, .controller: .blue
        default: .secondary
        }
    }
}

struct MobileComputerCard<Options: View>: View {
    let device: AccountDevice
    let state: InternetDeviceState
    let isFavorite: Bool
    let isRecent: Bool
    let list: Bool
    let open: () -> Void
    let watch: () -> Void
    let toggleFavorite: () -> Void
    @ViewBuilder let options: () -> Options
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.colorScheme) private var scheme

    private var action: String { state == .ready ? "进入桌面" : "查看原因" }
    private var variant: Int {
        if state == .offline || state == .unknown { return 3 }
        if state == .disabled || state == .unsupported { return 1 }
        return device.id.uuid.0.isMultiple(of:2) ? 0 : 2
    }
    private var subtitle: String {
        if state == .offline, let seen = device.lastSeenAt {
            return "上次在线 " + seen.formatted(.dateTime.month(.defaultDigits).day().hour().minute().locale(Locale(identifier:"zh_CN")))
        }
        return (isRecent ? "上次连接 · " : "Mac · ") + device.displayCode
    }

    var body: some View {
        Group {
            if list && !type.isAccessibilitySize {
                HStack(spacing:0) {
                    mainButton
                    star
                    more
                }.padding(.trailing,6)
            } else {
                mainButton.overlay(alignment:.topTrailing) {
                    HStack(spacing:0) {
                        if state == .ready && !type.isAccessibilitySize {
                            Button(action:watch) {
                                Image(systemName:"eye").frame(width:44,height:44).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .accessibilityLabel("仅观看 " + device.name)
                                .accessibilityIdentifier("internet.watch." + device.displayCode)
                        }
                        star
                        more
                    }
                        .foregroundStyle(Color.primary)
                        .padding(4)
                }
            }
        }
        .background(Color(uiColor:.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius:list ? 18 : 22,style:.continuous))
        .overlay {
            RoundedRectangle(cornerRadius:list ? 18 : 22,style:.continuous)
                .strokeBorder(.primary.opacity(scheme == .dark ? 0.11 : 0.055))
                .allowsHitTesting(false)
        }
        .shadow(color:Color.black.opacity(scheme == .dark ? 0 : 0.035),radius:9,y:4)
    }

    private var mainButton: some View {
        Button(action:open) {
            Group {
                if list && !type.isAccessibilitySize {
                    HStack(spacing:13) {
                        MobileDisplay(variant:variant).frame(width:66,height:44)
                        VStack(alignment:.leading,spacing:4) {
                            title
                            HStack(spacing:6) {
                                Circle().fill(state.mobileTint).frame(width:7,height:7)
                                Text(state.title).lineLimit(1)
                                if isRecent { Text("· 上次连接").lineLimit(1) }
                            }.font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength:0)
                        Image(systemName:state == .ready ? "arrow.up.right.circle.fill" : "info.circle")
                            .font(.title2).foregroundStyle(state == .ready ? Color.accentColor : Color.secondary)
                    }.padding(.vertical,16).padding(.leading,14).padding(.trailing,4)
                } else {
                    VStack(spacing:0) {
                        artwork
                        ViewThatFits(in:.horizontal) {
                            HStack(spacing:8) {
                                description.frame(minWidth:105)
                                Spacer(minLength:0)
                                callToAction.fixedSize(horizontal:true,vertical:false)
                            }
                            VStack(alignment:.leading,spacing:10) {
                                description.frame(maxWidth:.infinity,alignment:.leading)
                                callToAction
                            }
                        }.padding(.horizontal,15).padding(.vertical,12)
                    }
                }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(device.name)，\(state.title)，\(action)")
        .accessibilityValue(subtitle)
        .accessibilityIdentifier("internet.device." + device.displayCode)
    }

    private var title: some View {
        Text(device.name).font(.headline).lineLimit(type.isAccessibilitySize ? 3 : 1)
            .truncationMode(.middle).foregroundStyle(.primary)
    }
    private var description: some View {
        VStack(alignment:.leading,spacing:5) {
            title
            Text(subtitle).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                .lineLimit(type.isAccessibilitySize ? 3 : 1)
        }
    }
    private var callToAction: some View {
        Text(action).font(.subheadline.weight(.semibold))
            .padding(.horizontal,15).frame(minHeight:42)
            .foregroundStyle(state == .ready ? Color.white : Color.accentColor)
            .background(state == .ready ? Color.accentColor : Color.accentColor.opacity(0.1),in:Capsule())
    }

    private var artwork: some View {
        let sky: Color = switch variant {
        case 1: .purple
        case 2: .teal
        case 3: .gray
        default: .blue
        }
        return ZStack {
            LinearGradient(colors:[sky.opacity(0.12),sky.opacity(0.27)],startPoint:.topLeading,endPoint:.bottomTrailing)
            RadialGradient(colors:[.white.opacity(scheme == .dark ? 0.08 : 0.5),.clear],center:.bottom,
                           startRadius:0,endRadius:160)
            GeometryReader { geometry in
                MobileDisplay(variant:variant)
                    .padding(.top,geometry.size.width < 358 ? 47 : 30).padding(.bottom,13)
            }
        }
        .frame(maxWidth:.infinity).frame(height:159)
        .overlay(alignment:.topLeading) {
            HStack(spacing:6) {
                Circle().fill(state.mobileTint).frame(width:7,height:7)
                Text(state.title).font(.caption.weight(.semibold)).lineLimit(1).dynamicTypeSize(...DynamicTypeSize.xLarge)
            }
            .padding(.horizontal,10).padding(.vertical,6)
            .background(.regularMaterial,in:Capsule())
            .padding(13)
        }
    }

    private var star: some View {
        Button(action:toggleFavorite) {
            Image(systemName:isFavorite ? "star.fill" : "star")
                .foregroundStyle(isFavorite ? Color.orange : Color.primary.opacity(0.72))
                .contentTransition(.symbolEffect(.replace))
                .frame(width:44,height:44).contentShape(Rectangle())
        }.buttonStyle(.plain)
        .accessibilityLabel((isFavorite ? "取消收藏 " : "收藏 ") + device.name)
        .accessibilityIdentifier("internet.star." + device.displayCode)
    }
    private var more: some View {
        Menu { options() } label: {
            Image(systemName:"ellipsis").font(.body.weight(.semibold))
                .foregroundStyle(.primary.opacity(0.8))
                .frame(width:44,height:44).contentShape(Rectangle())
        }.buttonStyle(.plain)
        .accessibilityLabel(device.name + " 的更多操作")
        .accessibilityIdentifier("internet.options." + device.displayCode)
    }
}
#endif

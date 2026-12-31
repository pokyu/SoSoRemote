#if os(iOS)
import SwiftUI

/// All artwork is local. A card never takes, stores or invents a screenshot of the user's Mac.
struct MobileLandscape: View {
    let variant: Int

    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            let palette: [UInt32] = switch variant {
            case 1: [0x967FEC, 0xEDADE0, 0xFFD5A0, 0xB580CD, 0x7C58B8, 0x444AA2, 0x252F6F]
            case 2: [0x20A7BA, 0x78E0DC, 0xF8F8B4, 0x51BEB1, 0x258E91, 0x166883, 0x143E68]
            case 3: [0x64799B, 0xA8C5DB, 0xE2E9EF, 0x899FB6, 0x657F9C, 0x425F80, 0x233C56]
            default: [0x3973FA, 0x65CAFF, 0xFFDDB0, 0x5495EE, 0x3864CE, 0x2545A5, 0x142669]
            }
            func color(_ index: Int) -> Color {
                let hex = palette[index]
                return Color(red:Double(hex >> 16)/255, green:Double((hex >> 8) & 255)/255, blue:Double(hex & 255)/255)
            }
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { .init(x:w*x,y:h*y) }
            let bounds = Path(CGRect(origin:.zero,size:size))
            context.fill(bounds,with:.linearGradient(Gradient(colors:[color(0),color(1),color(2)]),
                                                     startPoint:p(0.32,0),endPoint:p(0.45,0.68)))
            context.fill(bounds,with:.radialGradient(Gradient(colors:[.white.opacity(0.52),.clear]),
                                                       center:p(0.67,0.46),startRadius:0,endRadius:h*0.38))
            let sun = p(0.67,0.45)
            context.fill(Path(ellipseIn:CGRect(x:sun.x-h*0.106,y:sun.y-h*0.106,width:h*0.212,height:h*0.212)),
                         with:.color(.white.opacity(0.88)))
            func ridge(_ points: [(CGFloat,CGFloat)], _ index: Int) {
                var path = Path()
                path.move(to:p(0,1))
                path.addLine(to:p(0,points[0].1))
                for x in stride(from:1,to:points.count,by:3) {
                    path.addCurve(to:p(points[x+2].0,points[x+2].1),
                                  control1:p(points[x].0,points[x].1),control2:p(points[x+1].0,points[x+1].1))
                }
                path.addLine(to:p(1,1))
                path.closeSubpath()
                context.fill(path,with:.linearGradient(Gradient(colors:[color(index),color(min(index+1,6))]),
                                                         startPoint:p(0.45,0.42),endPoint:p(0.55,1)))
            }
            ridge([(0,0.53),(0.31,0.71),(0.36,0.32),(0.54,0.49),(0.68,0.61),(0.87,0.54),(1,0.51)],3)
            ridge([(0,0.35),(0.25,0.29),(0.43,0.84),(0.76,0.56),(0.88,0.48),(0.92,0.44),(1,0.44)],4)
            ridge([(0,0.72),(0.29,0.46),(0.45,1.12),(0.74,0.66),(0.86,0.48),(0.93,0.41),(1,0.38)],5)
            ridge([(0,0.68),(0.23,0.59),(0.34,0.91),(0.61,0.86),(0.80,0.81),(0.94,0.60),(1,0.63)],6)
        }
        .accessibilityHidden(true)
    }
}

/// A small display illustration shared by sign-in, the empty state and the computer library.
struct MobileDisplay: View {
    var variant = 0
    var companion = false
    var body: some View {
        GeometryReader { proxy in
            let h = min(proxy.size.height,proxy.size.width/1.54)
            let w = h * 1.39
            ZStack {
                RoundedRectangle(cornerRadius:h*0.02)
                    .fill(LinearGradient(colors:[Color(white:0.56),Color(white:0.92)],startPoint:.top,endPoint:.bottom))
                    .frame(width:w*0.2,height:h*0.21).offset(y:h*0.36)
                Capsule().fill(Color(white:0.92)).frame(width:w*0.37,height:h*0.035).offset(y:h*0.47)
                ZStack {
                    RoundedRectangle(cornerRadius:h*0.075)
                        .fill(LinearGradient(colors:[.white,.gray,.white],startPoint:.topLeading,endPoint:.bottomTrailing))
                    RoundedRectangle(cornerRadius:h*0.07).fill(Color(white:0.08)).padding(h*0.009)
                    MobileLandscape(variant:variant)
                        .clipShape(RoundedRectangle(cornerRadius:h*0.037,style:.continuous)).padding(h*0.045)
                }
                .frame(width:w,height:h*0.805).offset(y:-h*0.095)
                if companion {
                    MobileLandscape(variant:variant)
                        .clipShape(RoundedRectangle(cornerRadius:h*0.046))
                        .padding(h*0.02)
                        .background(Color(white:0.09),in:RoundedRectangle(cornerRadius:h*0.065))
                        .overlay { RoundedRectangle(cornerRadius:h*0.065).stroke(.white.opacity(0.8),lineWidth:1) }
                        .overlay(alignment:.top) {
                            Capsule().fill(.black).frame(width:h*0.095,height:h*0.023).padding(.top,h*0.032)
                        }
                        .frame(width:h*0.31,height:h*0.61)
                        .shadow(color:.black.opacity(0.26),radius:h*0.06,x:-h*0.035,y:h*0.02)
                        .offset(x:w*0.45,y:h*0.20)
                }
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .shadow(color:Color.indigo.opacity(0.22),radius:h*0.09,y:h*0.065)
        }
        .accessibilityHidden(true)
    }
}

struct MobileWelcome<Content: View>: View {
    let register: Bool
    @ViewBuilder let content: () -> Content
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width >= 750 && !type.isAccessibilitySize
            let compact = proxy.size.height < 520
            ScrollView {
                Group {
                    if wide {
                        HStack(spacing:46) {
                            introduction(height:compact ? 105 : 178)
                                .frame(maxWidth:340)
                            content().frame(maxWidth:360)
                        }.frame(maxWidth:800)
                    } else {
                        VStack(spacing:compact ? 15 : 31) {
                            introduction(height:compact ? 0 : min(146,proxy.size.height*0.18))
                            content()
                        }.frame(maxWidth:362)
                    }
                }
                .padding(.horizontal,wide ? 40 : 26).padding(.vertical,compact ? 14 : 32)
                .frame(maxWidth:.infinity,minHeight:proxy.size.height)
            }
            .scrollDismissesKeyboard(.interactively)
            .background {
                ZStack {
                    Color(uiColor:.systemGroupedBackground)
                    RadialGradient(colors:[Color.cyan.opacity(scheme == .dark ? 0.09 : 0.12),.clear],
                                   center:.init(x:wide ? 0.24 : 0.35,y:0.3),startRadius:0,endRadius:440)
                    LinearGradient(colors:[Color.indigo.opacity(0.09),.clear],startPoint:.topTrailing,endPoint:.center)
                }.ignoresSafeArea()
            }
        }
    }

    private func introduction(height: CGFloat) -> some View {
        VStack(spacing:9) {
            if height > 0 {
                MobileDisplay(companion:true).frame(height:height).padding(.bottom,16)
            }
            Text("SoSoRemote").font(.system(.largeTitle,design:.rounded,weight:.bold)).minimumScaleFactor(0.8)
            Text(register ? "创建账号后，用同一账号登录其他设备" : "登录同一账号，控制 Mac 或协助手机和平板")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }
}

struct MobileLoginField: ViewModifier {
    let symbol: String
    let focused: Bool
    func body(content: Content) -> some View {
        HStack(spacing:12) {
            Image(systemName:symbol).frame(width:22)
                .foregroundStyle(focused ? Color.accentColor : Color.secondary)
                .accessibilityHidden(true)
            content.textFieldStyle(.plain).frame(minHeight:52)
        }
        .padding(.horizontal,16)
        .background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:16))
        .overlay {
            RoundedRectangle(cornerRadius:16).stroke(focused ? Color.accentColor : Color.primary.opacity(0.055),
                                                   lineWidth:focused ? 1.5 : 1).allowsHitTesting(false)
        }
    }
}
#endif

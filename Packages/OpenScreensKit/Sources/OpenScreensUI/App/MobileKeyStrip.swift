#if os(iOS)
import SwiftUI

/// Every action is a complete down/up pair, never a modifier left pressed on
/// the host. The actual Mac shortcuts are the same as the external keyboard.
struct MobileKeyAction: Identifiable {
    let title: String
    let code: Int
    let flags: UInt64
    let label: String
    var id: String { title }

    init(_ title: String, _ code: Int, _ label: String, _ flags: UInt64 = 0) {
        self.title = title
        self.code = code
        self.flags = flags
        self.label = label
    }

    static let shortcuts = [
        Self("⌘S",1,"保存 ⌘S",0x100000),
        Self("⌘C",8,"在远程 Mac 复制",0x100000),
        Self("⌘V",9,"粘贴远程 Mac 的剪贴板",0x100000),
        Self("⌘Z",6,"撤销 ⌘Z",0x100000),
        Self("⇧⌘Z",6,"重做 ⇧⌘Z",0x120000),
        Self("⌘A",0,"全选 ⌘A",0x100000),
        Self("⌘X",7,"剪切 ⌘X",0x100000),
        Self("⌘F",3,"查找 ⌘F",0x100000)
    ]
    static let navigation = [
        Self("←",123,"左方向键"), Self("→",124,"右方向键"),
        Self("↑",126,"上方向键"), Self("↓",125,"下方向键"),
        Self("Esc",53,"Esc"), Self("Tab",48,"Tab"),
        Self("⇧Tab",48,"反向切换",0x20000), Self("↩",36,"回车"),
        Self("⌫",51,"退格"), Self("⌦",117,"向前删除"),
        Self("Home",115,"Home"), Self("End",119,"End"), Self("PgUp",116,"上一页"), Self("PgDn",121,"下一页")
    ]
    static let functions = [122,120,99,118,96,97,98,100,101,109,103,111].enumerated().map {
        Self("F\($0.offset+1)",$0.element,"F\($0.offset+1)")
    }
    static let common = [navigation[0],navigation[1],navigation[2],navigation[3],shortcuts[0],
                         shortcuts[1],shortcuts[2],shortcuts[3],navigation[4],navigation[5],navigation[7],navigation[8]]
}

private enum KeyPage: String, CaseIterable {
    case common = "常用", edit = "编辑", navigation = "导航", function = "功能键"
    var keys: [MobileKeyAction] {
        switch self {
        case .common: MobileKeyAction.common
        case .edit: MobileKeyAction.shortcuts
        case .navigation: MobileKeyAction.navigation
        case .function: MobileKeyAction.functions
        }
    }
}

struct MobileKeyStrip: View {
    let canvas: TouchDesktop
    @State private var page = KeyPage.common

    var body: some View {
        HStack(spacing:6) {
            Menu {
                Picker("按键分区",selection:$page) {
                    ForEach(KeyPage.allCases,id:\.self) { item in
                        Text(item.rawValue).tag(item)
                    }
                }.pickerStyle(.inline)
            } label: {
                HStack(spacing:4) {
                    Text(page.rawValue)
                    Image(systemName:"chevron.down").font(.caption2)
                }.font(.footnote.weight(.semibold)).lineLimit(1)
                    .padding(.horizontal,10).frame(minHeight:40)
                    .background(.blue.opacity(0.2),in:RoundedRectangle(cornerRadius:11))
            }.foregroundStyle(.cyan).accessibilityLabel("按键分区")
            ScrollView(.horizontal) {
                HStack(spacing:5) {
                    ForEach(page.keys) { key in
                        Button { canvas.key(key.code,flags:key.flags) } label: {
                            Group {
                                if key.code == 36 { Image(systemName:"return") }
                                else { Text(key.title) }
                            }.font(.system(.subheadline,design:.rounded,weight:.semibold))
                                .lineLimit(1).padding(.horizontal,8)
                                .frame(minWidth:44,minHeight:40)
                                .background(.white.opacity(0.105),in:RoundedRectangle(cornerRadius:10))
                                .frame(minHeight:44).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityLabel(key.label)
                            .accessibilityIdentifier("internet.key." + key.title)
                    }
                }
            }.id(page).scrollIndicators(.hidden)
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .frame(height:50)
        .padding(.horizontal,10)
        .background(Color(white:0.08))
    }
}
#endif

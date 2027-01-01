#if os(macOS)
import AppKit
import SwiftUI

// Only the device library installs this bridge. Keep SwiftUI's window delegate.
struct LibraryStatusBridge: NSViewRepresentable {
    @Environment(\.openWindow) private var openWindow
    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { NativeHostIndicator.shared.attach(window) }
        }
    }
    func makeNSView(context:Context) -> Anchor {
        NativeHostIndicator.shared.reopen = { openWindow(id:WindowID.library) }
        return Anchor()
    }
    func updateNSView(_ view:Anchor,context:Context) {}
}

@MainActor final class NativeHostIndicator: NSObject {
    static let shared = NativeHostIndicator()
    static let settingsRequest = Notification.Name("SoSoRemote.showAccount")
    static let connectRequest = Notification.Name("SoSoRemote.connectAccountDevice")
    struct Target: Equatable {
        let epoch: UUID
        let id: UUID
        let name: String
    }
    var available: (() -> [Target])?
    private weak var library: NSWindow?
    private var hiding = false
    var reopen: (() -> Void)?
    private let item = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)

    private override init() {
        super.init()
        let button = item.button
        button?.target = self
        button?.action = #selector(clicked)
        button?.sendAction(on:[.leftMouseUp,.rightMouseUp])
        show(false)
    }

    func attach(_ window:NSWindow) {
        if library !== window {
            NotificationCenter.default.removeObserver(self)
            library = window
            NotificationCenter.default.addObserver(self,selector:#selector(minimized(_:)),
                name:NSWindow.willMiniaturizeNotification,object:window)
            NotificationCenter.default.addObserver(self,selector:#selector(restored(_:)),
                name:NSWindow.didDeminiaturizeNotification,object:window)
        }
        for kind in [NSWindow.ButtonType.closeButton,.miniaturizeButton] {
            let button = window.standardWindowButton(kind)
            button?.target = self
            button?.action = #selector(hideLibrary)
        }
    }

    func show(_ enabled:Bool) {
        let button = item.button
        button?.image = NSImage(systemSymbolName:enabled ? "record.circle.fill" : "desktopcomputer",
                                accessibilityDescription:"SoSoRemote")
        button?.title = enabled ? " 远程控制中" : ""
        button?.contentTintColor = enabled ? .systemRed : nil
        button?.toolTip = enabled ? "正在接受远程控制 · 右键停止访问" : "SoSoRemote · 左键打开设备，右键快捷操作"
    }

    @objc private func clicked() {
        guard let button = item.button else { return }
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            menu().popUp(positioning:nil,at:NSPoint(x:0,y:button.bounds.minY-4),in:button)
        } else { restore() }
    }

    func menu() -> NSMenu {
        let account = DeviceAccount.shared
        let menu = NSMenu()
        func add(_ title:String,_ icon:String,_ action:Selector) {
            let row = menu.addItem(withTitle:title,action:action,keyEquivalent:"")
            row.target = self
            row.image = NSImage(systemSymbolName:icon,accessibilityDescription:nil)
        }
        let state = account.login == nil ? "未登录" : account.relayController != nil ? "正在接受远程控制" :
            account.hostAccess == .waitingForPermission ? "本机远控等待授权" :
            account.publishing ? "本机允许远控" : "仅控制端"
        menu.addItem(withTitle:"SoSoRemote · " + state,action:nil,keyEquivalent:"")
        menu.addItem(.separator())
        add("显示设备","desktopcomputer",#selector(restore))
        if library?.isVisible == true { add("收起主窗口","arrow.up.to.line",#selector(hideLibrary)) }
        if account.login != nil && !AppModel.shared.isLocked {
            let targets = available?() ?? []
            if !targets.isEmpty {
                menu.addItem(.separator())
                menu.addItem(withTitle:"进入桌面",action:nil,keyEquivalent:"")
                for target in targets {
                    let row = menu.addItem(withTitle:target.name,action:#selector(connect(_:)),keyEquivalent:"")
                    row.image = NSImage(systemSymbolName:"arrow.up.right.circle",accessibilityDescription:nil)
                    row.representedObject = target
                    row.target = self
                }
                menu.addItem(.separator())
            }
            add("刷新设备","arrow.clockwise",#selector(refresh))
            add("账号与设置","gearshape",#selector(settings))
        }
        if account.publishing || account.hostAccess == .waitingForPermission {
            menu.addItem(.separator())
            add("停止本机远控","stop.circle",#selector(stop))
        }
        menu.addItem(.separator())
        add("退出 SoSoRemote","power",#selector(quitApp))
        return menu
    }

    @objc private func minimized(_ note:Notification) {
        // Also handle Window > Minimize and Command-M.
        DispatchQueue.main.asyncAfter(deadline:.now()+0.5) { [weak self] in
            guard let window = self?.library, window.isMiniaturized else { return }
            self?.hiding = true
            window.deminiaturize(nil)
            window.orderOut(nil)
        }
    }
    @objc private func restored(_ note:Notification) {
        guard hiding else { return }
        hiding = false
        library?.orderOut(nil)
    }
    @objc private func hideLibrary() { library?.orderOut(nil) }
    @objc private func restore() {
        hiding = false
        NSApp.activate(ignoringOtherApps:true)
        if let library {
            if library.isMiniaturized { library.deminiaturize(nil) }
            library.makeKeyAndOrderFront(nil)
        } else { reopen?() }
    }
    @objc private func connect(_ sender:NSMenuItem) {
        guard let target = sender.representedObject as? Target, !AppModel.shared.isLocked,
              DeviceAccount.shared.login != nil, available?().contains(target) == true else { return }
        restore()
        NotificationCenter.default.post(name:Self.connectRequest,object:target)
    }
    @objc private func settings() {
        restore()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name:Self.settingsRequest,object:nil)
        }
    }
    @objc private func refresh() { Task { await DeviceAccount.shared.retryDeviceAccess() } }
    @objc private func stop() { Task { await DeviceAccount.shared.setPublishing(false) } }
    @objc private func quitApp() { NSApp.terminate(nil) }
}
#endif

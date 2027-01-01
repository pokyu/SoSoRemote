#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat >"$work/Test.swift" <<'SWIFT'
import AppKit
enum WindowID { static let library = "library" }
@MainActor final class AppModel {
    static let shared = AppModel()
    var isLocked = false
}
@MainActor final class DeviceAccount {
    static let shared = DeviceAccount()
    var login: UUID?
    var relayController: UUID?
    enum Access { case disabled, waitingForPermission, enabled }
    var hostAccess: Access = .disabled
    var publishing = false
    func setPublishing(_ enabled:Bool) async {
        publishing = enabled
        hostAccess = enabled ? .enabled : .disabled
    }
    func retryDeviceAccess() async {}
}
@main struct Test {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        DispatchQueue.main.async { test() }
        app.run()
    }
    @MainActor static func test() {
        let window = NSWindow(contentRect:NSRect(x:120,y:120,width:300,height:150),
            styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
        let status = NativeHostIndicator.shared
        status.attach(window)
        status.attach(window)
        window.makeKeyAndOrderFront(nil)
        precondition(status.menu().item(withTitle:"账号与设置") == nil)
        DeviceAccount.shared.login = UUID()
        DeviceAccount.shared.hostAccess = .waitingForPermission
        let paused = status.menu()
        precondition(paused.item(withTitle:"SoSoRemote · 本机远控等待授权") != nil)
        precondition(paused.item(withTitle:"停止本机远控") != nil)
        DeviceAccount.shared.hostAccess = .enabled
        DeviceAccount.shared.publishing = true
        let target = NativeHostIndicator.Target(epoch:UUID(),id:UUID(),name:"Lab Studio")
        status.available = { [target] }
        precondition(status.menu().item(withTitle:target.name) != nil)
        for kind in [NSWindow.ButtonType.closeButton,.miniaturizeButton] {
            window.standardWindowButton(kind)!.performClick(nil)
            precondition(!window.isVisible && !window.isMiniaturized)
            let menu = status.menu()
            menu.performActionForItem(at:menu.indexOfItem(withTitle:"显示设备"))
            precondition(window.isVisible && DeviceAccount.shared.publishing)
        }
        window.miniaturize(nil)
        DispatchQueue.main.asyncAfter(deadline:.now()+1.5) { [window] in
            precondition(!window.isMiniaturized && !window.isVisible,"mini=\(window.isMiniaturized) visible=\(window.isVisible)")
            precondition(status.menu().item(withTitle:"账号与设置") != nil)
            status.show(true)
            AppModel.shared.isLocked = true
            let menu = status.menu()
            precondition(menu.item(withTitle:target.name) == nil)
            precondition(menu.item(withTitle:"账号与设置") == nil)
            menu.performActionForItem(at:menu.indexOfItem(withTitle:"停止本机远控"))
            DispatchQueue.main.asyncAfter(deadline:.now()+0.2) {
                precondition(!DeviceAccount.shared.publishing)
                print("PASS: close, minimize, restore, lock and stop")
                exit(0)
            }
        }
    }
}
SWIFT
xcrun swiftc -swift-version 6 Packages/OpenScreensKit/Sources/OpenScreensUI/App/LibraryStatus+macOS.swift "$work/Test.swift" -o "$work/check"
"$work/check"

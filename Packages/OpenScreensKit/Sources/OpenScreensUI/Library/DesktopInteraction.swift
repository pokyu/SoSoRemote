import Foundation
#if !SOSO_DESKTOP_LAB
import OpenScreensCore
#endif

/// Each transport attempt owns a new queue. Retire unsent operating events on
/// focus loss or pause, but always forward the release so held keys cannot stick.
@MainActor final class DesktopInputQueue {
    @MainActor final class Item {
        let epoch: UInt64
        var event: DesktopInput?
        init(_ epoch:UInt64, _ event:DesktopInput) { self.epoch = epoch; self.event = event }
    }
    private let buffer = AsyncStream<Item>.makeStream(bufferingPolicy:.bufferingOldest(512))
    private var epoch: UInt64 = 0
    private var latestMove: Item?
    private var active = false
    private(set) var viewing = false
    private var failed = false
    var onInterrupt: (() -> Void)?
    var stream: AsyncStream<Item> { buffer.stream }
    var canOperate: Bool { active && !viewing && !failed }

    func activate() { active = true }
    func setViewing(_ value: Bool) {
        guard value != viewing else { return }
        viewing = value
        if value { emit(.init(.release)) }
    }
    func finish() {
        active = false
        onInterrupt?()
        onInterrupt = nil
        buffer.continuation.finish()
    }

    func emit(_ event: DesktopInput) {
        guard !failed else { return }
        if event.kind == .release {
            onInterrupt?()
            epoch &+= 1
            latestMove = nil
        } else {
            guard canOperate else { return }
            if event.kind == .move, let latestMove { latestMove.event = event; return }
            // A click or drag carries a new position. Wheel events instead need
            // the prior pointer location to scroll the intended window.
            if [.down,.up,.drag].contains(event.kind) { latestMove?.event = nil }
            latestMove = nil
        }
        let item = Item(epoch,event)
        if event.kind == .move { latestMove = item }
        if case .dropped = buffer.continuation.yield(item) {
            failed = true
            finish()
        }
    }

    func next(_ item: Item) -> DesktopInput? {
        if latestMove === item { latestMove = nil }
        guard !failed, let event = item.event, event.kind == .release || (epoch == item.epoch && !viewing)
        else { return nil }
        return event
    }
}

/// One-way Unicode input. Mac IME commits and explicit pastes are bounded
/// single lines. Neither reads a clipboard in the background.
enum DesktopText {
    enum Issue: LocalizedError {
        case empty, tooLong, nonPrinting
        var errorDescription: String? {
            switch self {
            case .empty: "剪贴板中没有可输入的文字。"
            case .tooLong: "文字过长。请分段粘贴，每次最多 1024 个 UTF-16 单元。"
            case .nonPrinting: "仅支持粘贴单行纯文本，请去掉换行、制表符或过长的组合字符。"
            }
        }
    }
    // The local input method already resolved the text. Preserve its committed characters,
    // regardless of which keyboard layout the remote Mac happens to be using.
    static func committed(_ text:String) -> [DesktopInput] {
        var output = [DesktopInput]()
        for c in text {
            if c.isNewline { output += DesktopInput.tap(36) }
            else if c == "\t" { output += DesktopInput.tap(48) }
            else if c.utf16.count <= 20 {
                var event = DesktopInput(.keyDown,code:255)
                event.characters = String(c)
                output.append(event)
            }
        }
        return output
    }

    static func packets(_ text: String) throws -> [DesktopInput] {
        guard !text.isEmpty else { throw Issue.empty }
        guard text.utf16.prefix(1025).count <= 1024 else { throw Issue.tooLong }
        var output: [DesktopInput] = []
        var chunk = ""
        func flush() {
            guard !chunk.isEmpty else { return }
            var event = DesktopInput(.keyDown,code:255)
            event.characters = chunk
            output.append(event)
            chunk = ""
        }
        for character in text {
            let length = character.utf16.count
            guard length <= 20, !character.isNewline,
                  !character.unicodeScalars.contains(where:{ $0.properties.generalCategory == .control }) else {
                throw Issue.nonPrinting
            }
            if chunk.utf16.count + length > 20 { flush() }
            chunk.append(character)
        }
        flush()
        return output
    }
}

enum DesktopRecovery {
    static func canRetry(_ error: Error) -> Bool {
        switch error {
        case let e as URLError:
            return [.networkConnectionLost,.cannotConnectToHost,.cannotFindHost,.dnsLookupFailed,
                    .notConnectedToInternet,.timedOut].contains(e.code)
        case DirectoryClient.Failure.status(let code): return [502,503,504].contains(code)
        default: return false
        }
    }
    static func reason(_ error: Error) -> String {
        switch error {
        case DirectoryClient.Failure.status(401): return "登录已失效，请返回设备列表重新登录。"
        case DirectoryClient.Failure.status(403), URLError.userAuthenticationRequired:
            return "访问未获允许。请在被控 Mac 的设备菜单中检查信任状态。"
        case DirectoryClient.Failure.status(404), URLError.resourceUnavailable:
            return "这台 Mac 已离线或停止远控，请检查被控端后重新连接。"
        case DirectoryClient.Failure.status(409):
            return "这台 Mac 正在使用或准备连接，稍后可以重试。"
        case DirectoryClient.Failure.status(429):
            return "连接请求过于频繁，请稍后重试。"
        case URLError.cannotDecodeContentData:
            return "无法显示远程画面。请确认两端均已更新，再重新连接。"
        default:
            return canRetry(error) ? "网络连接中断，请检查两端网络后重试。" : "连接已结束。请确认这台 Mac 已唤醒，且仍允许远控。"
        }
    }
}

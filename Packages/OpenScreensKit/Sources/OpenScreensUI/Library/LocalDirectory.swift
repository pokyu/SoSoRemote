#if os(macOS)
import Foundation
import Observation

/// Development distribution only. The helper listens on loopback and exits
/// when the parent app exits.
@MainActor @Observable
final class LocalDirectory {
    static let shared = LocalDirectory()
    private let runtime: URL
    private let script: URL
    private let database: URL
    private var child: Process?
    private(set) var status = "仅供本机与模拟器测试"
    private(set) var running = false

    init(bundle: Bundle = .main, base: URL = URL.applicationSupportDirectory) {
        runtime = bundle.bundleURL.appendingPathComponent("Contents/Helpers/node")
        script = bundle.bundleURL.appendingPathComponent("Contents/Resources/directory.mjs")
        database = base.appendingPathComponent("dev.pokyu.sosoremote/directory.sqlite")
    }

    var available: Bool {
        FileManager.default.isExecutableFile(atPath: runtime.path)
            && FileManager.default.fileExists(atPath: script.path)
    }

    func start() {
        guard available, child == nil else { return }
        let process = Process()
        let output = Pipe()
        process.executableURL = runtime
        process.arguments = [script.path]
        process.environment = ["DIRECTORY_DB": database.path, "DIRECTORY_PARENT_PID": String(ProcessInfo.processInfo.processIdentifier)]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            Task { @MainActor [weak self] in
                guard let self, self.child === process else { return }
                self.status = "运行中 · 127.0.0.1:8787"
            }
        }
        process.terminationHandler = { [weak self] task in
            output.fileHandleForReading.readabilityHandler = nil
            Task { @MainActor in
                guard let self, self.child === task else { return }
                self.child = nil
                self.running = false
                self.status = task.terminationStatus == 98 ? "端口 8787 已占用，请检查已有服务。" :
                    task.terminationStatus == 0 ? "已停止" : "本地服务异常退出"
            }
        }
        do {
            try FileManager.default.createDirectory(at: database.deletingLastPathComponent(),
                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try process.run()
            child = process
            running = true
            status = "正在启动…"
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            status = "无法启动本地服务"
        }
    }

    func stop() {
        if let child, child.isRunning { child.terminate() }
    }
}
#endif

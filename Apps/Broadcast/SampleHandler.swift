import AVFoundation
import CoreImage
import ImageIO
import MobileAssist
import ReplayKit

/// ReplayKit serializes its sample callbacks. The lock covers the handoff to
/// the asynchronous socket. Never retain a ReplayKit sample beyond the callback.
final class SampleHandler: RPBroadcastSampleHandler, @unchecked Sendable {
    private let state = NSLock()
    private var sender: AssistBroadcast?
    private var session: UUID?
    private var latest: (Data,UInt32)?
    private var pump: Task<Void,Never>?
    private var finished = false
    private var watchdog: Task<Void,Never>?
    private var previous = CGSize.zero
    private var revision: UInt32 = 0
    private var last = ContinuousClock.now - .seconds(1)
    private let context = CIContext(options:[.cacheIntermediates:false])
    private let colors = CGColorSpace(name:CGColorSpace.sRGB)!

    override func broadcastStarted(withSetupInfo setupInfo:[String:NSObject]?) {
        do {
            let permit = try BroadcastPermit.consume()
            let id = permit.session
            let broadcast = try AssistBroadcast(permit)
            state.withLock {
                guard !finished else { broadcast.connection.close(); BroadcastPermit.revoke(id); return }
                session = id
                sender = broadcast
                watchdog = Task { [weak self] in
                    let deadline = ContinuousClock.now + .seconds(900)
                    while !Task.isCancelled {
                        do { try await Task.sleep(for:.milliseconds(250)) } catch { return }
                        guard ContinuousClock.now < deadline else {
                            self?.stop("本次协助已到时。")
                            return
                        }
                        guard BroadcastPermit.approved(id) else {
                            self?.stop("已停止共享。")
                            return
                        }
                    }
                }
                pump = Task { [weak self] in
                    do {
                        let timeout = Task { [weak self] in
                            do { try await Task.sleep(for:.seconds(20)) } catch { return }
                            self?.stop("连接超时，请重新发起协助。")
                        }
                        defer { timeout.cancel() }
                        try await broadcast.start()
                        timeout.cancel()
                        try Task.checkCancellation()
                        let writer = Task { [weak self] in
                            do {
                                while !Task.isCancelled {
                                    guard let self else { return }
                                    guard BroadcastPermit.approved(id) else { stop("已停止共享。"); return }
                                    if let (jpeg,revision) = takeSample() {
                                        try await broadcast.sendJPEG(jpeg,revision:revision)
                                    } else {
                                        try await broadcast.flush()
                                    }
                                    try await Task.sleep(for:.milliseconds(95))
                                }
                            } catch {
                                if !Task.isCancelled { self?.stop("网络中断，已停止共享。") }
                            }
                        }
                        defer { writer.cancel() }
                        try await broadcast.waitForEnd()
                        self?.stop("本次协助已结束。")
                    } catch { self?.stop("对方已断开或共享请求已失效。") }
                }
            }
        } catch { stop("请先打开 SoSoRemote，确认本次手机协助请求。") }
    }
    private func takeSample() -> (Data,UInt32)? {
        state.withLock {
            defer { latest = nil }
            return finished ? nil : latest
        }
    }
    override func broadcastPaused() { stop("共享已暂停。如需继续，请重新发起协助。") }
    override func broadcastResumed() {}
    override func broadcastFinished() { stop(nil) }
    private func stop(_ message:String?) {
        let shouldFinish = state.withLock {
            guard !finished else { return false }
            finished = true
            if let session { BroadcastPermit.revoke(session) }
            session = nil
            latest = nil
            pump?.cancel()
            pump = nil
            watchdog?.cancel()
            watchdog = nil
            sender?.connection.close()
            sender = nil
            return true
        }
        guard shouldFinish, let message else { return }
        finishBroadcastWithError(NSError(domain:"SoSoRemote.Share",code:1,
                                          userInfo:[NSLocalizedDescriptionKey:message]))
    }

    override func processSampleBuffer(_ sampleBuffer:CMSampleBuffer, with sampleBufferType:RPSampleBufferType) {
        guard sampleBufferType == .video, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let now = ContinuousClock.now
        guard now - last >= .milliseconds(100) else { return }
        guard state.withLock({ sender != nil && !finished }) else { return }
        last = now
        let orientation = CMGetAttachment(sampleBuffer,key:RPVideoSampleOrientationKey as CFString,attachmentModeOut:nil) as? NSNumber
        let jpeg: Data? = autoreleasepool {
            let image = CIImage(cvPixelBuffer:buffer).oriented(forExifOrientation:orientation?.int32Value ?? 1)
            let size = image.extent.size
            if previous != size { revision += 1; previous = size }
            let ratio = min(1,1280/max(1,max(size.width,size.height)))
            let output = image.transformed(by:CGAffineTransform(scaleX:ratio,y:ratio))
            for quality in [0.72,0.44] {
                let key = CIImageRepresentationOption(rawValue:kCGImageDestinationLossyCompressionQuality as String)
                if let data = context.jpegRepresentation(of:output,colorSpace:colors,options:[key:quality]),
                   data.count <= AssistCipher.frameLimit - 64 { return data }
            }
            return nil
        }
        if let jpeg {
            state.withLock { if !finished { latest = (jpeg,revision) } }
        }
    }
}

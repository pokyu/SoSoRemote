#if os(macOS) || os(iOS)
import Foundation
import VideoToolbox
import CoreImage
import os

// Each access unit carries its parameter sets and length-prefixed NALs.
// A session consumes access units in order. Only pre-encode captures may be dropped.
public final class DesktopSurface: @unchecked Sendable {
    public let buffer: CVPixelBuffer
    public init(_ buffer: CVPixelBuffer) { self.buffer = buffer }
}

private enum VideoError: Error { case format, codec(OSStatus) }
private func checkVideo(_ status: OSStatus) throws {
    if status != noErr { throw VideoError.codec(status) }
}

#if os(macOS)
final class DesktopVideoEncoder {
    private let session: VTCompressionSession
    let hevc: Bool
    private var index: Int64 = 0
    init(width: Int, height: Int, hevc: Bool, bitrate: Int) throws {
        var encoder: VTCompressionSession?
        let spec = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder:true] as CFDictionary
        try checkVideo(VTCompressionSessionCreate(allocator:nil,width:Int32(width),height:Int32(height),
            codecType:hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,encoderSpecification:spec,
            imageBufferAttributes:nil,compressedDataAllocator:nil,outputCallback:nil,refcon:nil,
            compressionSessionOut:&encoder))
        guard let encoder else { throw VideoError.format }
        session = encoder
        self.hevc = hevc
        try checkVideo(VTSessionSetProperty(encoder,key:kVTCompressionPropertyKey_RealTime,value:kCFBooleanTrue))
        try checkVideo(VTSessionSetProperty(encoder,key:kVTCompressionPropertyKey_AllowFrameReordering,value:kCFBooleanFalse))
        VTSessionSetProperty(encoder,key:kVTCompressionPropertyKey_MaxKeyFrameInterval,value:120 as CFNumber)
        VTSessionSetProperty(encoder,key:kVTCompressionPropertyKey_ExpectedFrameRate,value:60 as CFNumber)
        VTSessionSetProperty(encoder,key:kVTCompressionPropertyKey_MaxFrameDelayCount,value:1 as CFNumber)
        setRate(bitrate)
        try checkVideo(VTCompressionSessionPrepareToEncodeFrames(encoder))
    }
    func setRate(_ rate: Int) {
        VTSessionSetProperty(session,key:kVTCompressionPropertyKey_AverageBitRate,value:rate as CFNumber)
    }
    deinit { VTCompressionSessionInvalidate(session) }

    func encode(_ image: DesktopSurface) throws -> Data {
        let output = OSAllocatedUnfairLock<Data?>(initialState:nil)
        let pts = CMTime(value:index,timescale:60)
        index += 1
        try checkVideo(VTCompressionSessionEncodeFrame(session,imageBuffer:image.buffer,
            presentationTimeStamp:pts,duration:CMTime(value:1,timescale:60),frameProperties:nil,
            infoFlagsOut:nil) { [hevc] status,_,sample in
                guard status == noErr, let sample, let format = sample.formatDescription,
                      let block = sample.dataBuffer else { return }
                var data = Data([hevc ? 2 : 1])
                for i in 0..<(hevc ? 3 : 2) {
                    var bytes: UnsafePointer<UInt8>?
                    var size = 0
                    let result = hevc
                        ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format,parameterSetIndex:i,parameterSetPointerOut:&bytes,parameterSetSizeOut:&size,parameterSetCountOut:nil,nalUnitHeaderLengthOut:nil)
                        : CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format,parameterSetIndex:i,parameterSetPointerOut:&bytes,parameterSetSizeOut:&size,parameterSetCountOut:nil,nalUnitHeaderLengthOut:nil)
                    guard result == noErr, let bytes, (1...4096).contains(size) else { return }
                    data.append(UInt8(size >> 8)); data.append(UInt8(size & 255))
                    data.append(bytes,count:size)
                }
                let size = CMBlockBufferGetDataLength(block)
                guard size > 0, size + data.count <= 4194304 else { return }
                let offset = data.count
                data.count += size
                let result = data.withUnsafeMutableBytes { raw in
                    CMBlockBufferCopyDataBytes(block,atOffset:0,dataLength:size,destination:raw.baseAddress! + offset)
                }
                if result == noErr { output.withLock { [data] in $0 = data } }
            })
        try checkVideo(VTCompressionSessionCompleteFrames(session,untilPresentationTimeStamp:pts))
        guard let data = output.withLock({ $0 }) else { throw VideoError.format }
        return data
    }
}

#endif
public actor DesktopVideoDecoder {
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var config = Data()

    static var capabilities: Int {
        #if SOSO_DESKTOP_LAB
        if ProcessInfo.processInfo.environment["LAB_JPEG"] == "1" { return 0 }
        if ProcessInfo.processInfo.environment["LAB_H264"] == "1" { return 1 }
        #endif
        return VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC) ? 3 : 1
    }
    public init() {}
    private func prepare(_ data: Data) throws -> Int {
        guard let tag = data.first, tag == 1 || tag == 2, data.count <= 4194304 else { throw VideoError.format }
        var offsets = [Int](), sizes = [Int]()
        var cursor = 1
        for _ in 0..<(tag == 2 ? 3 : 2) {
            guard cursor+2 <= data.count else { throw VideoError.format }
            let size = Int(data[cursor])*256 + Int(data[cursor+1])
            cursor += 2
            guard (1...4096).contains(size), cursor+size < data.count else { throw VideoError.format }
            offsets.append(cursor); sizes.append(size); cursor += size
        }
        let header = data.prefix(cursor)
        if header == config { return cursor }
        var desc: CMFormatDescription?
        try data.withUnsafeBytes { raw in
            let base = raw.bindMemory(to:UInt8.self).baseAddress!
            let pointers = offsets.map { base + $0 }
            if tag == 2 {
                try checkVideo(CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator:nil,parameterSetCount:3,
                    parameterSetPointers:pointers,parameterSetSizes:sizes,nalUnitHeaderLength:4,extensions:nil,formatDescriptionOut:&desc))
            } else {
                try checkVideo(CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator:nil,parameterSetCount:2,
                    parameterSetPointers:pointers,parameterSetSizes:sizes,nalUnitHeaderLength:4,formatDescriptionOut:&desc))
            }
        }
        guard let desc else { throw VideoError.format }
        let dim = CMVideoFormatDescriptionGetDimensions(desc)
        guard (1...3840).contains(dim.width), (1...3840).contains(dim.height) else { throw VideoError.format }
        var decoder: VTDecompressionSession?
        let attrs: [CFString:Any] = [kCVPixelBufferMetalCompatibilityKey:true,
            kCVPixelBufferPixelFormatTypeKey:kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        try checkVideo(VTDecompressionSessionCreate(allocator:nil,formatDescription:desc,decoderSpecification:nil,
            imageBufferAttributes:attrs as CFDictionary,outputCallback:nil,decompressionSessionOut:&decoder))
        guard let decoder else { throw VideoError.format }
        VTSessionSetProperty(decoder,key:kVTDecompressionPropertyKey_RealTime,value:kCFBooleanTrue)
        if let session { VTDecompressionSessionInvalidate(session) }
        session = decoder; format = desc; config = Data(header)
        return cursor
    }

    public func decode(_ data: Data) throws -> DesktopSurface {
        let start = try prepare(data)
        guard let session, let format else { throw VideoError.format }
        let size = data.count-start
        var block: CMBlockBuffer?
        try checkVideo(CMBlockBufferCreateWithMemoryBlock(allocator:nil,memoryBlock:nil,blockLength:size,
            blockAllocator:nil,customBlockSource:nil,offsetToData:0,dataLength:size,flags:0,blockBufferOut:&block))
        guard let block else { throw VideoError.format }
        try data.withUnsafeBytes { raw in
            try checkVideo(CMBlockBufferReplaceDataBytes(with:raw.baseAddress!+start,blockBuffer:block,
                offsetIntoDestination:0,dataLength:size))
        }
        var sample: CMSampleBuffer?
        try checkVideo(CMSampleBufferCreateReady(allocator:nil,dataBuffer:block,formatDescription:format,
            sampleCount:1,sampleTimingEntryCount:0,sampleTimingArray:nil,sampleSizeEntryCount:1,
            sampleSizeArray:[size],sampleBufferOut:&sample))
        guard let sample else { throw VideoError.format }
        let output = OSAllocatedUnfairLock<DesktopSurface?>(initialState:nil)
        try checkVideo(VTDecompressionSessionDecodeFrame(session,sampleBuffer:sample,flags:[],
            infoFlagsOut:nil) { status,_,pixel,_,_ in
                if status == noErr, let pixel { let surface = DesktopSurface(pixel); output.withLock { $0 = surface } }
            })
        guard let result = output.withLock({ $0 }) else { throw VideoError.format }
        return result
    }
}
#endif

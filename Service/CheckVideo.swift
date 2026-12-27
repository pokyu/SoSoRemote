import CoreImage
import Foundation

@main struct CheckVideo {
    static func main() async throws {
        let context = CIContext()
        for (width,height,hevc) in [(1920,1080,false),(2560,1440,true),(3840,2160,true)] {
            let decoder = DesktopVideoDecoder()
            let encoder = try DesktopVideoEncoder(width:width,height:height,hevc:hevc,bitrate:24000000)
            var bytes = 0
            let start = ContinuousClock.now
            for i in 0..<30 {
                var buffer: CVPixelBuffer?
                precondition(CVPixelBufferCreate(nil,width,height,kCVPixelFormatType_32BGRA,
                    [kCVPixelBufferIOSurfacePropertiesKey:[:] as [String:Int]] as CFDictionary,&buffer) == 0)
                let rect = CGRect(x:0,y:0,width:width,height:height)
                let patch = CIImage(color:.white).cropped(to:CGRect(x:10+i*16,y:20,width:90,height:90))
                context.render(patch.composited(over:CIImage(color:.black)).cropped(to:rect),to:buffer!)
                let packet = try encoder.encode(DesktopSurface(buffer!))
                bytes += packet.count
                let decoded = try await decoder.decode(packet)
                precondition(CVPixelBufferGetWidth(decoded.buffer) == width)
                CVPixelBufferLockBaseAddress(decoded.buffer,.readOnly)
                let stride = CVPixelBufferGetBytesPerRowOfPlane(decoded.buffer,0)
                let row = CVPixelBufferGetBaseAddressOfPlane(decoded.buffer,0)! + (height-60)*stride
                let signal = row.load(fromByteOffset:40+i*16,as:UInt8.self)
                let background = row.load(fromByteOffset:width-20,as:UInt8.self)
                CVPixelBufferUnlockBaseAddress(decoded.buffer,.readOnly)
                precondition(signal > 190 && background < 50)
            }
            print(hevc ? "HEVC":"H264",width,height,"30 frames",bytes,"bytes",ContinuousClock.now-start)
            do { _ = try await decoder.decode(Data([2,255,255])); fatalError("accepted malformed frame") } catch {}
        }
    }
}

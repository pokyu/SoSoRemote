import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct AssistImage: Sendable {
    public let pixels: CGImage
    public let revision: UInt32
    public let sequence: UInt64
    public let base: UInt64
    /// An Android host marks a window as view-only when it cannot safely accept input.
    public var allowsInput: Bool { revision & (1 << 30) == 0 }
}

/// Decode and composite away from the main thread. The host will only send
/// a patch against an explicitly acknowledged image from this same window.
public actor AssistPixels {
    private var last: AssistImage?
    public init() {}
    public func render(_ record: AssistRecord) throws -> AssistImage {
        let data = record.body
        guard data.count >= 6 else { throw AssistError.size }
        let revision = data.prefix(4).reduce(UInt32.zero) { ($0 << 8) | UInt32($1) }
        guard revision > 0, revision <= Int32.max else { throw AssistError.protocolViolation }
        let marker = data[data.startIndex+4]
        let image: CGImage
        var base = record.number
        if marker == 1 || marker == 2 || marker == 3 {
            let anchor = data.assistInt(5,8)
            // A cumulative tile replaces the union of all regions that may
            // have changed since the anchor, including changes that reverted.
            guard data.count >= 13, let last, last.revision == revision,
                  record.number > last.sequence, anchor > 0,
                  (marker == 3 ? anchor <= last.base : anchor == last.base)
            else { throw AssistError.sequence }
            if marker == 1 {
                guard data.count == 13 else { throw AssistError.size }
                image = last.pixels
                base = last.base
            } else {
                guard data.count > 17 else { throw AssistError.size }
                let x = data.dropFirst(13).prefix(2).reduce(0) { ($0 << 8) | Int($1) }
                let y = data.dropFirst(15).prefix(2).reduce(0) { ($0 << 8) | Int($1) }
                let update = try decode(Data(data.dropFirst(17)))
                let width = last.pixels.width, height = last.pixels.height
                guard x+update.width <= width, y+update.height <= height,
                      let context = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,
                                              space:CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)
                else { throw AssistError.size }
                context.setBlendMode(.copy)
                context.draw(last.pixels,in:CGRect(x:0,y:0,width:width,height:height))
                context.draw(update,in:CGRect(x:x,y:height-y-update.height,width:update.width,height:update.height))
                guard let canvas = context.makeImage() else { throw AssistError.size }
                image = canvas
            }
        } else {
            image = try decode(Data(data.dropFirst(4)))
        }
        let shown = AssistImage(pixels:image,revision:revision,sequence:record.number,base:base)
        last = shown
        return shown
    }

    private func decode(_ data:Data) throws -> CGImage {
        guard !data.isEmpty, data.count <= AssistCipher.frameLimit-64,
              let source = CGImageSourceCreateWithData(data as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),
              let raw = CGImageSourceGetType(source) as String?, raw == UTType.jpeg.identifier || raw == UTType.webP.identifier,
              CGImageSourceGetCount(source) == 1,
              let metadata = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let width = metadata[kCGImagePropertyPixelWidth] as? Int,
              let height = metadata[kCGImagePropertyPixelHeight] as? Int,
              (1...1600).contains(width), (1...1600).contains(height),
              let image = CGImageSourceCreateImageAtIndex(source,0,[kCGImageSourceShouldCacheImmediately:true] as CFDictionary),
              image.width == width, image.height == height else { throw AssistError.size }
        return image
    }
}

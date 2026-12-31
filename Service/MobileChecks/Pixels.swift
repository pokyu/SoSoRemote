import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main struct Pixels {
    static func jpeg(_ width:Int,_ height:Int,red:Bool = false) -> Data {
        let context = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,
                                space:CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red:red ? 1:0,green:0,blue:0,alpha:1)
        context.fill(CGRect(x:0,y:0,width:width,height:height))
        let data = NSMutableData()
        let target = CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil)!
        CGImageDestinationAddImage(target,context.makeImage()!,nil)
        precondition(CGImageDestinationFinalize(target))
        return data as Data
    }

    static func main() async throws {
        let decoder = AssistPixels()
        var sequence: UInt64 = 0
        func frame(_ bytes:Data, revision:UInt32 = 1) -> AssistRecord {
            sequence += 1
            var payload = Data()
            payload.assistAppend(revision)
            payload.append(bytes)
            return AssistRecord(number:sequence,body:payload)
        }
        func rejected(_ packet:AssistRecord) async {
            if (try? await decoder.render(packet)) != nil { preconditionFailure("accepted invalid image") }
        }
        func dependent(_ base:UInt64, _ tile:Data? = nil, x:UInt16 = 4, y:UInt16 = 1) -> Data {
            var data = Data([tile == nil ? 1 : 2])
            data.assistAppend(base)
            if let tile {
                data.assistAppend(x)
                data.assistAppend(y)
                data.append(tile)
            }
            return data
        }
        let full = jpeg(24,48)
        let patch = jpeg(6,8,red:true)
        await rejected(frame(full,revision:0))
        await rejected(frame(full,revision:UInt32.max))
        await rejected(frame(jpeg(1601,5)))
        await rejected(frame(Data([0xff,0xd8,0,0])))
        await rejected(frame(dependent(1)))
        let first = try await decoder.render(frame(full))
        precondition(first.pixels.width == 24 && first.pixels.height == 48 && first.allowsInput)
        let stable = try await decoder.render(frame(dependent(first.sequence)))
        precondition(first.pixels === stable.pixels && stable.base == first.sequence)
        await rejected(frame(dependent(stable.sequence)))
        await rejected(frame(dependent(stable.base)+Data([0])))
        await rejected(frame(dependent(stable.base,patch,x:19)))
        await rejected(frame(dependent(stable.base,patch,y:44)))
        await rejected(frame(dependent(stable.base,patch),revision:2))
        let updated = try await decoder.render(frame(dependent(stable.base,patch)))
        let cg = updated.pixels
        precondition(updated.sequence == updated.base && updated.pixels.width == first.pixels.width)
        let rgba = cg.dataProvider!.data! as Data
        precondition(rgba[cg.bytesPerRow*4 + 6*4] > 200 && rgba[cg.bytesPerRow*40 + 6*4] < 40)
        await rejected(frame(dependent(stable.base)))
        func cumulative(_ base:UInt64) -> AssistRecord {
            var bytes = dependent(base,patch,x:12,y:19)
            bytes[0] = 3
            return frame(bytes)
        }
        await rejected(cumulative(0))
        await rejected(cumulative(updated.base+30))
        let recovered = try await decoder.render(cumulative(first.sequence))
        let merged = recovered.pixels.dataProvider!.data! as Data
        precondition(merged[recovered.pixels.bytesPerRow*21 + 14*4] > 200)
        let rotated = try await decoder.render(frame(jpeg(48,24),revision:(1 << 30)|3))
        precondition(rotated.pixels.height == 24 && !rotated.allowsInput)
        await rejected(frame(dependent(updated.base)))
        print("PASS: full images, static refresh, patch position, stale references, geometry and view-only flag")

        var encoder = BroadcastFrames()
        let start = ContinuousClock.now
        try encoder.offer(full,revision:1)
        let a = try encoder.next(at:start)
        try encoder.offer(full,revision:1)
        let b = try encoder.next(at:start)
        precondition(a != nil && a==b)
        try encoder.offer(patch,revision:2)
        let held = try encoder.next(at:start)
        precondition(held == nil)
        try encoder.acknowledge(1,at:start)
        let drained = try encoder.next(at:start)
        precondition(drained == Data([0,0,0,2])+patch)
        try encoder.acknowledge(3,at:start)
        let idle = try encoder.next(at:start + .seconds(1))
        precondition(idle == nil)
        let pulse = try encoder.next(at:start + .seconds(2))
        precondition(pulse == Data([0,0,0,2])+dependent(3))
        let recovery = try encoder.next(at:start + .seconds(6))
        precondition(recovery == drained)
        do { _ = try encoder.next(at:start + .seconds(20)); preconditionFailure() }
        catch AssistError.sequence {}
        do { try encoder.acknowledge(9,at:start); preconditionFailure() }
        catch AssistError.sequence {}
        print("PASS: newest broadcast frame, silent-screen heartbeat, recovery and acknowledgement deadline")
        for address:UInt32 in [0,0x7f000001,0x0a000001,0xa9fe0102,0xc0a80001,0xac100101,0x64400102,
                              0xc0000205,0xc6120101,0xcb007113,0xe0000001,0xffffffff] {
            precondition(AssistMapping(AssistMapping(address,2048).bytes)==nil)
        }
        precondition(!AssistMapping(0x08080808,443).valid)
        precondition(AssistMapping(0x08080808,2048).valid)
        print("PASS: public-only path selection")
    }
}

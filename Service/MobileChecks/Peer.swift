import Foundation

@main struct Peer {
    static func main() throws {
        func send(_ line:String) { FileHandle.standardOutput.write(Data((line+"\n").utf8)) }
        for mode in ["control","view"] {
            let offer = AssistOffer()
            let id = UUID(), viewer = UUID(), host = UUID()
            send([offer.publicKey,id.uuidString,viewer.uuidString,host.uuidString].joined(separator:" "))
            guard let peer = readLine() else { throw AssistError.peer }
            let cipher = try offer.session(peer:peer,id:id,viewer:viewer,host:host,mode:mode,isHost:mode=="view")
            if mode == "control" {
                guard let line = readLine(), let record = Data(base64Encoded:line) else { throw AssistError.size }
                var corrupt = record
                corrupt[44] ^= 1
                precondition((try? cipher.open(corrupt)) == nil)
                let image = try cipher.open(record)
                precondition(image.number == 1 && image.body == Data(repeating:7,count:AssistCipher.frameLimit-60))
                precondition((try? cipher.open(record)) == nil)
                precondition((try? cipher.seal(Data(repeating:1,count:AssistCipher.gestureLimit))) == nil)
            }
            send(try cipher.seal(Data("手机".utf8)).base64EncodedString())
            precondition(readLine() == "ok")
        }
    }
}

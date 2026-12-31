import Darwin
import Foundation

// This fixture runs the ordinary synchronous exchange on its calling thread.
// It deliberately bypasses discovery in the test, never in the shipping app.
private final class Probe: @unchecked Sendable {
    let keys: AssistCipher
    let hosting: Bool
    var direct = 0, relay = 0, fallback = 0, received = 0, displayed = 0
    var retry: Data?
    var relayed: Data?
    lazy var path: AssistPath = AssistPath(keys:keys.paths,host:hosting) { [unowned self] event in
        self.observe(event)
    }
    func observe(_ event:AssistPath.Event) {
        switch event {
        case .direct(true):
            direct += 1
            if hosting { precondition(path.send(frame(1))) }
        case .direct(false): relay += 1
        case .received(let data):
            precondition(!hosting)
            received += 1
            let record = try! keys.open(data)
            precondition(record.number == received)
            precondition(record.body == Data(repeating:UInt8(received),count:9137+received))
            if received == 1 {
                path.acknowledge(1)
                let gesture = try! keys.seal(Data([3,4,5]))
                precondition(path.send(gesture))
            }
            // Lose the second image acknowledgement, including retries.
        case .displayed(let n):
            precondition(hosting && n==1)
            displayed += 1
            retry = frame(2)
            precondition(path.send(retry!))
        case .fallback: fallback += 1
        case .relay(let data):
            precondition(hosting && relayed == nil)
            relayed = data
        default: preconditionFailure()
        }
    }
    init(_ keys:AssistCipher,hosting:Bool) { self.keys = keys; self.hosting = hosting }
    func frame(_ n:Int) -> Data { try! keys.seal(Data(repeating:UInt8(n),count:9137+n)) }
    func run(_ socket:Int32) {
        path.exchange(socket)
        precondition(direct==1 && relay==1 && !path.send(Data(count:64)))
        if hosting {
            precondition(displayed==1 && received==0 && fallback==1 && retry != nil && retry==relayed)
        } else {
            precondition(displayed==0 && received==2 && fallback==0 && relayed==nil)
        }
    }
}

@main struct PathPeer {
    static func main() throws {
        func send(_ line:String) { FileHandle.standardOutput.write(Data((line+"\n").utf8)) }
        for mode in ["control","view"] {
            let fd = socket(AF_INET,SOCK_DGRAM,0)
            precondition(fd >= 0)
            defer { close(fd) }
            var local = sockaddr_in()
            local.sin_family = sa_family_t(AF_INET)
            local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            local.sin_addr.s_addr = UInt32(0x7f000001).bigEndian
            var length = socklen_t(local.sin_len)
            withUnsafeMutablePointer(to:&local) {
                $0.withMemoryRebound(to:sockaddr.self,capacity:1) { ptr in
                    precondition(bind(fd,ptr,length)==0)
                    precondition(getsockname(fd,ptr,&length)==0)
                }
            }
            let offer = AssistOffer()
            let id = UUID(), viewer = UUID(), host = UUID()
            send([offer.publicKey,id.uuidString,viewer.uuidString,host.uuidString,
                  String(UInt16(bigEndian:local.sin_port))].joined(separator:" "))
            guard let line = readLine(), let remote = readLine() else { throw AssistError.peer }
            let fields = line.components(separatedBy:" ")
            guard fields.count == 2, let port = UInt16(fields[1]) else { throw AssistError.peer }
            let keys = try offer.session(peer:fields[0],id:id,viewer:viewer,host:host,mode:mode,isHost:mode=="view")
            let hint = try keys.paths.openHint(remote)
            precondition(hint == Data([1,1,1,1,8,1]))
            send(try keys.paths.sealHint(Data([8,8,8,8,16,1])))
            local.sin_port = port.bigEndian
            withUnsafePointer(to:&local) {
                $0.withMemoryRebound(to:sockaddr.self,capacity:1) { precondition(connect(fd,$0,length)==0) }
            }
            precondition(fcntl(fd,F_SETFL,O_NONBLOCK)==0)
            Probe(keys,hosting:mode=="view").run(fd)
            precondition(readLine()=="ok")
        }
    }
}

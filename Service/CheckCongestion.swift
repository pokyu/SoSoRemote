import Foundation
@main struct Test {
    static func main() {
        var model = MediaCongestion(maximum:20000000)
        model.route(direct:false)
        var id: UInt64 = 0
        func deliver(_ i: Int,_ extra: Double) {
            let t = Double(i)*0.04
            id += 1
            model.sent(bytes:10000,now:t)
            model.feedback(id:id,arrival:9000+t+extra,now:t+0.75+extra)
        }
        for i in 0..<32 { deliver(i,0) }
        let stable = model.target
        precondition(stable >= 6000000)
        for i in 32..<64 { deliver(i,Double(i-31)*0.013) }
        let backedOff = model.target
        precondition(backedOff < stable)
        for i in 90..<200 { deliver(i,0) }
        precondition(model.target > backedOff)
        print("Stable high RTT, growing queue, recovery:",stable,backedOff,model.target)
        for _ in 0..<25 { model.sent(bytes:300,now:10); id += 1 }
        precondition(!model.canSend(now:10))
        model.interaction(now:10)
        precondition(model.canSend(now:10))
        model.feedback(id:id+1,arrival:0,now:11)
        precondition(!model.canSend(now:11))
        model.feedback(id:id,arrival:9011,now:11)
        model.feedback(id:id-1,arrival:0,now:11)
        precondition(model.canSend(now:11))
        model.route(direct:true)
        precondition(model.target == 20000000)
        model.sent(bytes:300,now:12)
        model.route(direct:false)
        precondition(model.target == 6000000)
        model.feedback(id:id+1,arrival:9012,now:12.01)
        precondition(model.baseline == 0.25, "Old ACK changed relay baseline")
        model.sent(bytes:300,now:12.02)
        model.feedback(id:nil,arrival:nil,now:12.77)
        precondition(abs(model.baseline-0.75) < 0.001)
        print("Bounded window, interactive credit, duplicate receipts and route switch passed")
    }
}

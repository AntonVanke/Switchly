import Foundation

@main
struct RemoteFollowChecks {
    @MainActor static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = Data(repeating: 7, count: 32)
        let device = UUID().uuidString, second = UUID().uuidString, thread = UUID().uuidString
        let owner = DesktopOwner(desktop:12, server:34, started:56)
        let changed = DesktopOwner(desktop:12, server:34, started:57)
        let queue = RemoteFollowQueue(root:root)
        queue.connect(device, key:key)
        queue.connect(second, key:key)
        func expectFailure(_ operation:() throws -> Void) {
            do { try operation();preconditionFailure("Accepted a stale or conflicting operation") } catch {}
        }
        let attachment = root.appendingPathComponent("example.png")
        func add(_ text:String, _ client:String = UUID().uuidString, _ sender:String? = nil) throws -> String {
            try queue.append(thread:thread, turn:"active", owner:owner, account:1, device:sender ?? device,
                             client:client, text:text, files:text=="带图片" ? [attachment] : [])
        }
        let id = UUID().uuidString
        let one = try add("1", id)
        let two = try add("带图片")
        let duplicate = try add("1", id)
        precondition(one == duplicate && queue.items(thread).map(\.token) == [one,two])
        expectFailure { _ = try add("不同",id) }
        expectFailure { _ = try add("其他手机",UUID().uuidString,second) }
        func snapshot(_ turn:String,_ state:String)->DesktopTimeline {
            var timeline=DesktopTimeline()
            timeline.reconcile([turn,state,"100","600",""])
            return timeline
        }
        func ready(_ view:DesktopTimeline, _ current:DesktopOwner? = nil, account:Int = 1, desktop:Bool = false)->Bool {
            queue.ready(thread,timeline:view,owner:current ?? owner,account:account,desktopQueued:desktop)
        }
        let active=snapshot("active","inProgress"), idle=snapshot("active","completed")
        for _ in 0..<9 { precondition(!ready(active)) }
        precondition(queue.armedThreads == [thread])
        let data = try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)
        let payload = try Data(contentsOf:data.first!)
        precondition(payload.range(of:Data("带图片".utf8)) == nil)
        let recovered=RemoteFollowQueue(root:root)
        recovered.connect(device,key:key)
        precondition(recovered.items(thread).map(\.token) == [one,two] && recovered.armedThreads.isEmpty)
        let wrong=RemoteFollowQueue(root:root)
        wrong.connect(device,key:Data(repeating:3,count:32))
        precondition(wrong.items(thread).isEmpty)
        func edit(_ token:String,_ params:[String:Any],_ sender:String?=nil) throws {
            try queue.manage(thread,device:sender ?? device,token:token,params:params)
        }
        expectFailure { try edit(one,["action":"cancel"],second) }
        expectFailure { try edit(one,["action":"edit","expectedText":"9","text":"2"]) }
        try edit(one,["action":"edit","expectedText":"1","text":"下一轮 🌊"])
        expectFailure { try edit(two,["action":"reorder","direction":"up","order":[two,one]]) }
        try edit(two,["action":"reorder","direction":"up","order":[one,two]])
        precondition(ready(idle))
        let first=try queue.claim(thread,device:device,token:two)
        precondition(first.files==[attachment] && first.text=="带图片")
        precondition(!ready(idle))
        expectFailure { _ = try queue.claim(thread,device:device,token:two) }
        expectFailure { try edit(two,["action":"cancel"]) }
        queue.finish(first, nextTurn:"next")
        precondition(queue.items(thread).first?.text=="下一轮 🌊")
        // The conversation index can contain the new receipt one poll before
        // the event stream leaves the previous completed turn.
        precondition(!ready(idle) && queue.waitingTurn(thread) == "next")
        precondition(!ready(snapshot("next","inProgress")))
        precondition(ready(snapshot("next","completed")))
        let current=try queue.claim(thread,device:device,token:one)
        queue.hold(current,reason:"回执丢失",state:.awaitingReceipt)
        precondition(!ready(snapshot("next","completed")))
        expectFailure { _ = try queue.claim(thread,device:device,token:one) }
        func followNext(_ text:String) throws -> String {
            try queue.append(thread:thread,turn:"next",owner:owner,account:1,device:device,
                             client:UUID().uuidString,text:text,files:[])
        }
        let b = try followNext("第二条"), c = try followNext("第三条")
        precondition(queue.items(thread).map(\.token) == [one,b,c])
        precondition(queue.items(thread)[0].state == .uncertain && queue.items(thread)[1].issue != nil)
        precondition(!ready(snapshot("next","completed")))
        expectFailure { _ = try add("另一轮") }
        expectFailure { _ = try queue.append(thread:thread,turn:"next",owner:owner,account:2,device:device,
                                             client:UUID().uuidString,text:"不同账号",files:[]) }
        queue.finish(current,nextTurn:"next")
        precondition(ready(snapshot("next","completed")))
        precondition(queue.items(thread).map(\.token) == [b,c] && queue.items(thread).allSatisfy { $0.issue == nil })
        let steer = try queue.claim(thread,device:device,token:c)
        precondition(steer.text=="第三条")
        let d = try followNext("第四条")
        precondition(!ready(snapshot("next","completed")))
        queue.hold(steer,reason:"等待核对",state:.awaitingReceipt)
        precondition(!ready(snapshot("next","completed")))
        queue.finish(steer,nextTurn:"next")
        precondition(queue.items(thread).map(\.token)==[b,d] && ready(snapshot("next","completed")))
        let secondSteer = try queue.claim(thread,device:device,token:b)
        queue.hold(secondSteer,reason:"未知",state:.awaitingReceipt)
        try edit(b,["action":"cancel"])
        queue.finish(secondSteer,nextTurn:"next")
        precondition(!ready(snapshot("next","completed")))
        let e = try followNext("手动处理")
        precondition(!ready(snapshot("next","completed")) && queue.items(thread).last?.issue != nil)
        for token in [d,e] { try edit(token,["action":"cancel"]) }
        let suspended = try add("已暂停")
        let pending = try queue.claim(thread,device:device,token:suspended)
        queue.hold(pending,reason:"等待核对",state:.awaitingReceipt)
        let tail = try add("不能跨账号自动发送")
        queue.pauseAll()
        queue.finish(pending,nextTurn:"active")
        precondition(!ready(idle) && queue.items(thread).map(\.token) == [tail])
        try edit(tail,["action":"cancel"])
        let overdue = try add("回执超时")
        let timedOut = try queue.claim(thread,device:device,token:overdue)
        queue.hold(timedOut,reason:"等待确认",state:.awaitingReceipt)
        let afterExpiry = try add("下一条")
        queue.hold(timedOut,reason:"回执超时",state:.unconfirmed)
        precondition(queue.waitingTurn(thread) == nil && !ready(idle))
        try edit(overdue,["action":"cancel"])
        try edit(afterExpiry,["action":"cancel"])
        let fresh = try add("新建队列")
        queue.hold(timedOut,reason:"迟到的通知",state:.unconfirmed)
        precondition(ready(idle) && queue.items(thread).first?.issue == nil)
        try edit(fresh,["action":"cancel"])
        for (view,app,account,desktop) in [(snapshot("active","interrupted"),owner,1,false),
              (snapshot("active","failed"),owner,1,false),(snapshot("changed","completed"),owner,1,false),
              (idle,changed,1,false),(idle,owner,2,false),(idle,owner,1,true)] {
            let token=try add("等待")
            precondition(!ready(view,app,account:account,desktop:desktop) && !ready(idle))
            try edit(token,["action":"cancel"])
        }
        let keep=try add("暂停")
        queue.pauseAll()
        precondition(!ready(idle) && queue.items(thread).first?.token==keep)
        let replacement = UUID().uuidString, nextKey = Data(repeating:9,count:32)
        try queue.relink(device,to:replacement,key:nextKey)
        let migrated = RemoteFollowQueue(root:root)
        migrated.connect(replacement,key:nextKey)
        precondition(migrated.items(thread).map(\.token) == [keep] && migrated.armedThreads.isEmpty)
        expectFailure { try edit(keep,["action":"cancel"]) }
        queue.remove(replacement)
        let revoked = RemoteFollowQueue(root:root)
        revoked.connect(replacement,key:nextKey)
        precondition(revoked.items(thread).isEmpty)
        let after=RemoteFollowQueue(root:root)
        after.connect(device,key:key)
        precondition(after.items(thread).isEmpty && !ready(idle))
        print("Follow-ups wait for normal completion, claim once, serialize turns, retain attachments and stop on uncertainty, switch or revocation")
    }
}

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
        precondition(!ready(snapshot("next","inProgress")))
        precondition(ready(snapshot("next","completed")))
        let current=try queue.claim(thread,device:device,token:one)
        queue.hold(current,reason:"回执丢失",uncertain:true)
        precondition(!ready(snapshot("next","completed")))
        expectFailure { _ = try queue.claim(thread,device:device,token:one) }
        try edit(one,["action":"cancel"])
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

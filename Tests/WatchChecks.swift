import CryptoKit
import Foundation

@main
struct WatchChecks {
    static func main() throws {
        typealias Object = [String:Any]
        for code in ["0012345","1234 5678","１２３４５６７８","1a345678"] {
            precondition((try? WatchExchange(code:code)) == nil)
        }
        let exchange = try WatchExchange(code:"00213405")
        let label = Data("switchly.watch.v1/00213405".utf8)
        let peer = P256.KeyAgreement.PrivateKey()
        let key = peer.publicKey.x963Representation
        let result = try exchange.match(Data([0x12]) + key)
        let revealed = result.reveal.dropFirst()
        precondition(exchange.commitment == Data([0x11]) + Data(SHA256.hash(data:revealed)))
        let publicKey = try P256.KeyAgreement.PublicKey(x963Representation: revealed.prefix(65))
        let pair = try peer.sharedSecretFromKeyAgreement(with:publicKey)
        let root = pair.hkdfDerivedSymmetricKey(using:SHA256.self, salt:revealed.suffix(32),
                                               sharedInfo:label + revealed.prefix(65) + key, outputByteCount:32)
        precondition(root.withUnsafeBytes { Data($0) } == result.secret)
        precondition(result.digits.count == 6 && result.confirmation.first == 0x14)
        precondition(HMAC<SHA256>.isValidAuthenticationCode(result.confirmation.dropFirst(), authenticating:Data([0x22]), using:root))
        precondition((try? exchange.match(Data([0x12])+key.dropLast())) == nil)
        precondition((try? exchange.match(Data([0x13])+key)) == nil)
        let another = try WatchExchange(code:"00213405").match(Data([0x12])+key)
        precondition(another.secret != result.secret && another.confirmation != result.confirmation)
        for name in ["switch","prepareAccountRemoval","removeAccount","settings","setModel","queued","thread","resource","uploadBegin","stop","send"] {
            precondition((try? WatchOverview.authorize(["method":name,"params":Object()])) == nil)
        }
        let args: Object = ["mode":"steer","threadId":"thread","expectedTurnId":"turn"]
        try WatchOverview.authorize(["method":"send","params":args])
        let rows: [Object] = [["id":"a","state":"idle"],["id":"b","state":"running"],["id":"c","state":"waiting"]]
        precondition(WatchOverview.task(rows,selected:nil) == "c")
        precondition(WatchOverview.task(rows,selected:"a") == "a")
        let items: [Object] = [
            ["id":"1","kind":"assistant","text":"private"],
            ["id":"2","kind":"question","answered":"done","requestId":"q1"],
            ["id":"3","kind":"activity","text":"run","detail":"private","src":"private"],
            ["id":"4","kind":"question","questions":[["question":"中文🙂"]],"requestId":"q2"],
            ["id":"5","kind":"activity","text":"old","turnId":"past"]]
        let summary = WatchOverview.history(["state":"waiting","items":items,"cwd":"private","lastTurnId":"active"])
        let recent = summary["items"] as! [Object]
        precondition(recent.count == 2 && recent[1]["requestId"] as? String == "q2")
        let encoded = try JSONSerialization.data(withJSONObject:summary)
        precondition(!String(decoding:encoded,as:UTF8.self).contains("private"))
        let account = WatchOverview.accounts([["id":0,"name":"work@example.com","email":"hidden","quotas":Object()]])[0]
        precondition(account["name"] as? String == "work" && account["email"] == nil)
        print("Watch pairing, permissions, task priority, question and activity projection passed")
    }
}

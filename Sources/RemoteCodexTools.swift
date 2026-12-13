import CryptoKit
import Foundation

struct RemoteTool {
    let id: String
    let name: String
    let label: String
    let category: String
    let description: String
    let path: String

    var entry: [String:String] {
        ["id":id, "name":label, "description":description, "category":category]
    }

    var input: [String:String] {
        ["type":category == "skill" ? "skill" : "mention", "name":name, "path":path]
    }

    @MainActor
    static func installed(_ session: RemoteCodexSession, home: URL) async -> [String:RemoteTool] {
        typealias Object = [String:Any]
        var result = [String:RemoteTool]()
        func summary(_ values: Any?...) -> String {
            for case let value as String in values {
                let text = value.split(whereSeparator:\.isWhitespace).joined(separator:" ")
                if !text.isEmpty { return String(text.prefix(380)) }
            }
            return ""
        }
        if let installed = try? await session.call("plugin/installed", [:], timeout:.seconds(4)) {
            for market in installed["marketplaces"] as? [Object] ?? [] {
                for plugin in market["plugins"] as? [Object] ?? [] {
                    guard let id = plugin["id"] as? String, plugin["enabled"] as? Bool == true,
                          plugin["installed"] as? Bool == true else { continue }
                    let ui = plugin["interface"] as? Object
                    let name = summary(ui?["displayName"], plugin["name"], id)
                    let key = "plugin://" + id
                    let info = summary(ui?["shortDescription"], ui?["longDescription"],
                                       (ui?["capabilities"] as? [String])?.joined(separator:"、"), ui?["category"])
                    result[key] = RemoteTool(id:key, name:name, label:name, category:"plugin", description:info, path:key)
                }
            }
        }
        if let available = try? await session.call("skills/list", ["cwds":[home.path]], timeout:.seconds(4)) {
            for scope in available["data"] as? [Object] ?? [] {
                for skill in scope["skills"] as? [Object] ?? [] {
                    guard skill["enabled"] as? Bool == true, let name = skill["name"] as? String,
                          let path = skill["path"] as? String, !path.isEmpty else { continue }
                    let key = "skill://" + SHA256.hash(data:Data(path.utf8)).map { String(format:"%02x",$0) }.joined()
                    let ui = skill["interface"] as? Object
                    let info = summary(ui?["shortDescription"], skill["shortDescription"], skill["description"])
                    result[key] = RemoteTool(id:key, name:name, label:summary(ui?["displayName"],name),
                                             category:"skill",description:info,path:path)
                }
            }
        }
        if let installed = try? await session.call("app/installed", [:], timeout:.seconds(4)),
           let apps = installed["apps"] as? [Object], !apps.isEmpty {
            let details = try? await session.call("app/list", ["limit":100, "forceRefetch":false], timeout:.seconds(3))
            let entries = details?["data"] as? [Object] ?? []
            for app in apps {
                guard let id = app["id"] as? String, app["callable"] as? Bool == true, app["enabled"] as? Bool != false else { continue }
                let info = entries.first { $0["id"] as? String == id }
                let name = summary(app["runtimeName"], id)
                let key = "app://" + id
                result[key] = RemoteTool(id:key,name:name,label:summary(info?["name"],name),
                                         category:"app",description:summary(info?["description"]),path:key)
            }
        }
        return result
    }

    @MainActor
    static func servers(_ session: RemoteCodexSession) async throws -> [[String:Any]] {
        typealias Object = [String:Any]
        let result = try await session.call("mcpServerStatus/list", ["limit":100], timeout:.seconds(6))
        return (result["data"] as? [Object] ?? []).compactMap { server -> Object? in
            guard let name = server["name"] as? String else { return nil }
            let tools = server["tools"] as? [String:Object] ?? [:]
            return ["name":name,"tools":tools.keys.sorted(),"resources":(server["resources"] as? [Object])?.count ?? 0]
        }
    }
}

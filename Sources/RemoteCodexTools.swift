import CryptoKit
import Foundation

struct RemoteTool {
    let id: String
    let name: String
    let label: String
    let category: String
    let description: String
    let path: String
    var connector: String?
    var connectorName: String?

    var entry: [String:String] {
        var fields = ["id":id, "name":label, "description":description, "category":category]
        if category == "mcp" {
            fields["server"] = path
            fields["action"] = name
        }
        return fields
    }

    var inputs: [[String:Any]] {
        if category == "mcp" {
            var rows: [[String:Any]] = [["type":"text", "text":"\n请使用 MCP 工具 \(path) / \(name)。", "text_elements":[String]()]]
            if let connector {
                rows.append(["type":"mention","name":connectorName ?? label,"path":connector])
            }
            return rows
        }
        return [["type":category == "skill" ? "skill" : "mention", "name":name, "path":path]]
    }

    private static func key(_ category: String, _ value: String) -> String {
        category + "://" + SHA256.hash(data:Data(value.utf8)).map { String(format:"%02x",$0) }.joined()
    }

    @MainActor
    static func installed(_ session: RemoteCodexSession, cwd: String) async throws -> [String:RemoteTool] {
        typealias Object = [String:Any]
        var result = [String:RemoteTool]()
        func summary(_ values: Any?...) -> String {
            for case let value as String in values {
                let text = value.split(whereSeparator:\.isWhitespace).joined(separator:" ")
                if !text.isEmpty { return String(text.prefix(380)) }
            }
            return ""
        }
        var responded = false
        if let installed = try? await session.call("plugin/installed", ["cwds":[cwd]], timeout:.seconds(4)) {
            responded = true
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
        if let available = try? await session.call("skills/list", ["cwds":[cwd]], timeout:.seconds(4)) {
            responded = true
            for scope in available["data"] as? [Object] ?? [] {
                for skill in scope["skills"] as? [Object] ?? [] {
                    guard skill["enabled"] as? Bool == true, let name = skill["name"] as? String,
                          let path = skill["path"] as? String, !path.isEmpty else { continue }
                    let key = key("skill",path)
                    let ui = skill["interface"] as? Object
                    let info = summary(ui?["shortDescription"], skill["shortDescription"], skill["description"])
                    result[key] = RemoteTool(id:key, name:name, label:summary(ui?["displayName"],name),
                                             category:"skill",description:info,path:path)
                }
            }
        }
        let installed = try? await session.call("app/installed", [:], timeout:.seconds(4))
        for app in installed?["apps"] as? [Object] ?? [] {
            guard let id = app["id"] as? String, app["callable"] as? Bool == true, app["enabled"] as? Bool != false else { continue }
            let name = summary(app["runtimeName"],id)
            let key = "app://" + id
            result[key] = RemoteTool(id:key,name:name,label:name,category:"app",description:"",path:key)
        }
        let servers = try? await serverPages(session, compact:true)
        if !responded && installed == nil && servers == nil { throw RemoteCodexError.detail("未能读取工具，请重试") }
        for server in servers ?? [] {
            guard let name = server["name"] as? String, server["authStatus"] as? String != "notLoggedIn",
                  server["runtimeStatus"] as? String != "failed" else { continue }
            let plugin = (server["pluginId"] as? String).flatMap { result["plugin://" + $0] }
            for (tool, fields) in server["tools"] as? [String:Object] ?? [:] {
                let meta = fields["_meta"] as? Object
                var origin = plugin
                if let id = meta?["connector_id"] as? String ?? meta?["connectorId"] as? String {
                    let key = "app://" + id
                    guard let app = result[key] else { continue }
                    let display = summary(meta?["connector_name"],meta?["connectorName"],app.label)
                    let info = summary(meta?["connector_description"],meta?["connectorDescription"],app.description)
                    result[key] = RemoteTool(id:key,name:app.name,label:display,category:"app",description:info,path:key)
                    origin = result[key]
                }
                let id = key("mcp",name + "\0" + tool)
                let title = summary(fields["title"],(fields["annotations"] as? Object)?["title"],tool)
                result[id] = RemoteTool(id:id,name:tool,label:title,category:"mcp",
                                        description:summary(fields["description"]),path:name,connector:origin?.path,connectorName:origin?.name)
            }
        }
        return result
    }

    @MainActor
    private static func serverPages(_ session: RemoteCodexSession, compact: Bool) async throws -> [[String:Any]] {
        var args: [String:Any] = ["limit":100]
        if compact { args["detail"] = "toolsAndAuthOnly" }
        var servers = [[String:Any]]()
        var visited = Set<String>()
        repeat {
            let page = try await session.call("mcpServerStatus/list", args, timeout:.seconds(7))
            servers += page["data"] as? [[String:Any]] ?? []
            guard let cursor = page["nextCursor"] as? String, !cursor.isEmpty, visited.insert(cursor).inserted else { break }
            args["cursor"] = cursor
        } while true
        return servers
    }

    @MainActor
    static func servers(_ session: RemoteCodexSession) async throws -> [[String:Any]] {
        typealias Object = [String:Any]
        let pages = try await serverPages(session, compact:false)
        return pages.compactMap { server -> Object? in
            guard let name = server["name"] as? String else { return nil }
            let tools = server["tools"] as? [String:Object] ?? [:]
            return ["name":name,"tools":tools.keys.sorted(),"resources":(server["resources"] as? [Object])?.count ?? 0]
        }
    }
}

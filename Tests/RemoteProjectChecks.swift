import Foundation
import SQLite3

@main
struct RemoteProjectChecks {
    static func main() throws {
        let physical = realpath(FileManager.default.temporaryDirectory.path, nil)!
        defer { free(physical) }
        let home = URL(fileURLWithPath: String(cString: physical)).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: home) }
        func execute(_ file: String, _ sql: String) {
            var db: OpaquePointer?
            precondition(sqlite3_open(home.appendingPathComponent(file).path, &db) == SQLITE_OK)
            defer { sqlite3_close(db) }
            precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        let state = "state_5.sqlite"
        execute(state, """
            CREATE TABLE projects(id,name,position);
            CREATE TABLE project_roots(project_id,path,position);
            INSERT INTO projects VALUES ('current','GPT20X',0), ('nested','Docs',1), ('multi','Multi',2), ('empty','空项目',3);
            INSERT INTO project_roots VALUES ('current','/dev/GPT20X',0), ('nested','/dev/GPT20X/docs',0),
                ('multi','/dev/tools',0), ('multi','/dev/more',1);
            """)
        execute(DesktopIndex.settings, """
            CREATE TABLE settings(scope,key,value);
            INSERT INTO settings VALUES ('global','local-projects','{
              "old":{"name":"GPT20X","rootPaths":["/dev/./tmp/../GPT20X//"]},
              "alias":{"name":"Earlier title","rootPaths":["/old/location"]},
              "many":{"name":"Multi","rootPaths":["/dev/more/","/dev/tools","/dev/more"]},
              "legacy":{"name":"Local","rootPaths":["/dev/local"]}
            }');
            INSERT INTO settings VALUES ('global','app-server-project-id-by-legacy-project-id-by-host',
              '{"local":{"alias":"current","former":"current"}}');
            INSERT INTO settings VALUES ('global','thread-project-assignments',
              '{"moved":{"projectId":"old"},"pinned":{"projectId":"alias"},"none":null}');
            """)
        let projects = DesktopProjects(home: home)
        precondition(projects.catalog.compactMap { $0["id"] as? String } == ["current","nested","multi","empty","legacy"])
        precondition(projects.newChatProject(id:"empty",directory:nil)?.name == "空项目")
        precondition(projects.newChatProject(id:"empty",directory:"/elsewhere") == nil)
        precondition(projects.newChatProject(id:"bad",directory:"/dev/GPT20X") == nil)
        precondition(projects.newChatProject(id:"old",directory:"/dev/./GPT20X")?.id == "current")
        precondition(projects.newChatProject(id:"current",directory:"/dev/local") == nil)
        precondition((try? projects.proposedName("  研究 🐳  ")) == "研究 🐳")
        precondition((try? projects.proposedName("工程 👩‍💻")) == "工程 👩‍💻")
        for name in [".",".."," ","a/b","a:b",#"a\b"#,"a\u{1}b","a\u{202e}b","  空项目  ","docs","GPT20x",String(repeating:"项",count:81)] {
            precondition((try? projects.proposedName(name)) == nil, "Invalid name was accepted")
        }
        let match = projects.newChatProject(at: "/dev//folder/../GPT20X/")
        precondition(match?.id == "current" && match?.paths == ["/dev/GPT20X"])
        for id in ["old", "current", "alias", "former"] {
            precondition(projects.project("thread", id: id, directory: "/dev/local")?.id == "current")
        }
        for thread in ["moved", "pinned"] {
            precondition(projects.project(thread, id: "legacy", directory: "/dev/local")?.id == "current")
        }
        precondition(projects.project("none", id: "current", directory: "/dev/GPT20X") == nil)
        precondition(projects.project("other", id: nil, directory: "/dev/GPT20X/docs/chapter")?.id == "nested")
        precondition(projects.newChatProject(at: "/dev/local")?.id == "legacy")
        precondition(projects.newChatProject(at: "/dev/tools")?.paths == ["/dev/tools","/dev/more"])
        for directory in ["/", "", "dev/GPT20X", "/dev/GPT20X/child", "/old/location"] {
            precondition(projects.newChatProject(at: directory) == nil)
        }
        execute(state, """
            INSERT INTO projects VALUES ('different','GPT20X',3), ('partial','Multi',4), ('shared','Shared',5);
            INSERT INTO project_roots VALUES ('different','/work/GPT20X',0), ('partial','/dev/tools',0),
                ('shared','/dev/GPT20X/docs',0);
            """)
        let conflict = DesktopProjects(home: home)
        for directory in ["/dev/GPT20X", "/work/GPT20X", "/dev/tools", "/dev/more", "/dev/GPT20X/docs"] {
            precondition(conflict.newChatProject(at: directory) == nil)
        }
        precondition(conflict.newChatProject(id:"current",directory:nil) == nil)
        precondition(conflict.newChatProject(id:"nested",directory:"/dev/GPT20X/docs")?.id == "nested")
        precondition(conflict.project("moved", id: nil, directory: "/work/GPT20X")?.id == "current")
        precondition(conflict.project("other", id: nil, directory: "/dev/GPT20X/docs/chapter") == nil)
        execute(DesktopIndex.settings, """
            INSERT INTO settings VALUES ('electron-owner-atoms:previous','desktop-last-route-v1','"/"');
            """)
        precondition(DesktopProjects.route(home: home) == nil)
        precondition(DesktopProjects.route(home:home, homeComposer:true) == nil)
        execute(DesktopIndex.settings, """
            INSERT INTO settings VALUES ('global','electron-renderer-content-owner','"owner"');
            """)
        precondition(DesktopProjects.route(home: home) == nil)
        precondition(DesktopProjects.route(home:home, homeComposer:true) == "/")
        for path in ["", "new", "/?hostId=remote", "/#/local/other", "https://example.org/new", "//remote/new", "/new?x=y"] {
            execute(DesktopIndex.settings, """
                DELETE FROM settings WHERE scope='electron-owner-atoms:owner';
                INSERT INTO settings VALUES ('electron-owner-atoms:owner','desktop-last-route-v1','"\(path)"');
                """)
            precondition(DesktopProjects.route(home: home) == nil)
            precondition(DesktopProjects.route(home:home, homeComposer:true) == nil)
        }
        execute(DesktopIndex.settings, """
            UPDATE settings SET value='{"route":"/new?hostId=local"}' WHERE scope='electron-owner-atoms:owner'
            """)
        precondition(DesktopProjects.route(home: home) == "/new")
        let sidebar = UUID().uuidString.lowercased()
        let active = UUID().uuidString.lowercased()
        let resumed = home.appendingPathComponent("rollout-sample-\(sidebar)_\(active).jsonl")
        precondition(DesktopIndex.historyID(sidebar, rollout:resumed) == active)
        precondition(DesktopIndex.historyID(active, rollout:resumed) == active)
        precondition(DesktopIndex.historyID(sidebar, rollout:nil) == sidebar)
        for suffix in ["", "_invalid", "_\(active)-other"] {
            let file = home.appendingPathComponent("rollout-sample-\(sidebar)\(suffix).jsonl")
            precondition(DesktopIndex.historyID(sidebar, rollout:file) == sidebar)
        }
        execute(DesktopIndex.history, """
            CREATE TABLE thread_items(thread_id, item_id, turn_id, item_type, created_at_ms, rollout_ordinal, item_json);
            INSERT INTO thread_items VALUES
                ('\(sidebar)','s1','new','userMessage',1000,1,'{"id":"s1","text":"send_user_message_question_reply"}'),
                ('\(active)','a1','new','userMessage',1002,2,'{"id":"a1","text":"send_user_message_question_reply"}'),
                ('other','x1','new','userMessage',1003,3,'{"id":"x1","text":"send_user_message_question_reply"}'),
                ('\(active)','a2','old','userMessage',999,4,'{"id":"a2","text":"send_user_message_question_reply"}'),
                ('\(sidebar)','s2','new','agentMessage',1005,5,'{"id":"s2","text":"send_user_message_question_reply"}'),
                ('\(sidebar)','s3','next','userMessage',1010,6,'{}');
            """)
        let history = DesktopIndex(home:home)
        let messages = history.userItems(sidebar, rollout:resumed, since:1000, through:1006)
        precondition(messages.map { $0[0] } == ["a1","s1"])
        let replies = history.answerItems(sidebar, rollout:resumed, turn:"new")
        precondition(replies.compactMap { $0["id"] as? String } == ["a1","s1"])
        let plain = home.appendingPathComponent("rollout-sample-\(sidebar).jsonl")
        precondition(history.userItems(sidebar, rollout:plain, since:1000, through:1006).map { $0[0] } == ["s1"])
        precondition(history.answerItems(sidebar, rollout:plain, turn:"new").count == 1)
        print("Projects, owner routes, resumed history messages and replies passed")
    }
}

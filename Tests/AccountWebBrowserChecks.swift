import Foundation

@main @MainActor
enum AccountWebBrowserChecks {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func wait(_ condition: () -> Bool) async throws {
        let timeout = ContinuousClock.now + .seconds(6)
        while !condition() {
            guard ContinuousClock.now < timeout else { throw Failure("Browser helper timed out") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    static func main() async throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("web-browser-" + UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("fixture")
        try #"""
        #!/usr/bin/python3
        import json, os, pathlib, sys, time
        path = pathlib.Path(__file__).parent / sys.argv[1]
        def event(message):
            with path.open("a") as f:
                print(message, file=f)
        if sys.argv[2:] == ["--remove-profile"]:
            event("remove")
            sys.exit(0)
        pid = str(os.getpid())
        event("start:" + pid)
        for line in sys.stdin:
            page = json.loads(line)
            event("page:" + page["title"] + " " + page["url"])
            avatar = "https://cdn.openai.com/image.png"
            print("malformed")
            print(json.dumps({"email":"bad email","avatar":avatar}))
            print(json.dumps({"email":"wrong@example.invalid","avatar":"https://localhost/img"}))
            print("x"*12000)
            print(json.dumps({"email":"fixture@example.invalid","avatar":avatar}), flush=True)
            if page["title"] == "close":
                os.close(0)
                event("closed:" + pid)
                time.sleep(0.3)
                break
        event("exit:" + pid)
        """#.write(to: executable, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let browser = AccountWebBrowser(executable: executable)
        let a = UUID(), b = UUID()
        let url = URL(string: "https://chatgpt.com/")!
        func events(_ id: UUID) -> [String] {
            let log = directory.appendingPathComponent(id.uuidString)
            return (try? String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)) ?? []
        }
        var callbacks = [UUID]()
        func open(_ id: UUID, _ title: String) throws {
            try browser.open(profile: id, url: url, title: title) { email, avatar in
                precondition(email == "fixture@example.invalid" && avatar.absoluteString == "https://cdn.openai.com/image.png")
                callbacks.append(id)
            }
        }
        try open(a, "账号 A")
        try open(a, "second")
        try open(b, "账号 B")
        try await wait { callbacks.count == 3 }
        guard events(a).filter({ $0.hasPrefix("start:") }).count == 1,
              events(a).contains("page:账号 A https://chatgpt.com/"),
              events(a).contains("page:second https://chatgpt.com/"),
              events(b).contains("page:账号 B https://chatgpt.com/"),
              callbacks.filter({ $0 == a }).count == 2 else { throw Failure("Profile reuse or isolation failed") }
        try open(a, "close")
        try await wait { events(a).contains { $0.hasPrefix("closed:") } }
        try open(a, "reopened")
        try await wait { events(a).contains("page:reopened https://chatgpt.com/") }
        browser.discard(profile: a)
        browser.discard(profile: a)
        try await wait { events(a).last == "remove" }
        guard events(a).filter({ $0 == "remove" }).count == 1,
              events(a).filter({ $0.hasPrefix("exit:") }).count == 2,
              !events(b).contains("remove") else { throw Failure("Profile cleanup raced an open window") }
        try open(b, "still-open")
        try await wait { events(b).contains("page:still-open https://chatgpt.com/") }
        browser.discard(profile: b)
        try await wait { events(b).last == "remove" }
        let missing = AccountWebBrowser(executable: directory.appendingPathComponent("absent"))
        let attempt = Result {
            try missing.open(profile: UUID(), url: url, title: "") { _, _ in }
        }
        if case .success = attempt { throw Failure("Missing helper reported success") }
        print("Account browser process checks passed")
    }
}

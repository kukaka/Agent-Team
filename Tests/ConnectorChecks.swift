import Foundation
import CNative

extension ConnectorTests {
    static func storage(_ base: Configuration, _ dir: URL) throws {
        var config = base
        config.days = 1
        var time = Int(Date().timeIntervalSince1970)
        let db = SessionStore(config, base: dir, now: { time })
        let files = FileManager.default
        try check(try db.records().isEmpty && !files.fileExists(atPath: db.path.path), "lazy storage")
        let first = newID()
        _ = try db.save(id: first, target: .claude, session: session, parent: nil, label: "demo")
        let attrs = try files.attributesOfItem(atPath: db.path.path)
        try check((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600, "private database")
        try check(try db.records(id: first).first?.session == session, "saved record")
        for key in ["host","root","codex","claude"] {
            var other = config
            switch key {
            case "host": other.host = .opencode
            case "root": other.root += "/other"
            case "codex": other.codexWrite = true
            default: other.claudeEdits = true
            }
            try check(try SessionStore(other, base: dir).records().isEmpty, "scope \(key)")
        }
        try check(TaskManager(base, base: dir).store == nil, "disabled storage")
        time += 86400
        db.cleanup()
        time -= 86400
        try check(try db.records().isEmpty, "expired data physically removed")
        _ = try db.save(id: newID(), target: .claude, session: "--last", parent: nil, label: "")
        try check(try db.records().isEmpty, "reject poisoned native ID")
        for i in 0...256 {
            _ = try db.save(id: newID(), target: .opencode, session: "ses_\(i)", parent: nil, label: "t\(i)")
        }
        let rows = try db.records()
        try check(rows.count == 256 && rows.last?.label == "t1", "retention cap")
        let manager = TaskManager(config, base: dir)
        let page = manager.peers(offset: 0)
        try check(page["next_offset"] as? Int == 10 && (page["recent"] as? [JSON])?.count == 10, "first page")
        let second = manager.peers(offset: 10)["recent"] as! [JSON]
        try check(second[0]["label"] as? String == "t246", "offset page")
        try check(manager.peers(offset: Int.max)["next_offset"] == nil, "large offset")
        let file = dir.appendingPathComponent("not-directory")
        try Data().write(to: file)
        let stub = Stub { _ in events(.claude) }
        let degraded = TaskManager(config, runner: stub, base: file)
        let start = try degraded.delegate(.claude, prompt: "x", label: "")
        let outcome = try degraded.find(start["id"] as! String).snapshot(wait: 3)
        try check(outcome.resumable && outcome.warning != nil && outcome.expiry == nil, "memory fallback")
        let privateDir = dir.appendingPathComponent("unsafe")
        try files.createDirectory(at: privateDir, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: privateDir.appendingPathComponent("agent-team"),
                                     withDestinationURL: db.path.deletingLastPathComponent())
        try rejects("no symlinked state") { _ = try SessionStore(config, base: privateDir).records() }
    }

    static func protocolTests(_ config: Configuration) throws {
        let busy = Stub { request in
            while !request.stopped() { try request.check(); usleep(1000) }
            throw Failure.cancelled
        }
        let manager = TaskManager(config, runner: busy)
        defer { manager.shutdown() }
        let server = MCPServer(manager: manager)
        let initData = result(try rpc(server, "initialize", ["protocolVersion":"2025-06-18"]))
        try check(initData["protocolVersion"] as? String == "2025-06-18" &&
                  (initData["instructions"] as? String)?.contains("resume") == true, "lead-only initialization")
        try check((initData["instructions"] as? String)?.contains("Never start a worker CLI") == true, "no shell fallback rule")
        try check(try result(rpc(server, "initialize"))["protocolVersion"] as? String == "2025-11-25", "default version")
        let tools = result(try rpc(server,"tools/list"))["tools"] as! [JSON]
        try check(tools.compactMap { $0["name"] as? String } == ["peers","delegate","resume","status","cancel"], "five tools")
        let schema = tools[1]["inputSchema"] as! JSON
        let props = schema["properties"] as! JSON
        try check((props["target"] as? JSON)?["enum"] as? [String] == ["claude","opencode"], "target choices")
        try check(try data(tool(server, "peers", [:]))["mode"] as? String == "lead", "lead default")
        let peersData = try data(tool(server, "peers", [:]))
        try check((peersData["lead_rules"] as? [String])?.count == 4, "lead rules travel with peers")
        try check(peersData["last_resumable"] as? JSON != nil, "last resumable index")
        let leadTools = try encoded(result(rpc(server, "tools/list")))
        try check(leadTools.contains("Do not start the worker CLI from the shell"), "shell rule in delegate description")
        try check(leadTools.contains("not only for corrections"), "resume covers follow-up work")
        var child = config
        child.nested = true
        let nested = MCPServer(manager: TaskManager(child, runner: busy))
        try check(try result(rpc(nested, "initialize"))["instructions"] == nil, "worker has no lead instructions")
        try check(try !encoded(result(rpc(nested,"tools/list"))).contains("delegate implementation"), "worker hints")
        try check(try data(tool(nested, "peers", [:]))["lead_rules"] == nil, "worker has no lead rules")
        try check(try result(tool(nested, "delegate", ["target":"claude","task":"x"]))["isError"] as? Bool == true, "block nested")
        try check(server.receive(Data("bad".utf8))?["error"] != nil, "parse error")
        try check(try rpc(server, "ping", id: true)?["error"] != nil, "bool ID")
        try check(try rpc(server, "unknown")?["error"] != nil, "unknown method")
        try check(server.receive(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)) == nil, "notification")
        for args: JSON in [["offset":true],["offset":-1],["offset":"0"],["bogus":1],["offset":NSNull()]] {
            try check(try result(tool(server, "peers", args))["isError"] as? Bool == true, "strict args")
        }
        let started = try data(tool(server,"delegate",["target":"claude","task":"x"]))
        let id = started["id"] as! String
        try check(started["state"] as? String == "running", "asynchronous start")
        try check((started["next"] as? String)?.contains("wait_seconds=\(maxWait)") == true, "wait rule travels with the task")
        let other = TaskManager(config, runner: busy)
        try rejects("cross-instance lock") { _ = try other.delegate(.opencode, prompt:"x", label:"") }
        try rejects("running resume") { _ = try manager.resume(id, prompt: "x") }
        try check(try result(tool(server, "status", ["id":id, "wait_seconds":maxWait + 1]))["isError"] as? Bool == true, "bounded wait")
        let args: JSON = ["id":id,"wait_seconds":maxWait]
        try check(try tool(server, "status", args, id:"s") == nil, "pending long poll")
        try check(try rpc(server,"ping",id:"s")?["error"] != nil, "duplicate request ID")
        try check(try rpc(server,"ping",id:42)?["result"] != nil, "concurrent ping")
        _ = server.receive(Data(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":"s"}}"#.utf8))
        try check(try manager.find(id).snapshot().state == "running", "cancel wait only")
        try check(try tool(server,"status",args,id:"s") == nil, "request ID reusable")
        let cancel = try tool(server,"cancel",["id":id],id:2)
        try check(try manager.find(id).snapshot(wait:3).state == "cancelled", "cancel stops task")
        let responses = server.ready() + [cancel].compactMap { $0 }
        try check(responses.count == 2, "poll and cancel resolved")
        for response in responses { try check(try data(response)["state"] as? String == "cancelled", "cancel state") }
        let next = try other.delegate(.opencode, prompt:"x", label:"")
        other.shutdown()
        try check(try other.find(next["id"] as! String).snapshot().state == "cancelled", "shutdown and lock release")
    }

    static func progressTests(_ config: Configuration) throws {
        let chatter = Stream { request, receive in
            let step: JSON = ["type": "step_start"]
            let textPart: JSON = ["text": "working on it"]
            let text: JSON = ["type": "text", "part": textPart]
            let state: JSON = ["status": "completed"]
            let toolPart: JSON = ["tool": "shell", "state": state]
            let tool: JSON = ["type": "tool_use", "part": toolPart]
            try receive(step)
            try receive(text)
            try receive(tool)
            while !request.stopped() { try request.check(); usleep(1000) }
            throw Failure.cancelled
        }
        let manager = TaskManager(config, runner: chatter)
        defer { manager.shutdown() }
        let started = try manager.delegate(.opencode, prompt: "x", label: "progress")
        let id = started["id"] as! String
        var progress: JSON = [:]
        for _ in 0..<500 {
            if let value = try manager.find(id).view()["progress"] as? JSON,
               (value["events"] as? Int ?? 0) >= 3 {
                progress = value
                break
            }
            usleep(2000)
        }
        try check((progress["events"] as? Int) == 3, "progress counts events")
        try check((progress["last_text"] as? String) == "tool shell completed", "progress keeps the latest line")
        try check(progress["elapsed_seconds"] as? Int != nil, "progress reports elapsed time")
        let heartbeat = try manager.find(id).view()["heartbeat"] as? JSON
        try check((heartbeat?["idle_limit"] as? Int) == Int(config.idleTimeout) &&
                  (heartbeat?["idle_seconds"] as? Int) != nil && heartbeat?["last_signal"] != nil,
                  "heartbeat view while running")
        try manager.find(id).stop()
        _ = try manager.find(id).snapshot(wait: 3)
        let long = String(repeating: "长", count: progressLimit + 50)
        let noisy = Stream { request, receive in
            let textPart: JSON = ["text": long]
            let text: JSON = ["type": "text", "part": textPart]
            try receive(text)
            while !request.stopped() { try request.check(); usleep(1000) }
            throw Failure.cancelled
        }
        let second = TaskManager(config, runner: noisy)
        defer { second.shutdown() }
        let other = try second.delegate(.opencode, prompt: "x", label: "bounded")
        let oid = other["id"] as! String
        var tail = ""
        for _ in 0..<500 {
            if let value = try second.find(oid).view()["progress"] as? JSON,
               let text = value["last_text"] as? String, !text.isEmpty {
                tail = text
                break
            }
            usleep(2000)
        }
        try check(tail.unicodeScalars.count == progressLimit, "progress text stays bounded")
    }

    static func failureResumeTests(_ config: Configuration) throws {
        let info: JSON = ["id": openID, "location": ["directory": config.root]]
        let wrapped: JSON = ["data": info]
        let part: JSON = ["text": "partial"]
        let event: JSON = ["type": "text", "part": part, "sessionID": openID]
        let timing = Stream { request, receive in
            if request.arguments.first == "api" { try receive(wrapped); return }
            try receive(event)
            throw Failure.timeout
        }
        let manager = TaskManager(config, runner: timing)
        defer { manager.shutdown() }
        let started = try manager.delegate(.opencode, prompt: "x", label: "keep")
        let id = started["id"] as! String
        let outcome = try manager.find(id).snapshot(wait: 3)
        try check(outcome.state == "timed_out" && outcome.session == openID && outcome.resumable,
                  "timeout keeps the native session")
        let view = try manager.find(id).view()
        try check(view["resumable"] as? Bool == true, "timed out task reports resumable")
        try check(try !encoded(view).contains(openID), "native ID stays private after failure")
        let resumed = try manager.resume(id, prompt: "continue")
        try check(resumed["parent_id"] as? String == id, "resume after timeout")
        _ = try manager.find(resumed["id"] as! String).snapshot(wait: 3)
        let last = timing.calls.last!
        try check(last.arguments.contains("--session") && last.arguments.contains(openID),
                  "resume reuses the native session")
    }

    static func opencodeServerTests(_ config: Configuration) throws {
        try check(OpenCodeServerKit.listeningURL("server listening on http://127.0.0.1:52108") == "http://127.0.0.1:52108",
                  "parse listening URL")
        try check(OpenCodeServerKit.listeningURL("server listening on http://127.0.0.1:abc") == nil &&
                  OpenCodeServerKit.listeningURL("starting") == nil, "reject malformed listening lines")
        try check(OpenCodeServerKit.isKeepalive(": heartbeat") && !OpenCodeServerKit.isKeepalive("data: {}"),
                  "keepalive frames")
        let shellInfo: JSON = ["command": "sleep 20"]
        let shellData: JSON = ["info": shellInfo]
        let shell: JSON = ["type": "shell.created", "data": shellData]
        try check(OpenCodeServerKit.progress(shell) == "shell started: sleep 20", "shell progress")
        let deltaData: JSON = ["delta": "DONE"]
        let delta: JSON = ["type": "session.text.delta", "data": deltaData]
        try check(OpenCodeServerKit.progress(delta) == "DONE", "text delta progress")
        let project: JSON = ["type": "project.updated"]
        try check(OpenCodeServerKit.progress(project) == nil, "ignore unrelated events")
        try check(OpenCodeServerKit.frame("data: {\"type\":\"shell.exited\"}")?["type"] as? String == "shell.exited",
                  "parse data frame")
        try check(OpenCodeServerKit.frame(": heartbeat") == nil && OpenCodeServerKit.frame("data: not json") == nil,
                  "reject comments and malformed frames")
        try check(OpenCodeServerKit.password().count == 32, "password length")

        let context = OpenCodeContext(password: "pw")
        context.setURL("http://127.0.0.1:1234")
        try check(OpenCode().arguments(config, resume: openID, context: context) ==
                  ["run", "--server", "http://127.0.0.1:1234", "--format", "json", "--session", openID],
                  "server arguments")
        try check(OpenCode().lookupArguments(openID, context) ==
                  ["api", "--server", "http://127.0.0.1:1234", "session.get", "--param", "sessionID=" + openID],
                  "server lookup")
        try check(OpenCode().environment(context)["OPENCODE_PASSWORD"] == "pw", "server password environment")
        try check(OpenCode().arguments(config, resume: nil, context: nil) == ["run", "--standalone", "--format", "json"],
                  "legacy arguments without a server")
        OpenCode().interrupt(nil, nil, config)
        OpenCode().end(nil)

        let legacy = try Configuration.parse(["serve", "--workspace", config.root, "--host", "codex",
                                              "--opencode-standalone"])
        try check(!legacy.opencodeServer, "explicit standalone switch")
        let server = try Configuration.parse(["serve", "--workspace", config.root, "--host", "codex"])
        try check(server.opencodeServer, "private server by default")
        try check(try server.render(command: "/c").contains("--opencode-standalone") == false &&
                  legacy.render(command: "/c").contains("--opencode-standalone"), "render the switch")
    }

    static func runner(_ root: String) throws {
        var lines = Lines(limit:4)
        var values = [Data]()
        try lines.append(Data("one\nt".utf8)) { values.append($0) }
        try lines.append(Data("wo\nend".utf8)) { values.append($0) }
        try lines.finish { values.append($0) }
        try check(values.map { String(decoding:$0, as:UTF8.self) } == ["one","two","end"], "split lines and EOF")
        try rejects("oversized line") { try lines.append(Data("12345".utf8)) { _ in } }
        var signals: [Int32] = []
        ProcessRunner.terminate(23, send: { pid, sig in signals += [pid, sig]; return 0 }, pause: {})
        try check(signals == [-23,SIGTERM,-23,SIGKILL], "target only the child process group")
        let runner = ProcessRunner()
        let selfPath = resolved(CommandLine.arguments[0])
        let prompt = String(repeating: "测", count: 30_000)
        let request = Invocation(command: selfPath, arguments: ["--pipe-fixture","two words","$()"], root: root,
                                 input: prompt, hardDeadline: monotonicTime + 5, idleLimit: 30, stopped: { false })
        var event: JSON = [:]
        try runner.run(request) { event = $0 }
        try check(event["prompt"] as? String == prompt && event["root"] as? String == root &&
                  event["args"] as? [String] == ["two words","$()"], "child group, stream, argv, cwd and environment")
        let wait = Invocation(command: selfPath, arguments: ["--pipe-fixture","wait"], root: root,
                              input: "", hardDeadline: monotonicTime + 0.2, idleLimit: 30, stopped: { false })
        do {
            try runner.run(wait) { _ in }
            throw TestFailure(check: "timeout did not fire")
        } catch Failure.timeout { try check(monotonicTime - (wait.hardDeadline ?? 0) < 2, "timeout interrupts pipe") }

        let silent = Invocation(command: selfPath, arguments: ["--pipe-fixture","wait"], root: root,
                                input: "", hardDeadline: monotonicTime + 30, idleLimit: 0.3, stopped: { false })
        do {
            try runner.run(silent) { _ in }
            throw TestFailure(check: "idle timeout did not fire")
        } catch Failure.idleTimeout { try check(true, "idle timeout interrupts a silent worker") }

        let beating = Invocation(command: selfPath, arguments: ["--pipe-fixture","beat"], root: root,
                                 input: "", hardDeadline: monotonicTime + 30, idleLimit: 0.4, stopped: { false })
        var beats = 0
        try runner.run(beating) { _ in beats += 1 }
        try check(beats >= 5, "output keeps an otherwise idle run alive")

        let noisy = Invocation(command: selfPath, arguments: ["--pipe-fixture","stderr-beat"], root: root,
                               input: "", hardDeadline: monotonicTime + 30, idleLimit: 0.4, stopped: { false })
        var forwarded = 0
        try runner.run(noisy) { _ in forwarded += 1 }
        try check(forwarded == 0, "stderr is a heartbeat, never an event")
    }
}

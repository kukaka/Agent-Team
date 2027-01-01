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
        try check(try result(tool(server, "status", ["id":id, "wait_seconds":21]))["isError"] as? Bool == true, "bounded wait")
        let args: JSON = ["id":id,"wait_seconds":15]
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
                                 input: prompt, deadline: monotonicTime + 5, stopped: { false })
        var event: JSON = [:]
        try runner.run(request) { event = $0 }
        try check(event["prompt"] as? String == prompt && event["root"] as? String == root &&
                  event["args"] as? [String] == ["two words","$()"], "child group, stream, argv, cwd and environment")
        let wait = Invocation(command: selfPath, arguments: ["--pipe-fixture","wait"], root: root,
                              input: "", deadline: monotonicTime + 0.2, stopped: { false })
        do {
            try runner.run(wait) { _ in }
            throw TestFailure(check: "timeout did not fire")
        } catch Failure.timeout { try check(monotonicTime - wait.deadline < 2, "timeout interrupts pipe") }
    }
}

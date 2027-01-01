import Foundation
import CNative

struct TestFailure: Error { let check: String }
private var checks = 0

func check(_ condition: Bool, _ label: String) throws {
    guard condition else { throw TestFailure(check: label) }
    checks += 1
}
func rejects(_ label: String, _ action: () throws -> Void) throws {
    do { try action() } catch is Failure { checks += 1; return }
    throw TestFailure(check: label)
}

let session = "0199a213-81c0-7800-8aa1-bbab2a035a53"
let openID = "ses_Abc123"
func native(_ worker: Worker) -> String { worker == .opencode ? openID : session }

func events(_ worker: Worker, _ answer: String = "ok") -> [JSON] {
    switch worker {
    case .codex:
        return [["type": "thread.started", "thread_id": session], ["type": "turn.started"],
                ["type": "item.completed", "item": ["type": "agent_message", "text": "intermediate"]],
                ["type": "item.completed", "item": ["type": "agent_message", "text": answer]], ["type": "turn.completed"]]
    case .claude:
        return [["type": "result", "subtype": "success", "session_id": session, "result": answer]]
    case .opencode:
        return [["type": "step_start"], ["type": "text", "part": ["text": "previous"]], ["type": "step_start"],
                ["type": "text", "part": ["text": answer], "sessionID": openID],
                ["type": "step_finish", "part": ["reason": "stop"]]]
    }
}

final class Stub: Running {
    var calls: [Invocation] = []
    let body: (Invocation) throws -> [JSON]
    init(_ body: @escaping (Invocation) throws -> [JSON]) { self.body = body }
    func run(_ request: Invocation, receive: (JSON) throws -> Void) throws {
        calls.append(request)
        for event in try body(request) { try receive(event) }
    }
}

// Streams events and then stays running, so status can be inspected mid-task.
final class Stream: Running {
    var calls: [Invocation] = []
    let body: (Invocation, (JSON) throws -> Void) throws -> Void
    init(_ body: @escaping (Invocation, (JSON) throws -> Void) throws -> Void) { self.body = body }
    func run(_ request: Invocation, receive: (JSON) throws -> Void) throws {
        calls.append(request)
        try body(request, receive)
    }
}

func rpc(_ server: MCPServer, _ method: String, _ params: JSON = [:], id: Any = 1) throws -> JSON? {
    let request: JSON = ["jsonrpc": "2.0", "method": method, "params": params, "id": id]
    return server.receive(try JSONSerialization.data(withJSONObject: request))
}

func tool(_ server: MCPServer, _ name: String, _ args: JSON, id: Any = 1) throws -> JSON? {
    try rpc(server, "tools/call", ["name": name, "arguments": args], id: id)
}

func result(_ response: JSON?) -> JSON { response?["result"] as? JSON ?? [:] }
func data(_ response: JSON?) throws -> JSON {
    guard let text = (result(response)["content"] as? [JSON])?.first?["text"] as? String,
          let decoded = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? JSON else {
        throw TestFailure(check: "invalid tool result")
    }
    return decoded
}

@main
struct ConnectorTests {
    static func main() {
        // A controlled child for the ProcessRunner unit only. No native agents or UI.
        if CommandLine.arguments.dropFirst().first == "--pipe-fixture" {
            guard ProcessInfo.processInfo.environment["AGENT_TEAM_CHILD"] == "1",
                  getpgrp() == getpid() else { exit(19) }
            let mode = CommandLine.arguments.last
            if mode == "wait" { sleep(10); exit(18) }
            if mode == "beat" {
                for _ in 0..<10 {
                    FileHandle.standardOutput.write(Data("{\"type\":\"beat\"}\n".utf8))
                    usleep(200_000)
                }
                exit(0)
            }
            if mode == "stderr-beat" {
                for _ in 0..<10 {
                    FileHandle.standardError.write(Data("noise\n".utf8))
                    usleep(200_000)
                }
                exit(0)
            }
            let bytes = FileHandle.standardInput.readDataToEndOfFile()
            let response: JSON = ["prompt": String(decoding: bytes, as: UTF8.self),
                                  "root": FileManager.default.currentDirectoryPath,
                                  "args": Array(CommandLine.arguments.dropFirst(2))]
            FileHandle.standardOutput.write(try! JSONSerialization.data(withJSONObject: response))
            exit(0)
        }
        do {
            let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("Swift 单测 ' " + newID())
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let root = resolved(dir.path)
            let bins = Dictionary(uniqueKeysWithValues: Worker.allCases.map { ($0, "/bin/sh") })
            // Unit tests never start a real server, so OpenCode keeps the legacy standalone path.
            let config = Configuration(host: .codex, root: root, days: 0, binaries: bins,
                                       opencodeServer: false, nested: false)
            try arguments(config)
            try adapters(config)
            try delegation(config, dir)
            try failures(config)
            try failureResumeTests(config)
            try opencodeServerTests(config)
            try storage(config, dir)
            try protocolTests(config)
            try progressTests(config)
            try runner(root)
            print("Passed \(checks) Connector unit checks")
        } catch { print("Failed: \(error)"); exit(1) }
    }

    static func arguments(_ base: Configuration) throws {
        for host in Worker.allCases {
            let args = ["serve", "--workspace", base.root, "--host", host.rawValue, "--session-days", "0",
                        "--timeout", "15", "--bin", "claude=/a b/c=q", "--codex-write", "--claude-accept-edits"]
            let c = try Configuration.parse(args)
            try check(c.host == host && c.timeout == 15 && c.idleTimeout == 1800 && c.days == 0 &&
                      c.binaries[.claude] == "/a b/c=q", "options")
            let unlimited = try Configuration.parse(args + ["--timeout", "0", "--idle-timeout", "600"])
            try check(unlimited.timeout == 0 && unlimited.idleTimeout == 600, "unlimited total with idle limit")
            let rendered = try c.render(command: "/a b/agent-team-connector")
            try check(rendered.contains("/a b/agent-team-connector") && rendered.contains("--workspace") &&
                      rendered.contains("--session-days") && !rendered.contains("--lead-mode"), "native config")
            if host == .codex { try check(rendered.contains("AGENT_TEAM_CHILD"), "child env") }
            else {
                let cfg = try JSONSerialization.jsonObject(with: Data(rendered.utf8)) as! JSON
                try check(cfg[host == .opencode ? "mcp" : "mcpServers"] != nil, "JSON config")
            }
            for extra in [["--timeout", "86401"], ["--idle-timeout", "0"], ["--idle-timeout", "86401"],
                          ["--session-days", "-1"], ["--session-days", "3651"], ["--bin", "x=a"],
                          ["--bin", "codex=rel"], ["--auto"]] {
                try rejects("invalid option") { _ = try Configuration.parse(args + extra) }
            }
        }
        try rejects("relative serve path") { _ = try Configuration.parse(["serve", "--workspace", ".", "--host", "codex"]) }
    }

    static func adapters(_ config: Configuration) throws {
        for worker in Worker.allCases {
            let parser = worker.adapter()
            var turn = Turn(expected: native(worker))
            for event in events(worker) { try parser.feed(event, into: &turn) }
            try check(try turn.answer() == "ok" && turn.session == native(worker), "last answer and identity")
            try rejects("wrong session") { try turn.remember(worker == .opencode ? "ses_zzz" : UUID().uuidString, for: worker) }
            try rejects("unsafe ID") { try turn.remember("--last", for: worker) }
            var missing = Turn(expected: native(worker))
            missing.completed = true
            missing.text = "ok"
            try rejects("missing confirmation") { _ = try missing.answer() }
            var long = Turn(expected: nil)
            for event in events(worker, String(repeating: "长", count: maxResult+5)) { try parser.feed(event, into: &long) }
            try check(try long.answer().hasSuffix("\n[truncated]"), "output cap")
        }
        var turn = Turn(expected: nil)
        try rejects("failed turn") { try Codex().feed(["type": "turn.failed"], into: &turn) }
        try rejects("claude error") { try Claude().feed(["type": "result", "subtype": "success", "is_error": true], into: &turn) }
        try rejects("opencode error") { try OpenCode().feed(["type": "error"], into: &turn) }
        for part in ["a", "b"] { try OpenCode().feed(["type": "text", "part": ["text": part]], into: &turn) }
        try rejects("incomplete") { _ = try turn.answer() }
        try OpenCode().feed(["type": "step_finish", "part": ["reason": "end_turn"]], into: &turn)
        try check(try turn.answer() == "ab", "fragments")
        var write = config
        write.codexWrite = true
        write.claudeEdits = true
        try check(Codex().arguments(write, resume: session) == ["exec","--json","--sandbox","workspace-write","resume",session], "codex opt-in")
        try check(Claude().arguments(write, resume: session) == ["-p","--output-format","json","--permission-mode","acceptEdits","--resume",session], "claude opt-in")
    }

    static func delegation(_ base: Configuration, _ dir: URL) throws {
        for host in Worker.allCases {
            var config = base
            config.host = host
            config.days = 30
            for worker in config.peers {
                let path = dir.appendingPathComponent(newID())
                let fixture = Stub { request in
                    if request.arguments.first == "api" {
                        let info: JSON = ["id": openID, "location": ["directory": base.root]]
                        return [["data": info]]
                    }
                    return events(worker)
                }
                let nativeArgs: [Worker: [String]] = [.codex: ["exec","--json"], .claude: ["-p","--output-format","json"],
                                                     .opencode: ["run","--standalone","--format","json"]]
                var previous: String?
                for prompt in ["--auto\n原样 $(echo value)", "只修复空值", "再补单测"] {
                    let manager = TaskManager(config, runner: fixture, base: path)
                    let response: JSON
                    if let id = previous {
                        let restored = try manager.find(id)
                        try check(restored.restored && restored.view()["message"] == nil, "restored metadata")
                        response = try manager.resume(id, prompt: prompt)
                        try check(response["parent_id"] as? String == id, "preserve parent")
                    } else {
                        response = try manager.delegate(worker, prompt: prompt, label: "订单")
                    }
                    let id = response["id"] as! String
                    let job = try manager.find(id)
                    let state = job.snapshot(wait: 3)
                    try check(state.state == "completed" && state.expiry != nil && state.resumable,
                              "persisted worker \(worker) \(state.state) \(state.warning ?? state.message)")
                    try check(try !encoded(job.view()).contains(native(worker)), "native ID stays private")
                    let recent = manager.peers(offset: 0)["recent"] as! [JSON]
                    try check(recent.count == 1 && recent[0]["id"] as? String == id && id != previous, "recent dedup")
                    let sent = fixture.calls.last!
                    var args = nativeArgs[worker]!
                    if previous != nil {
                        args += [worker == .codex ? "resume" : worker == .claude ? "--resume" : "--session", native(worker)]
                        if worker == .opencode {
                            let lookup = fixture.calls[fixture.calls.count - 2]
                            try check(lookup.input.isEmpty && lookup.arguments == ["api","--standalone","session.get","--param","sessionID="+openID]
                                      && lookup.hardDeadline == sent.hardDeadline
                                      && lookup.idleLimit == sent.idleLimit, "preflight with shared deadline")
                        }
                    }
                    try check(sent.arguments == args && sent.input == prompt && sent.root == base.root &&
                              sent.environment["AGENT_TEAM_CHILD"] == "1", "verbatim native invocation")
                    previous = id
                }
            }
        }
    }

    static func failures(_ config: Configuration) throws {
        let info: JSON = ["id": openID, "location": ["directory": config.root]]
        try OpenCode.verify(info, id: openID, root: config.root)
        let bad: [[JSON]] = [[], [[:]], [["id": openID,"location":["directory":"/"]]], [["data":info,"error":"denied"]],
                             [["data": info, "id":openID]], [["data": ["id": "ses_other", "location":["directory":config.root]] as JSON]]]
        for reply in bad {
            let stub = Stub { _ in reply }
            let job = Job(target: .opencode, label: "", parent: nil)
            let failed = TaskManager.execute(job, "x", openID, "feedback", config, stub, nil)
            try check(failed.state == "failed" && stub.calls.count == 1 && stub.calls[0].input == "", "no fallback")
        }
        let job = Job(target: .opencode, label: "", parent: nil)
        let stopped = Stub { _ in job.stop(); return [info] }
        let cancelled = TaskManager.execute(job, "x", openID, "feedback", config, stopped, nil)
        try check(cancelled.state == "cancelled" && stopped.calls.count == 1, "cancel during preflight")
        let early = TaskManager.execute(job, "x", nil, "x", config, stopped, nil)
        try check(early.state == "cancelled" && stopped.calls.count == 1, "cancel before launch")
        let missing = Stub { _ in [["type":"result", "subtype":"success", "result":"done"]] }
        let manager = TaskManager(config, runner: missing)
        let task = try manager.delegate(.claude, prompt: "x", label: "")
        let id = task["id"] as! String
        try check(try !manager.find(id).snapshot(wait: 2).resumable, "no native ID")
        try rejects("resume incomplete") { _ = try manager.resume(id, prompt:"x") }
        let denied = Stub { _ in [["type":"result","subtype":"success","permission_denials":["denied"]]] }
        let blocked = TaskManager.execute(Job(target: .claude, label:"", parent:nil), "x", nil, "x", config, denied, nil)
        try check(blocked.state == "blocked", "permission denial")
        for prompt in ["   ", String(repeating: "x", count: maxPrompt + 1)] {
            try rejects("prompt validation") { _ = try manager.delegate(.claude, prompt: prompt, label: "") }
        }
        try rejects("invalid label") { _ = try manager.delegate(.claude, prompt: "x", label: "x\ny") }
        try rejects("self") { _ = try manager.delegate(.codex, prompt:"x", label:"") }
    }
}

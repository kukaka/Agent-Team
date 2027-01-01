import Foundation

struct Failure: Error { let description: String }
private var checks = 0

func check(_ ok: Bool, _ description: String) throws {
    guard ok else { throw Failure(description: description) }
    checks += 1
}

func rejects(_ description: String, _ action: () throws -> Void) throws {
    do { try action() } catch { checks += 1; return }
    throw Failure(description: description)
}

@main
struct UnitTests {
    static func main() {
        do { try run(); print("Passed \(checks) Swift unit checks") }
        catch { print("Failed: \(error)"); exit(1) }
    }

    static func packaging(_ root: URL, _ legacy: Tools) throws {
        let files = FileManager.default
        let support = root.appendingPathComponent("Application Support")
        let app = root.appendingPathComponent("Agent Team.app")
        let resource = "Contents/Helpers/agent-team-connector"
        let payload = app.appendingPathComponent(resource)
        let installed = Tools.connectorURL(in: support)
        try rejects("missing app resource never falls back to source") {
            _ = try ProjectChange(connectorFrom: app, to: installed)
        }
        try files.createDirectory(at: payload.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("broken".utf8).write(to: payload)
        try rejects("reject non-executable payload") {
            _ = try ProjectChange(connectorFrom: app, to: installed)
        }
        let data = Data([0xca, 0xfe, 0xba, 0xbe, 1])
        try data.write(to: payload)
        let install = try ProjectChange(connectorFrom: app, to: installed)
        try check(install.changed && !files.fileExists(atPath: installed.path), "planning does not install")
        try install.apply()
        try check(try Data(contentsOf: installed) == data, "install bundled bytes")
        try check(files.isExecutableFile(atPath: installed.path), "new connector executable")
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: installed.path)
        try ProjectChange(connectorFrom: app, to: installed).apply()
        try check(files.isExecutableFile(atPath: installed.path), "repair executable bit")
        let moved = root.appendingPathComponent("重命名.app")
        try files.moveItem(at: app, to: moved)
        try check(try !ProjectChange(connectorFrom: moved, to: installed).changed, "no reinstall after moving app")
        let revision = data + Data([2])
        try revision.write(to: moved.appendingPathComponent(resource))
        let update = try ProjectChange(connectorFrom: moved, to: installed)
        try update.apply()
        try check(try Data(contentsOf: installed) == revision, "update in place")
        try rejects("prevent stale update") { try update.apply() }

        var current = legacy
        current.connector = installed
        for host in Agent.allCases {
            let args = current.arguments(for: host, root: root, codexWrite: true, claudeEdits: true)
            func plan() throws -> ProjectChange {
                try ProjectChange(root: root, host: host, command: installed.path, arguments: args)
            }
            for filename in ["connector.py", "connector.pyz"] {
                let oldArgs = ["-B", root.appendingPathComponent(filename).path] + args + ["--lead-mode"]
                let previous = try ProjectChange(root: root, host: host, command: "/old/python3", arguments: oldArgs)
                try previous.apply()
                let migration = try plan()
                let config = String(decoding: migration.updated, as: UTF8.self)
                try check(migration.changed && !migration.removesPermission, "migrate without changing permissions")
                try check(config.contains(installed.path) && !config.contains("Agent Team.app/"), "stable MCP path")
                try check(!config.contains("python") && !config.contains("--lead-mode") && !config.contains("\"-B\""), "remove old command")
                try migration.apply()
                try check(try !plan().changed, "migration is idempotent")
                try files.removeItem(at: previous.url)
            }
        }
        try files.removeItem(at: installed)
        try files.createSymbolicLink(at: installed, withDestinationURL: moved.appendingPathComponent(resource))
        try rejects("reject symlinked install target") {
            _ = try ProjectChange(connectorFrom: moved, to: installed)
        }
    }

    static func run() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("测试 'a' " + UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let tools = Tools(paths: [.codex: "/bin/codex", .claude: "/bin/claude", .opencode: "/bin/opencode"],
                          connector: root.appendingPathComponent("agent-team-connector"))
        try packaging(root, tools)
        let app = URL(fileURLWithPath: "/Applications/ChatGPT.app", isDirectory: true)
        var guiOnly = tools
        guiOnly.paths[.codex] = nil
        try check(Lead.choices.count == 4 && Lead.desktop.host == Lead.cli(.codex).host, "two Codex launchers share MCP host")
        try check(try Lead.desktop.destination(tools: guiOnly, desktopApp: app, root: root) == .openFolder(root, in: app),
                  "desktop opens a project without CLI")
        try rejects("desktop never falls back to CLI") {
            _ = try Lead.desktop.destination(tools: tools, desktopApp: nil, root: root)
        }
        try rejects("CLI never falls back to desktop") {
            _ = try Lead.cli(.codex).destination(tools: guiOnly, desktopApp: app, root: root)
        }
        let script = LaunchDestination.terminalScript
        try check(script.components(separatedBy: "do script").count == 2, "one dedicated Terminal command")
        let steps = script.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        try check(steps.contains("launch") && steps.contains("do script launchLine") && steps.contains("activate")
                  && steps.firstIndex(of: "launch")! < steps.firstIndex(of: "do script launchLine")!
                  && steps.firstIndex(of: "do script launchLine")! < steps.firstIndex(of: "activate")!,
                  "activate only after creating the command window")
        for agent in Agent.allCases {
            let route = try Lead.cli(agent).destination(tools: tools, desktopApp: app, root: root)
            let expected = try terminalLine(project: root.path, executable: tools.paths[agent]!)
            try check(route == .terminal(expected), "CLI opens only its selected binary")
        }
        func change(_ agent: Agent, _ write: Bool = false) throws -> ProjectChange {
            let args = tools.arguments(for: agent, root: root, codexWrite: write, claudeEdits: write)
            return try ProjectChange(root: root, host: agent, command: tools.connector.path, arguments: args)
        }
        for host in Agent.allCases {
            let args = tools.arguments(for: host, root: root, codexWrite: false, claudeEdits: false)
            try check(args.contains(root.path) && args.contains(host.rawValue), "host and cwd")
            try check(args.contains("--timeout") && args.contains("1200") &&
                      args.contains("--idle-timeout") && args.contains("1800"), "default limits")
            let custom = tools.arguments(for: host, root: root, codexWrite: false, claudeEdits: false,
                                         timeout: 0, idleTimeout: 600)
            try check(custom.contains("0") && custom.contains("600"), "custom limits")
            try check(!args.contains(host.rawValue + "=/bin/" + host.rawValue), "exclude self")
            try check(!args.contains("--codex-write") && !args.contains("--claude-accept-edits"), "no escalation")
            try check(args.first == "serve" && !args.contains("--lead-mode"), "single role, native command")
            let draft = try change(host)
            try check(!files.fileExists(atPath: draft.url.path), "planning is read only")
            try draft.apply()
            try check(try !change(host).changed, "idempotence")
            try change(host, true).apply()
            try check(try !change(host, true).changed, "updated entry")
            try check(try change(host).removesPermission, "warn before switching permission scope")
            try files.removeItem(at: draft.url)
        }
        let codex = root.appendingPathComponent(".codex/config.toml")
        let claude = root.appendingPathComponent(".mcp.json")
        let open = root.appendingPathComponent("opencode.jsonc")
        let existing = "# user settings\n[profiles.a]\nmodel = \"keep\""
        try existing.write(to: codex, atomically: true, encoding: .utf8)
        try change(.codex).apply()
        try check(try String(contentsOf: codex).hasPrefix(existing), "TOML settings")
        let comment = """
        { // do not remove
          "other":{"servers":{}},
          "mcp":{"servers":{"remote":{"url":"https://example.org"},},},
        }
        """
        try comment.write(to: open, atomically: true, encoding: .utf8)
        try change(.opencode).apply()
        let edited = try String(contentsOf: open)
        try check(edited.contains("// do not remove") && edited.contains("https://example.org"), "JSONC comments")
        try check(try !change(.opencode).changed, "nested config intact")
        try change(.opencode, true).apply()
        try change(.opencode).apply()
        try check(try String(contentsOf: open) == edited, "JSONC updates preserve comments")
        try #"{"mcpServers":{"other":{"command":"local"}}}"#.write(to: claude, atomically: true, encoding: .utf8)
        let pending = try change(.claude)
        try check(String(decoding: pending.updated, as: UTF8.self).contains("local"), "sibling server")
        try "invalid json".write(to: claude, atomically: true, encoding: .utf8)
        try rejects("concurrent update") { try pending.apply() }
        try rejects("malformed config") { _ = try change(.claude) }
        try #"{"mcpServers":{"agent_team":{"command":"custom"}}}"#.write(to: claude, atomically: true, encoding: .utf8)
        try rejects("custom entry") { _ = try change(.claude) }
        try files.removeItem(at: claude)
        try files.createSymbolicLink(at: claude, withDestinationURL: codex)
        try rejects("symlink") { _ = try change(.claude) }
        try rejects("terminal controls") { _ = try terminalLine(project: "/tmp/x\ny", executable: "/bin/x") }
        let line = try terminalLine(project: "/tmp/a'b $(x)", executable: "/my cli")
        try check(line == "cd -- '/tmp/a'\\''b $(x)' && '/my cli'", "shell quoting")
    }
}

import Foundation

enum Agent: String, CaseIterable, Identifiable {
    case codex, claude, opencode
    var id: String { rawValue }
    var title: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude Code"
        case .opencode: return "OpenCode"
        }
    }
}

// Two launch destinations share one Codex MCP identity and session history.
enum Lead: Hashable {
    case desktop
    case cli(Agent)

    static let choices: [Lead] = [.desktop] + Agent.allCases.map(Lead.cli)

    var host: Agent {
        if case .cli(let agent) = self { return agent }
        return .codex
    }

    var title: String {
        switch self {
        case .desktop: return "Codex GUI"
        case .cli(.codex): return "Codex CLI"
        case .cli(let agent): return agent.title
        }
    }

    func destination(tools: Tools, desktopApp: URL?, root: URL) throws -> LaunchDestination {
        switch self {
        case .desktop:
            guard let app = desktopApp else { throw LauncherError("未找到包含 Codex 的 ChatGPT 桌面应用。") }
            return .openFolder(root, in: app)
        case .cli(let agent):
            guard let path = tools.paths[agent] else { throw LauncherError("未找到 \(title) 可执行文件。") }
            return .terminal(try terminalLine(project: root.path, executable: path))
        }
    }
}

enum LaunchDestination: Equatable {
    case openFolder(URL, in: URL)
    case terminal(String)

    // launch starts Terminal without its default 'run' event. Create a dedicated
    // window before activating the app, never send text into a user's open tab.
    static let terminalScript = """
    on run argv
        set launchLine to item 1 of argv
        tell application "Terminal"
            launch
            do script launchLine
            activate
        end tell
    end run
    """
}

struct LauncherError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

struct Tools {
    var paths: [Agent: String]
    var connector: URL

    static func connectorURL(in support: URL) -> URL {
        support.appendingPathComponent("Agent Team/agent-team-connector")
    }

    static func detect() -> Tools {
        let files = FileManager.default
        let home = files.homeDirectoryForCurrentUser
        var dirs = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        dirs += [home.path + "/.local/bin", home.path + "/.opencode/bin",
                 "/opt/homebrew/bin", "/usr/local/bin"]
        let node = home.appendingPathComponent(".nvm/versions/node")
        let versions = (try? files.contentsOfDirectory(atPath: node.path)) ?? []
        dirs += versions.sorted { $0.localizedStandardCompare($1) == .orderedDescending }
            .map { node.appendingPathComponent($0 + "/bin").path }
        for name in ["Codex", "ChatGPT"] {
            let base = "/Applications/\(name).app/Contents/Resources"
            dirs += [base + "/codex-cli/bin", base]
        }
        var paths = [Agent: String]()
        for agent in Agent.allCases {
            paths[agent] = dirs.lazy.map { $0 + "/" + agent.rawValue }
                .first(where: files.isExecutableFile(atPath:))
        }
        let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return Tools(paths: paths, connector: connectorURL(in: support))
    }

    func arguments(for host: Agent, root: URL, codexWrite: Bool, claudeEdits: Bool,
                   timeout: Int = 1200, idleTimeout: Int = 1800) -> [String] {
        var args = ["serve", "--host", host.rawValue, "--workspace", root.path,
                    "--timeout", String(timeout), "--idle-timeout", String(idleTimeout)]
        for agent in Agent.allCases where agent != host {
            if let path = paths[agent] { args += ["--bin", "\(agent.rawValue)=\(path)"] }
        }
        if codexWrite && host != .codex { args.append("--codex-write") }
        if claudeEdits && host != .claude { args.append("--claude-accept-edits") }
        return args
    }
}

typealias Object = [String: Any]

func json(_ value: Any) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
    return String(decoding: data, as: UTF8.self)
}

struct ProjectChange {
    let url: URL
    let original: Data?
    let updated: Data
    let removesPermission: Bool
    private let executable: Bool
    var changed: Bool {
        original != updated || (executable && !FileManager.default.isExecutableFile(atPath: url.path))
    }

    // Use a stable per-user path so moving the app never invalidates MCP configs.
    init(connectorFrom app: URL, to path: URL) throws {
        let resource = app.appendingPathComponent("Contents/Helpers/agent-team-connector")
        guard let payload = try? Data(contentsOf: resource),
              payload.starts(with: [0xca, 0xfe, 0xba, 0xbe]) || payload.starts(with: [0xcf, 0xfa, 0xed, 0xfe]) else {
            throw LauncherError("应用内的 Connector 缺失或损坏，请重新解压完整的 Agent Team.app。")
        }
        try Self.checkPath(path)
        url = path
        original = FileManager.default.fileExists(atPath: path.path) ? try Data(contentsOf: path) : nil
        updated = payload
        executable = true
        removesPermission = false
    }

    private static func configURL(root: URL, host: Agent) throws -> URL {
        let files = FileManager.default
        func exists(_ name: String) -> Bool { files.fileExists(atPath: root.appendingPathComponent(name).path) }
        let file: String
        switch host {
        case .codex: file = ".codex/config.toml"
        case .claude: file = ".mcp.json"
        case .opencode:
            guard !(exists("opencode.json") && exists("opencode.jsonc")) else {
                throw LauncherError("同时存在 opencode.json 和 opencode.jsonc，请手动合并。")
            }
            file = exists("opencode.json") ? "opencode.json" : "opencode.jsonc"
        }
        let path = root.appendingPathComponent(file)
        try checkPath(path)
        return path
    }

    private static func savedArguments(_ data: Data, _ host: Agent, _ path: URL) -> [String] {
        if host == .codex {
            let text = String(decoding: data, as: UTF8.self)
            guard let section = text.range(of: "[mcp_servers.agent_team]\n"),
                  let line = text[section.upperBound...].split(separator: "\n")
                    .prefix(while: { !$0.hasPrefix("[") }).first(where: { $0.hasPrefix("args = ") })
            else { return [] }
            let args = Data(line.dropFirst("args = ".count).utf8)
            return (try? JSONDecoder().decode([String].self, from: args)) ?? []
        }
        let options: JSONSerialization.ReadingOptions = path.pathExtension == "jsonc" ? [.json5Allowed] : []
        let config = try? JSONSerialization.jsonObject(with: data, options: options) as? Object
        let servers = (host == .claude ? config?["mcpServers"] : (config?["mcp"] as? Object)?["servers"]) as? Object
        let server = servers?["agent_team"] as? Object
        return server?[host == .claude ? "args" : "command"] as? [String] ?? []
    }

    init(root: URL, host: Agent, command: String, arguments: [String]) throws {
        let path = try Self.configURL(root: root, host: host)
        let before = FileManager.default.fileExists(atPath: path.path) ? try Data(contentsOf: path) : nil
        guard let input = String(data: before ?? Data(), encoding: .utf8) else {
            throw LauncherError("配置不是 UTF-8 文件，未写入。")
        }
        let output: String
        if host == .codex {
            let block = try "[mcp_servers.agent_team]\ncommand = \(json(command))\nargs = \(json(arguments))\nenv_vars = [\"AGENT_TEAM_CHILD\"]"
            output = try Self.toml(input, block)
        } else {
            let server: Object = host == .claude
                ? ["type": "stdio", "command": command, "args": arguments]
                : ["type": "local", "command": [command] + arguments, "protocol": "legacy"]
            let keys = host == .claude ? ["mcpServers"] : ["mcp", "servers"]
            output = try Self.merge(input, keys: keys, server: server, comments: path.pathExtension == "jsonc")
        }
        url = path
        original = before
        updated = Data(output.utf8)
        executable = false
        let previous = before.map { Self.savedArguments($0, host, path) } ?? []
        removesPermission = ["--codex-write", "--claude-accept-edits"].contains {
            previous.contains($0) && !arguments.contains($0)
        }
    }

    private static func checkPath(_ path: URL) throws {
        let files = FileManager.default
        for item in [path.deletingLastPathComponent(), path] {
            if (try? files.destinationOfSymbolicLink(atPath: item.path)) != nil {
                throw LauncherError("配置路径存在符号链接，请手动接入。")
            }
        }
        if files.fileExists(atPath: path.path),
           try path.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile != true {
            throw LauncherError("配置路径不是普通文件。")
        }
    }

    func apply() throws {
        guard changed else { return }
        try Self.checkPath(url)
        if executable {
            let files = FileManager.default
            let folder = url.deletingLastPathComponent()
            try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let staged = folder.appendingPathComponent(".install-" + UUID().uuidString)
            try updated.write(to: staged, options: .withoutOverwriting)
            defer { try? files.removeItem(at: staged) }
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: staged.path)
            if let before = original {
                guard try Data(contentsOf: url) == before else { throw LauncherError("Connector 已更新，请重新接入。") }
                guard rename(staged.path, url.path) == 0 else { throw LauncherError("无法更新 Connector。") }
            } else {
                try files.moveItem(at: staged, to: url)
            }
            return
        }
        if let before = original {
            guard try Data(contentsOf: url) == before else {
                throw LauncherError("配置刚刚发生了变化，请重新接入。")
            }
            try updated.write(to: url, options: .atomic)
        } else {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try updated.write(to: url, options: .withoutOverwriting)
        }
    }

    private static let conflict = LauncherError("已有不同的 agent_team 配置，未覆盖。请检查原条目或按 README 手动接入。")

    private static func isManaged(_ text: String) -> Bool {
        text.contains("/agent-team-connector\"") || text.contains("/connector.py\"") || text.contains("/connector.pyz\"")
    }

    private static func toml(_ input: String, _ block: String) throws -> String {
        let header = "# Agent Team — managed\n", footer = "\n# Agent Team — end"
        let managed = header + block + footer
        if input.contains(managed) { return input }
        if let start = input.range(of: header), let end = input.range(of: footer, range: start.upperBound..<input.endIndex) {
            let body = input[start.upperBound..<end.lowerBound]
            guard body.hasPrefix("[mcp_servers.agent_team]\ncommand = "),
                  body.split(separator: "\n").count == 4, isManaged(String(body)) else { throw conflict }
            return input.replacingCharacters(in: start.lowerBound..<end.upperBound, with: managed)
        }
        if input.contains("agent_team") {
            if input.contains(block) { return input }
            throw conflict
        }
        return input + (input.isEmpty ? "" : "\n\n") + managed + "\n"
    }

    // Preserve comments and whitespace. Accept an insertion only if reparsing
    // the entire edited document gives exactly the intended object.
    private static func merge(_ input: String, keys: [String], server: Object, comments: Bool) throws -> String {
        func parse(_ text: String) throws -> Object {
            let options: JSONSerialization.ReadingOptions = comments ? [.json5Allowed] : []
            guard let data = try JSONSerialization.jsonObject(with: Data(text.utf8), options: options) as? Object
            else { throw LauncherError("配置顶层应为 JSON 对象。") }
            return data
        }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{}" : input
        let root = try parse(text)
        var path = [String]()
        var previous: Object?
        func insert(_ object: Object, _ remaining: ArraySlice<String>) throws -> Object {
            var copy = object
            if let key = remaining.first {
                guard let nested = (copy[key] ?? Object()) as? Object else { throw conflict }
                if copy[key] != nil { path.append(key) }
                copy[key] = try insert(nested, remaining.dropFirst())
            } else {
                if let old = copy["agent_team"] {
                    guard let existing = old as? Object else { throw conflict }
                    previous = existing
                }
                copy["agent_team"] = server
            }
            return copy
        }
        let updated = try insert(root, keys[...])
        if NSDictionary(dictionary: updated).isEqual(to: root) { return input }
        let candidate: String
        if let previous {
            let old = try json(previous)
            guard isManaged(old), previous.keys.sorted() == server.keys.sorted(),
                  text.components(separatedBy: old).count == 2 else { throw conflict }
            candidate = try text.replacingOccurrences(of: old, with: json(server))
        } else {
            var parent = root
            for key in path {
                guard let next = parent[key] as? Object else { throw conflict }
                parent = next
            }
            var addition = server
            var field = "agent_team"
            for key in keys.dropFirst(path.count).reversed() {
                addition = [field: addition]
                field = key
            }
            let prefix = "\n" + String(repeating: "  ", count: path.count + 1)
            let line = try prefix + json(field) + ": " + json(addition) + (parent.isEmpty ? "\n" : ",")
            let pattern = path.last.map { "\"" + $0 + "\"\\s*:\\s*\\{" } ?? #"\{"#
            let regex = try NSRegularExpression(pattern: pattern)
            let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            for match in matches {
                guard let range = Range(match.range, in: text) else { continue }
                var test = text
                test.insert(contentsOf: line, at: range.upperBound)
                if let result = try? parse(test), NSDictionary(dictionary: result).isEqual(to: updated) {
                    return test.hasSuffix("\n") ? test : test + "\n"
                }
            }
            throw conflict
        }
        guard try NSDictionary(dictionary: parse(candidate)).isEqual(to: updated) else { throw conflict }
        return candidate
    }
}

func terminalLine(project: String, executable: String) throws -> String {
    guard executable.hasPrefix("/"), project.hasPrefix("/"),
          (project + executable).rangeOfCharacter(from: .controlCharacters) == nil else {
        throw LauncherError("启动路径必须为绝对路径且不能包含控制字符。")
    }
    func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    return "cd -- " + quote(project) + " && " + quote(executable)
}

import Foundation
import CoreFoundation

typealias JSON = [String: Any]
let connectorVersion = "0.7.0"
let maxPrompt = 32_000, maxResult = 24_000, maxLabel = 64, progressLimit = 240

enum Failure: Error {
    case invalid(String), blocked(String), cancelled, timeout, idleTimeout
    var message: String {
        switch self {
        case .invalid(let text), .blocked(let text): return text
        case .cancelled: return "Cancelled. Check the workspace for partial edits."
        case .timeout: return "Timed out. Check the workspace for partial edits."
        case .idleTimeout: return "No worker output within the idle limit. Check the workspace for partial edits."
        }
    }
}

func encoded(_ value: Any) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes])
    return String(decoding: data, as: UTF8.self)
}

func integer(_ any: Any?) -> Int? {
    guard let n = any as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
          !["d", "f"].contains(String(cString: n.objCType)) else { return nil }
    return Int(n.stringValue)
}

func validLabel(_ label: String) -> Bool {
    label.unicodeScalars.count <= maxLabel && label.unicodeScalars.allSatisfy {
        $0 == " " || (!CharacterSet.controlCharacters.contains($0) &&
                      !CharacterSet.whitespacesAndNewlines.contains($0))
    }
}

func resolved(_ path: String) -> String {
    if let canonical = realpath(path, nil) {
        defer { free(canonical) }
        return String(cString: canonical)
    }
    return URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
}

struct Configuration {
    var host: Worker
    var root: String
    /// Total ceiling for one delegation round. 0 means no ceiling.
    var timeout = 1200
    /// Seconds without any worker output before the round counts as stuck.
    var idleTimeout = 1800
    var days = 30
    var binaries: [Worker: String] = [:]
    var codexWrite = false
    var claudeEdits = false
    /// OpenCode runs against a per-task private server unless this is disabled explicitly.
    var opencodeServer = true
    var nested = ProcessInfo.processInfo.environment["AGENT_TEAM_CHILD"] == "1"

    var peers: [Worker] { Worker.allCases.filter { $0 != host } }

    static func parse(_ args: [String]) throws -> Configuration {
        let usage = Failure.invalid("Usage: agent-team-connector config|serve --host codex|claude|opencode --workspace PATH [--bin NAME=/PATH] [--timeout 1200] [--idle-timeout 1800] [--session-days 30] [--codex-write] [--claude-accept-edits] [--opencode-standalone]")
        guard let mode = args.first, ["serve", "config"].contains(mode) else { throw usage }
        var rest = args.dropFirst()
        var options: [String: String] = [:], paths: [Worker: String] = [:]
        while let flag = rest.popFirst() {
            if ["--codex-write", "--claude-accept-edits", "--opencode-standalone"].contains(flag) {
                options[flag] = "yes"
                continue
            }
            guard let value = rest.popFirst() else { throw usage }
            if flag == "--bin" {
                let pair = value.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard pair.count == 2, let worker = Worker(rawValue: String(pair[0])), pair[1].hasPrefix("/") else { throw usage }
                paths[worker] = String(pair[1])
            } else {
                guard ["--host", "--workspace", "--timeout", "--idle-timeout", "--session-days"].contains(flag) else { throw usage }
                options[flag] = value
            }
        }
        var directory: ObjCBool = false
        guard let host = Worker(rawValue: options["--host"] ?? ""),
              let path = options["--workspace"], !path.isEmpty, (mode == "config" || path.hasPrefix("/")),
              FileManager.default.fileExists(atPath: path, isDirectory: &directory), directory.boolValue,
              let timeout = Int(options["--timeout"] ?? "1200"), (0...86400).contains(timeout),
              let idle = Int(options["--idle-timeout"] ?? "1800"), (1...86400).contains(idle),
              let days = Int(options["--session-days"] ?? "30"), (0...3650).contains(days) else { throw usage }
        return Configuration(host: host, root: resolved(path), timeout: timeout, idleTimeout: idle, days: days, binaries: paths,
                             codexWrite: options["--codex-write"] != nil, claudeEdits: options["--claude-accept-edits"] != nil,
                             opencodeServer: options["--opencode-standalone"] == nil)
    }

    func executable(_ worker: Worker) -> String? {
        let paths: [String]
        if let path = binaries[worker] { paths = [path] }
        else {
            paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
                .filter { $0.hasPrefix("/") }.map { "\($0)/\(worker.rawValue)" }
        }
        return paths.first { path in
            var dir: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && !dir.boolValue &&
                FileManager.default.isExecutableFile(atPath: path)
        }
    }

    func render(command: String) throws -> String {
        var args = ["serve", "--host", host.rawValue, "--workspace", root, "--timeout", String(timeout),
                    "--idle-timeout", String(idleTimeout)]
        if days != 30 { args += ["--session-days", String(days)] }
        for peer in peers {
            if let path = executable(peer) { args += ["--bin", "\(peer.rawValue)=\(path)"] }
        }
        if codexWrite { args.append("--codex-write") }
        if claudeEdits { args.append("--claude-accept-edits") }
        if !opencodeServer { args.append("--opencode-standalone") }
        switch host {
        case .codex:
            return try "[mcp_servers.agent_team]\ncommand = \(encoded(command))\nargs = \(encoded(args))\nenv_vars = [\"AGENT_TEAM_CHILD\"]"
        case .claude:
            let server: JSON = ["type": "stdio", "command": command, "args": args]
            return try encoded(["mcpServers": ["agent_team": server]])
        case .opencode:
            let server: JSON = ["type": "local", "command": [command] + args, "protocol": "legacy"]
            return try encoded(["mcp": ["servers": ["agent_team": server]]])
        }
    }
}

public enum ConnectorCommand {
    public static func run() {
        let args = Array(CommandLine.arguments.dropFirst())
        do {
            let config = try Configuration.parse(args)
            if args.first == "config" {
                let executable = Bundle.main.executableURL?.path ?? CommandLine.arguments[0]
                print(try config.render(command: resolved(executable)))
            } else {
                MCPServer(manager: TaskManager(config)).serve()
            }
        } catch {
            let message = (error as? Failure)?.message ?? "Could not generate configuration"
            FileHandle.standardError.write(Data((message + "\n").utf8))
            exit(2)
        }
    }
}

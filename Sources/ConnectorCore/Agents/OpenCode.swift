import Foundation

struct OpenCode: AgentAdapter {
    let worker = Worker.opencode

    // Legacy path: a private server is started by the CLI itself and no event stream is available.
    func arguments(_ config: Configuration, resume: String?) -> [String] {
        var args = ["run", "--standalone", "--format", "json"]
        if let id = resume { args += ["--session", id] }
        return args
    }

    func arguments(_ config: Configuration, resume: String?, context: WorkerContext?) -> [String] {
        guard let context = context as? OpenCodeContext else { return arguments(config, resume: resume) }
        var args = ["run", "--server", context.serverURL, "--format", "json"]
        if let id = resume { args += ["--session", id] }
        return args
    }

    func environment(_ context: WorkerContext?) -> [String: String] {
        guard let context = context as? OpenCodeContext else { return [:] }
        return ["OPENCODE_PASSWORD": context.password]
    }

    // OpenCode can create a session for an unknown ID. Check it before sending feedback.
    static func lookup(_ id: String) -> [String] {
        ["api", "--standalone", "session.get", "--param", "sessionID=\(id)"]
    }

    func lookupArguments(_ session: String, _ context: WorkerContext?) -> [String]? {
        guard let context = context as? OpenCodeContext else { return OpenCode.lookup(session) }
        return ["api", "--server", context.serverURL, "session.get", "--param", "sessionID=\(session)"]
    }

    static func verify(_ event: JSON, id: String, root: String) throws {
        let invalid = Failure.invalid("OpenCode session missing or outside this workspace. No feedback sent.")
        let info: JSON
        if let data = event["data"] {
            guard (event["error"] ?? NSNull()) is NSNull, event["id"] == nil, event["location"] == nil,
                  let nested = data as? JSON else { throw invalid }
            info = nested
        } else { info = event }
        guard (info["error"] ?? NSNull()) is NSNull, info["id"] as? String == id,
              let path = (info["location"] as? JSON)?["directory"] as? String,
              path.hasPrefix("/"), !path.utf8.contains(0), resolved(path).utf8.elementsEqual(root.utf8)
        else { throw invalid }
    }

    func verify(_ event: JSON, session: String, root: String) throws {
        try OpenCode.verify(event, id: session, root: root)
    }

    /// Starts a private server on an ephemeral port and subscribes to its event stream.
    func begin(_ config: Configuration, _ job: Job) throws -> WorkerContext? {
        guard config.opencodeServer else { return nil }
        guard let binary = config.executable(.opencode) else {
            throw Failure.invalid("opencode executable unavailable.")
        }
        let password = OpenCodeServerKit.password()
        let context = OpenCodeContext(password: password)
        var env = ProcessInfo.processInfo.environment
        env["AGENT_TEAM_CHILD"] = "1"
        env["PWD"] = config.root
        env["OPENCODE_PASSWORD"] = password

        let serverOut = Pipe()
        let server = try OpenCodeServerKit.spawn(
            command: binary, arguments: ["serve", "--hostname", "127.0.0.1", "--port", "0"],
            root: config.root, environment: env,
            output: serverOut.fileHandleForWriting.fileDescriptor,
            closeOutput: serverOut.fileHandleForReading.fileDescriptor)
        context.adopt(server)
        context.adopt(serverOut.fileHandleForReading)
        try? serverOut.fileHandleForWriting.close()
        guard let url = OpenCodeServerKit.awaitURL(serverOut.fileHandleForReading, context,
                                                  deadline: monotonicTime + 15) else {
            context.finish()
            throw Failure.invalid("OpenCode server did not report a listening URL.")
        }
        context.setURL(url)

        if let curl = OpenCodeServerKit.curl {
            let streamOut = Pipe(), streamIn = Pipe()
            try? streamIn.fileHandleForWriting.write(contentsOf: Data(OpenCodeServerKit.curlConfig(password).utf8))
            if let stream = try? OpenCodeServerKit.spawn(
                command: curl, arguments: ["-sN", "-K", "-", url + "/api/event"],
                root: config.root, environment: env,
                input: streamIn.fileHandleForReading.fileDescriptor,
                closeInput: streamIn.fileHandleForWriting.fileDescriptor,
                output: streamOut.fileHandleForWriting.fileDescriptor,
                closeOutput: streamOut.fileHandleForReading.fileDescriptor) {
                context.adopt(stream)
                context.adopt(streamOut.fileHandleForReading)
                try? streamOut.fileHandleForWriting.close()
                try? streamIn.fileHandleForReading.close()
                try? streamIn.fileHandleForWriting.close()
                OpenCodeServerKit.stream(streamOut.fileHandleForReading, job: job, context: context)
            }
        }
        return context
    }

    func end(_ context: WorkerContext?) {
        (context as? OpenCodeContext)?.finish()
    }

    /// The server keeps executing after the CLI exits, so a stopped task is interrupted explicitly.
    func interrupt(_ session: String?, _ context: WorkerContext?, _ config: Configuration) {
        guard let context = context as? OpenCodeContext, let session,
              let binary = config.executable(.opencode) else { return }
        var env = ProcessInfo.processInfo.environment
        env["AGENT_TEAM_CHILD"] = "1"
        env["PWD"] = config.root
        env["OPENCODE_PASSWORD"] = context.password
        OpenCodeServerKit.oneShot(command: binary,
                                  arguments: ["api", "--server", context.serverURL, "session.interrupt",
                                              "--param", "sessionID=\(session)"],
                                  root: config.root, environment: env)
        usleep(200_000)
    }

    func feed(_ event: JSON, into turn: inout Turn) throws {
        let part = event["part"] as? JSON
        try turn.remember(event["sessionID"], for: worker)
        switch event["type"] as? String {
        case "error": throw Failure.invalid("OpenCode reported an error")
        case "step_start": turn.text = ""; turn.completed = false
        case "text":
            guard let fragment = part?["text"] as? String else { throw Failure.invalid("Invalid OpenCode text event") }
            turn.text.unicodeScalars.append(contentsOf: fragment.unicodeScalars.prefix(maxResult + 1 - turn.text.unicodeScalars.count))
        case "step_finish": turn.completed = ["stop", "end_turn"].contains(part?["reason"] as? String ?? "")
        default: break
        }
    }

    func progress(_ event: JSON) -> String? {
        let part = event["part"] as? JSON
        switch event["type"] as? String {
        case "step_start": return "step started"
        case "tool_use", "tool":
            let tool = part?["tool"] as? String ?? "tool"
            let status = (part?["state"] as? JSON)?["status"] as? String ?? ""
            return status.isEmpty ? "tool \(tool)" : "tool \(tool) \(status)"
        case "text": return part?["text"] as? String
        case "step_finish": return "step finished"
        default: return nil
        }
    }
}

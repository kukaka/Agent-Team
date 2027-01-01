import Foundation

struct OpenCode: AgentAdapter {
    let worker = Worker.opencode
    func arguments(_ config: Configuration, resume: String?) -> [String] {
        var args = ["run", "--standalone", "--format", "json"]
        if let id = resume { args += ["--session", id] }
        return args
    }

    // OpenCode can create a session for an unknown ID. Check it before sending feedback.
    static func lookup(_ id: String) -> [String] {
        ["api", "--standalone", "session.get", "--param", "sessionID=\(id)"]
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

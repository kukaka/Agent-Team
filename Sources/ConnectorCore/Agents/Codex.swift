struct Codex: AgentAdapter {
    let worker = Worker.codex
    func arguments(_ config: Configuration, resume: String?) -> [String] {
        var args = ["exec", "--json"]
        if config.codexWrite { args += ["--sandbox", "workspace-write"] }
        if let id = resume { args += ["resume", id] }
        return args
    }
    func feed(_ event: JSON, into turn: inout Turn) throws {
        switch event["type"] as? String {
        case "thread.started": try turn.remember(event["thread_id"], for: worker)
        case "turn.failed": throw Failure.invalid("Codex reported a failed turn")
        case "turn.started": turn.text = ""; turn.completed = false
        case "item.completed":
            if let item = event["item"] as? JSON, item["type"] as? String == "agent_message" {
                turn.text = item["text"] as? String ?? ""
            }
        case "turn.completed": turn.completed = true
        default: break
        }
    }

    func progress(_ event: JSON) -> String? {
        switch event["type"] as? String {
        case "thread.started": return "session started"
        case "turn.started": return "turn started"
        case "item.completed":
            guard let item = event["item"] as? JSON, let type = item["type"] as? String else { return nil }
            return item["text"] as? String ?? "item \(type)"
        case "turn.completed": return "turn completed"
        default: return nil
        }
    }
}

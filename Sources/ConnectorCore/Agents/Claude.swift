import Foundation

struct Claude: AgentAdapter {
    let worker = Worker.claude
    func arguments(_ config: Configuration, resume: String?) -> [String] {
        var args = ["-p", "--output-format", "json"]
        if config.claudeEdits { args += ["--permission-mode", "acceptEdits"] }
        if let id = resume { args += ["--resume", id] }
        return args
    }
    func feed(_ event: JSON, into turn: inout Turn) throws {
        guard event["type"] as? String == "result" else { return }
        guard event["subtype"] as? String == "success", event["is_error"] as? Bool != true else {
            throw Failure.invalid("Claude Code reported an unsuccessful result")
        }
        if let denials = event["permission_denials"], !(denials is NSNull),
           (denials as? [Any])?.isEmpty != true {
            throw Failure.blocked("Claude Code reported permission denials. Check local permissions and partial edits.")
        }
        try turn.remember(event["session_id"], for: worker)
        turn.text = event["result"] as? String ?? ""
        turn.completed = true
    }
}

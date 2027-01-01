import Foundation

enum Worker: String, CaseIterable {
    case codex, claude, opencode

    func accepts(_ session: String) -> Bool {
        if self != .opencode { return UUID(uuidString: session) != nil && session.utf8.count == 36 }
        return session.hasPrefix("ses_") && (5...132).contains(session.utf8.count) &&
            session.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) ||
                (97...122).contains($0) || $0 == 45 || $0 == 95 }
    }

    func adapter() -> AgentAdapter {
        switch self {
        case .codex: return Codex()
        case .claude: return Claude()
        case .opencode: return OpenCode()
        }
    }
}

protocol AgentAdapter {
    var worker: Worker { get }
    func arguments(_ config: Configuration, resume: String?) -> [String]
    func feed(_ event: JSON, into turn: inout Turn) throws
    /// Short progress line for status. Returning nil still counts as an event.
    func progress(_ event: JSON) -> String?
}

extension AgentAdapter {
    func progress(_ event: JSON) -> String? { nil }
}

struct Turn {
    let expected: String?
    var session: String?
    var text = ""
    var completed = false

    mutating func remember(_ value: Any?, for worker: Worker) throws {
        guard let value = value, !(value is NSNull) else { return }
        guard let id = value as? String, worker.accepts(id) else { throw Failure.invalid("Invalid native session ID") }
        guard (expected ?? id) == id, (session ?? id) == id else {
            throw Failure.invalid("Native session ID changed. Check the workspace for partial edits.")
        }
        session = id
    }

    func answer() throws -> String {
        if expected != nil && session == nil { throw Failure.invalid("CLI did not confirm the resumed session.") }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard completed && !value.isEmpty else { throw Failure.invalid("Missing final answer or incomplete CLI event stream") }
        if value.unicodeScalars.count > maxResult {
            return String(value.unicodeScalars.prefix(maxResult)) + "\n[truncated]"
        }
        return value
    }
}

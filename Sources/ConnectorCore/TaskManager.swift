import Foundation
import CNative

func newID() -> String { UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }

struct Outcome {
    var state = "running"
    var message = ""
    var session: String?
    var expiry: Int?
    var warning: String?

    // Any finished task that confirmed a native session can be continued, not only completed ones.
    var resumable: Bool {
        state != "running" && session != nil && (expiry ?? Int.max) > Int(Date().timeIntervalSince1970)
    }
}

final class Job {
    let id: String
    let target: Worker
    let label: String
    let parent: String?
    let restored: Bool
    private let condition = NSCondition()
    private var result: Outcome
    private var cancelled = false
    private let started = monotonicTime
    private var events = 0
    private var lastText = ""
    private var invocation: Invocation?

    init(target: Worker, label: String, parent: String?) {
        id = newID()
        self.target = target
        self.label = label
        self.parent = parent
        restored = false
        result = Outcome()
    }

    init(_ saved: Mapping) {
        id = saved.id
        target = saved.target
        label = saved.label
        parent = saved.parent
        restored = true
        result = Outcome(state: "completed", session: saved.session, expiry: saved.expires)
    }

    // Progress stays bounded and memory-only: it never reaches the session store or the final answer.
    func note(_ text: String?) {
        condition.lock()
        defer { condition.unlock() }
        events += 1
        guard let text, !text.isEmpty else { return }
        lastText = String(text.unicodeScalars.suffix(progressLimit))
    }

    private func progressView() -> JSON {
        condition.lock()
        defer { condition.unlock() }
        return ["elapsed_seconds": Int(monotonicTime - started), "events": events, "last_text": lastText]
    }

    func attach(_ current: Invocation) {
        condition.lock()
        invocation = current
        condition.unlock()
    }

    /// Forwards an out-of-band liveness signal, such as an event stream heartbeat.
    func beat(_ source: String) {
        condition.lock()
        let current = invocation
        condition.unlock()
        current?.beat(source)
    }

    private func heartbeatView() -> JSON? {
        condition.lock()
        let current = invocation
        condition.unlock()
        guard let current else { return nil }
        var info: JSON = ["idle_seconds": Int(current.idleSeconds()), "idle_limit": Int(current.idleLimit),
                          "last_signal": current.lastSource]
        if let hard = current.hardDeadline { info["hard_limit_seconds"] = Int(max(0, hard - monotonicTime)) }
        return info
    }

    func stop() {
        condition.lock()
        cancelled = true
        condition.unlock()
    }

    func stopped() -> Bool {
        condition.lock()
        defer { condition.unlock() }
        return cancelled
    }

    func finish(_ outcome: Outcome) {
        condition.lock()
        result = outcome
        condition.broadcast()
        condition.unlock()
    }

    func snapshot(wait: TimeInterval = 0) -> Outcome {
        condition.lock()
        defer { condition.unlock() }
        if wait > 0 {
            let deadline = Date().addingTimeInterval(wait)
            while result.state == "running" && condition.wait(until: deadline) {}
        }
        return result
    }

    func view(_ outcome: Outcome? = nil) -> JSON {
        let current = outcome ?? snapshot()
        var info: JSON = ["id": id, "target": target.rawValue, "state": current.state]
        if !label.isEmpty { info["label"] = label }
        if let parent = parent { info["parent_id"] = parent }
        if !current.message.isEmpty { info["message"] = current.message }
        if current.state == "running" {
            info["progress"] = progressView()
            if let heartbeat = heartbeatView() { info["heartbeat"] = heartbeat }
        }
        if current.state != "running" {
            info["resumable"] = current.resumable
            info["persisted"] = current.resumable && current.expiry != nil
            if let expiry = current.expiry { info["expires_at"] = timestamp(expiry) }
            if restored { info["restored"] = true }
            if let warning = current.warning { info["storage_warning"] = warning }
        }
        return info
    }
}

// The RPC loop owns the history. Only the cancellation bit and a completed
// outcome cross the boundary between the server and a worker.
final class TaskManager {
    let config: Configuration
    let store: SessionStore?
    let runner: Running
    private var jobs: [Job] = []

    init(_ config: Configuration, runner: Running = ProcessRunner(), base: URL? = nil) {
        self.config = config
        self.runner = runner
        store = config.days == 0 || config.nested ? nil : SessionStore(config, base: base)
        store?.cleanup()
    }

    func peers(offset: Int) -> JSON {
        let available = Dictionary(uniqueKeysWithValues: config.peers.map { ($0.rawValue, config.executable($0) != nil) })
        let active = jobs.compactMap { job -> JSON? in
            let value = job.snapshot()
            return value.state == "running" ? job.view(value) : nil
        }
        var data: JSON = ["host": config.host.rawValue, "workspace": config.root, "mode": config.nested ? "worker" : "lead",
                          "available": available, "nested": config.nested, "active": active, "recent": [JSON]()]
        do {
            let recent = try store?.records() ?? []
            data["recent"] = recent.dropFirst(offset).prefix(10).map(\.summary)
            if recent.count - offset > 10 { data["next_offset"] = offset + 10 }
            var resumable: JSON = [:]
            for record in recent where resumable[record.target.rawValue] == nil {
                resumable[record.target.rawValue] = record.summary
            }
            data["last_resumable"] = resumable
        } catch { data["storage_warning"] = SessionStore.warning }
        if !config.nested {
            data["lead_rules"] = [
                "Run workers only through delegate, resume, status and cancel. Never start a worker CLI from the shell.",
                "While a task runs, call status with the largest allowed wait_seconds and do nothing else. Never read worker files, logs or processes to check progress.",
                "Reuse the worker session: for follow-up work in the same conversation call resume with the most recent finished task ID.",
                "Label every delegation and ask for long reports as a file path plus a short summary."
            ]
        }
        return data
    }

    func find(_ id: String) throws -> Job {
        if let job = jobs.first(where: { $0.id == id }) { return job }
        do {
            if let mapping = try store?.records(id: id).first { return Job(mapping) }
        } catch { throw Failure.invalid(SessionStore.warning) }
        throw Failure.invalid("Unknown or expired task ID for this workspace, host and permission configuration")
    }

    func delegate(_ target: Worker, prompt: String, label: String) throws -> JSON {
        guard validLabel(label) else { throw Failure.invalid("Use a single-line label of at most 64 characters") }
        return try start(target, prompt, label.trimmingCharacters(in: .whitespaces), parent: nil)
    }

    func resume(_ id: String, prompt: String) throws -> JSON {
        let job = try find(id)
        guard job.snapshot().resumable else {
            throw Failure.invalid("Resume requires a finished task with resumable=true")
        }
        return try start(job.target, prompt, job.label, parent: job)
    }

    private func start(_ target: Worker, _ prompt: String, _ label: String, parent: Job?) throws -> JSON {
        guard !config.nested else { throw Failure.invalid("Nested delegation is disabled") }
        guard config.host != target else { throw Failure.invalid("Choose a registered peer other than the host") }
        guard prompt.unicodeScalars.count <= maxPrompt,
              !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure.invalid("Provide a non-empty task of at most 32000 characters")
        }
        guard let binary = config.executable(target) else { throw Failure.invalid("\(target.rawValue) executable unavailable.") }
        let fd = open(config.root, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.invalid("Workspace unavailable") }
        guard workspace_lock(fd) == 0 else {
            let busy = errno == EWOULDBLOCK
            close(fd)
            throw Failure.invalid(busy ? "Workspace busy. Wait for the existing delegation." : "Workspace lock unavailable")
        }
        let job = Job(target: target, label: label, parent: parent?.id)
        let initial = job.view()
        if jobs.count >= 32 { jobs.removeFirst() }
        jobs.append(job)
        let session = parent?.snapshot().session
        Task.detached { [config, runner, store] in
            let outcome = Self.execute(job, binary, session, prompt, config, runner, store)
            close(fd)
            job.finish(outcome)
        }
        return initial
    }

    static func execute(_ job: Job, _ binary: String, _ session: String?, _ prompt: String,
                        _ config: Configuration, _ runner: Running, _ store: SessionStore?) -> Outcome {
        let started = monotonicTime
        let hardDeadline = config.timeout == 0 ? nil : started + Double(config.timeout)
        let idleLimit = Double(config.idleTimeout)
        func invoke(_ args: [String], _ input: String, _ overrides: [String: String],
                    _ receive: (JSON) throws -> Void) throws {
            let request = Invocation(command: binary, arguments: args, root: config.root, input: input,
                                     hardDeadline: hardDeadline, idleLimit: idleLimit, stopped: job.stopped,
                                     grace: job.target == .claude ? 5 : 0.5, overrides: overrides)
            job.attach(request)
            try request.check()
            try runner.run(request, receive: receive)
            try request.check()
        }
        // A confirmed native session survives every ending, so a stopped or failed task can be continued.
        func persist(_ result: inout Outcome) {
            guard let native = result.session, let store = store else { return }
            do {
                result.expiry = try store.save(id: job.id, target: job.target, session: native, parent: job.parent, label: job.label)
            } catch { result.warning = SessionStore.warning + " Only resumable in this process." }
        }
        let adapter = job.target.adapter()
        var context: WorkerContext?
        var turn = Turn(expected: session)
        do {
            context = try adapter.begin(config, job)
            if let id = session, let lookup = adapter.lookupArguments(id, context) {
                var checked = false
                try invoke(lookup, "", adapter.environment(context)) { event in
                    try adapter.verify(event, session: id, root: config.root)
                    checked = true
                }
                guard checked else { throw Failure.invalid("Session lookup returned no data. No feedback sent.") }
            }
            try invoke(adapter.arguments(config, resume: session, context: context), prompt,
                       adapter.environment(context)) { event in
                try adapter.feed(event, into: &turn)
                job.note(adapter.progress(event))
            }
            var result = Outcome(state: "completed", message: try turn.answer(), session: turn.session)
            persist(&result)
            adapter.end(context)
            return result
        } catch let failure as Failure {
            // A worker that owns its own server keeps executing, so stop the session before the teardown.
            adapter.interrupt(turn.session, context, config)
            adapter.end(context)
            let state: String
            switch failure {
            case .invalid: state = "failed"
            case .blocked: state = "blocked"
            case .cancelled: state = "cancelled"
            case .timeout, .idleTimeout: state = "timed_out"
            }
            var result = Outcome(state: state, message: failure.message, session: turn.session)
            persist(&result)
            return result
        } catch {
            adapter.interrupt(turn.session, context, config)
            adapter.end(context)
            var result = Outcome(state: "failed", message: "Unexpected worker failure", session: turn.session)
            persist(&result)
            return result
        }
    }

    func shutdown() {
        let running = jobs.filter { $0.snapshot().state == "running" }
        for job in running { job.stop() }
        for job in running { _ = job.snapshot(wait: 3) }
    }
}

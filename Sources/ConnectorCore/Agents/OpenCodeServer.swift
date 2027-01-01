import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

/// Per-task private OpenCode server and its event stream. Nothing here is persisted or logged.
final class OpenCodeContext: WorkerContext {
    let password: String
    private let lock = NSLock()
    private var url = ""
    private var pids: [pid_t] = []
    private var handles: [FileHandle] = []
    private var finished = false

    init(password: String) { self.password = password }

    var serverURL: String {
        lock.lock()
        defer { lock.unlock() }
        return url
    }

    func setURL(_ value: String) {
        lock.lock()
        url = value
        lock.unlock()
    }

    func adopt(_ pid: pid_t) {
        lock.lock()
        pids.append(pid)
        lock.unlock()
    }

    /// Keeps a pipe end alive for the whole task. A released FileHandle would close the
    /// descriptor and the number could be reused by a later pipe.
    func adopt(_ handle: FileHandle) {
        lock.lock()
        handles.append(handle)
        lock.unlock()
    }

    var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return finished
    }

    /// Stops the event stream and the server, each in its own process group, then closes the pipes.
    func finish() {
        lock.lock()
        let currentPids = pids, currentHandles = handles
        pids = []
        handles = []
        finished = true
        lock.unlock()
        for pid in currentPids { ProcessRunner.terminate(pid) }
        // Readers poll the finished flag, so give them a moment to leave before descriptors close.
        usleep(150_000)
        for handle in currentHandles { try? handle.close() }
    }
}

enum OpenCodeServerKit {
    private static let ioError = Failure.invalid("Could not launch the OpenCode server. Check installation and permissions.")

    /// Random per-task password. It only travels through the child environment.
    static func password() -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        var characters = [Character]()
        for _ in 0..<32 { characters.append(alphabet[Int.random(in: 0..<alphabet.count)]) }
        return String(characters)
    }

    /// "server listening on http://127.0.0.1:52108" -> "http://127.0.0.1:52108"
    static func listeningURL(_ line: String) -> String? {
        guard let range = line.range(of: "http://127.0.0.1:") else { return nil }
        let rest = line[range.lowerBound...]
        let url = rest.prefix { $0 != " " && $0 != "\n" && $0 != "\r" && $0 != "\t" }
        let port = url.dropFirst("http://127.0.0.1:".count)
        guard !port.isEmpty, port.allSatisfy(\.isNumber) else { return nil }
        return String(url)
    }

    /// SSE comment frames such as ": heartbeat" carry no payload but prove the stream is alive.
    static func isKeepalive(_ line: String) -> Bool {
        line.hasPrefix(":")
    }

    /// "data: {...}" -> event object. Returns nil for comments, blanks and malformed frames.
    static func frame(_ line: String) -> JSON? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard let data = payload.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? JSON else { return nil }
        return object
    }

    /// Short progress line for a server event. Only the fields the lead needs are read.
    static func progress(_ event: JSON) -> String? {
        guard let type = event["type"] as? String else { return nil }
        let data = event["data"] as? JSON ?? [:]
        switch type {
        case "shell.created":
            let info = data["info"] as? JSON ?? [:]
            return "shell started: \(info["command"] as? String ?? "")"
        case "shell.exited":
            return "shell exited (\(data["exit"].map { "\($0)" } ?? ""))"
        case "session.tool.input.started", "session.tool.input.ended", "session.tool.called",
             "session.tool.progress", "session.tool.success", "session.tool.failed":
            return type.replacingOccurrences(of: "session.tool.", with: "tool ")
        case "session.step.started": return "step started"
        case "session.step.first-token": return "first token"
        case "session.step.streamed", "session.step.ended", "session.step.failed": return type
        case "session.text.delta": return data["delta"] as? String
        case "session.usage.updated":
            guard let tokens = data["tokens"] as? JSON else { return "usage updated" }
            return "tokens in \(tokens["input"] ?? 0) out \(tokens["output"] ?? 0)"
        case "session.execution.started": return "execution started"
        case "session.execution.interrupted": return "execution interrupted"
        default: return nil
        }
    }

    /// Spawns a child in its own process group with stdout on `output`. stdin comes from `input`
    /// when given, otherwise from /dev/null; stderr always goes to /dev/null.
    static func spawn(command: String, arguments: [String], root: String, environment: [String: String],
                      input: Int32? = nil, closeInput: Int32? = nil,
                      output: Int32, closeOutput: Int32) throws -> pid_t {
        #if os(Linux)
        var actions = posix_spawn_file_actions_t()
        var attributes = posix_spawnattr_t()
        #else
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        #endif
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw ioError }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attributes) == 0 else { throw ioError }
        defer { posix_spawnattr_destroy(&attributes) }
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for sig in [SIGTERM, SIGINT, SIGPIPE] { sigaddset(&defaults, sig) }
        var mask = sigset_t()
        sigemptyset(&mask)
        var flags = Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK)
        #if os(macOS)
        flags |= Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)
        #endif
        let stdinReady: Bool
        if let input {
            stdinReady = posix_spawn_file_actions_adddup2(&actions, input, STDIN_FILENO) == 0
        } else {
            stdinReady = posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0
        }
        guard posix_spawnattr_setflags(&attributes, flags) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0,
              posix_spawnattr_setsigdefault(&attributes, &defaults) == 0,
              posix_spawnattr_setsigmask(&attributes, &mask) == 0,
              posix_spawn_file_actions_addchdir_np(&actions, root) == 0,
              posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO) == 0,
              posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0,
              stdinReady
        else { throw ioError }
        for fd in [input, output, closeInput, closeOutput].compactMap({ $0 }) where fd > STDERR_FILENO {
            guard posix_spawn_file_actions_addclose(&actions, fd) == 0 else { throw ioError }
        }
        var argv = ([command] + arguments).map { strdup($0) }
        var env = environment.map { strdup("\($0.key)=\($0.value)") }
        defer { for ptr in argv + env { free(ptr) } }
        guard !argv.contains(nil), !env.contains(nil) else { throw ioError }
        argv.append(nil)
        env.append(nil)
        var pid: pid_t = 0
        guard posix_spawn(&pid, command, &actions, &attributes, &argv, &env) == 0, pid > 0 else { throw ioError }
        return pid
    }

    /// Reads the server's startup line, then keeps draining stdout so the server never blocks.
    static func awaitURL(_ handle: FileHandle, _ context: OpenCodeContext, deadline: TimeInterval) -> String? {
        let fd = handle.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: 4096)
        var pending = Data()
        var found: String?
        while monotonicTime < deadline, !context.isFinished {
            let n = read(fd, &buffer, buffer.count)
            if n > 0 {
                pending.append(contentsOf: buffer.prefix(n))
                while let index = pending.firstIndex(of: 10) {
                    let line = String(decoding: pending.prefix(index), as: UTF8.self)
                    pending.removeSubrange(...index)
                    if found == nil { found = listeningURL(line) }
                }
                if found != nil { break }
            } else if n == 0 {
                break
            } else if errno == EAGAIN || errno == EINTR {
                usleep(20_000)
            } else {
                break
            }
        }
        guard found != nil else { return nil }
        Thread { drain(fd, context) }.start()
        return found
    }

    private static func drain(_ fd: Int32, _ context: OpenCodeContext) {
        var sink = [UInt8](repeating: 0, count: 8192)
        while !context.isFinished {
            let n = read(fd, &sink, sink.count)
            if n > 0 { continue }
            if n == 0 { return }
            if errno == EAGAIN || errno == EINTR { usleep(50_000); continue }
            return
        }
    }

    /// Consumes the event stream: every byte is a heartbeat, data frames become progress.
    /// The descriptor stays owned by the context, so this reader never closes it.
    static func stream(_ handle: FileHandle, job: Job, context: OpenCodeContext) {
        let fd = handle.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return }
        Thread {
            var buffer = [UInt8](repeating: 0, count: 16384)
            var pending = Data()
            while !context.isFinished {
                let n = read(fd, &buffer, buffer.count)
                if n > 0 {
                    job.beat("event")
                    pending.append(contentsOf: buffer.prefix(n))
                    while let index = pending.firstIndex(of: 10) {
                        let line = String(decoding: pending.prefix(index), as: UTF8.self)
                        pending.removeSubrange(...index)
                        if isKeepalive(line) { continue }
                        guard let event = frame(line) else { continue }
                        job.note(progress(event))
                    }
                    continue
                }
                if n == 0 { return }
                if errno == EAGAIN || errno == EINTR { usleep(50_000); continue }
                return
            }
        }.start()
    }

    /// One-shot helper call, used for the graceful interrupt.
    static func oneShot(command: String, arguments: [String], root: String, environment: [String: String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: root)
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return }
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning && Date() < deadline { usleep(20_000) }
        if process.isRunning { process.terminate() }
    }

    /// curl reads its credentials from stdin, so the password never appears in the argument list.
    static func curlConfig(_ password: String) -> String {
        "user = \"opencode:\(password)\"\n"
    }

    static var curl: String? {
        let path = "/usr/bin/curl"
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }
}

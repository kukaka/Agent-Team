import Foundation
import CNative
#if os(Linux)
import Glibc
#else
import Darwin
#endif

var monotonicTime: TimeInterval { ProcessInfo.processInfo.systemUptime }

struct Lines {
    let limit: Int
    private var buffer = Data()
    init(limit: Int) { self.limit = limit }

    mutating func append(_ bytes: Data, receive: (Data) throws -> Void) throws {
        var start = bytes.startIndex
        while start < bytes.endIndex {
            let end = bytes[start...].firstIndex(of: 10) ?? bytes.endIndex
            guard end - start <= limit - buffer.count else { throw Failure.invalid("Input line too large") }
            buffer.append(contentsOf: bytes[start..<end])
            if end < bytes.endIndex {
                try receive(buffer)
                buffer.removeAll(keepingCapacity: true)
            }
            start = end + 1
        }
    }

    mutating func finish(_ receive: (Data) throws -> Void) throws {
        if !buffer.isEmpty { try receive(buffer) }
        buffer.removeAll()
    }
}

/// One worker process. Any output byte is a heartbeat: it proves the worker is still producing.
final class Invocation {
    let command: String
    let arguments: [String]
    let root: String
    let input: String
    /// Absolute ceiling for the whole round. nil means no total limit.
    let hardDeadline: TimeInterval?
    /// Seconds without any worker output before the round counts as stuck.
    let idleLimit: TimeInterval
    let stopped: () -> Bool
    /// Seconds between SIGTERM and SIGKILL, so a worker can run its shutdown hooks.
    let grace: TimeInterval
    /// Extra environment for the worker only. Never written to disk, logs or tool results.
    let overrides: [String: String]

    private let lock = NSLock()
    private var lastSignal: TimeInterval
    private var signalSource = "start"

    init(command: String, arguments: [String], root: String, input: String,
         hardDeadline: TimeInterval?, idleLimit: TimeInterval, stopped: @escaping () -> Bool,
         grace: TimeInterval = 0.5, overrides: [String: String] = [:]) {
        self.command = command
        self.arguments = arguments
        self.root = root
        self.input = input
        self.hardDeadline = hardDeadline
        self.idleLimit = idleLimit
        self.stopped = stopped
        self.grace = grace
        self.overrides = overrides
        lastSignal = monotonicTime
    }

    func beat(_ source: String) {
        lock.lock()
        lastSignal = monotonicTime
        signalSource = source
        lock.unlock()
    }

    func idleSeconds() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return monotonicTime - lastSignal
    }

    var lastSource: String {
        lock.lock()
        defer { lock.unlock() }
        return signalSource
    }

    func check() throws {
        if stopped() { throw Failure.cancelled }
        if let hardDeadline, monotonicTime >= hardDeadline { throw Failure.timeout }
        if idleSeconds() >= idleLimit { throw Failure.idleTimeout }
    }

    var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["AGENT_TEAM_CHILD"] = "1"
        env["PWD"] = root
        for (key, value) in overrides { env[key] = value }
        return env
    }
}

protocol Running {
    func run(_ request: Invocation, receive: (JSON) throws -> Void) throws
}

struct ProcessRunner: Running {
    private let ioError = Failure.invalid("CLI I/O failure. Check executable, permissions and event size.")

    private func spawn(_ request: Invocation, input: Int32, output: Int32, errorOutput: Int32,
                       closeInput: Int32, closeOutput: Int32, closeError: Int32) throws -> pid_t {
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
        guard posix_spawnattr_setflags(&attributes, flags) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0,
              posix_spawnattr_setsigdefault(&attributes, &defaults) == 0,
              posix_spawnattr_setsigmask(&attributes, &mask) == 0,
              posix_spawn_file_actions_addchdir_np(&actions, request.root) == 0,
              posix_spawn_file_actions_adddup2(&actions, input, STDIN_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&actions, errorOutput, STDERR_FILENO) == 0
        else { throw ioError }
        for fd in [input, output, errorOutput, closeInput, closeOutput, closeError] where fd > STDERR_FILENO {
            guard posix_spawn_file_actions_addclose(&actions, fd) == 0 else { throw ioError }
        }
        var argv = ([request.command] + request.arguments).map { strdup($0) }
        var env = request.environment.map { strdup("\($0.key)=\($0.value)") }
        defer { for ptr in argv + env { free(ptr) } }
        guard !argv.contains(nil), !env.contains(nil) else { throw ioError }
        argv.append(nil)
        env.append(nil)
        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, request.command, &actions, &attributes, &argv, &env)
        guard spawned == 0, pid > 0
        else {
            let reason = spawned == 0 ? "no process id" : String(cString: strerror(spawned))
            throw Failure.invalid("Could not launch the selected CLI (\(reason)). Check installation and permissions.")
        }
        return pid
    }

    func run(_ request: Invocation, receive: (JSON) throws -> Void) throws {
        try request.check()
        let input = Pipe(), output = Pipe(), errorPipe = Pipe()
        let writer = input.fileHandleForWriting, reader = output.fileHandleForReading
        let errorReader = errorPipe.fileHandleForReading
        let pid = try spawn(request, input: input.fileHandleForReading.fileDescriptor,
                            output: output.fileHandleForWriting.fileDescriptor,
                            errorOutput: errorPipe.fileHandleForWriting.fileDescriptor,
                            closeInput: writer.fileDescriptor, closeOutput: reader.fileDescriptor,
                            closeError: errorReader.fileDescriptor)
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
        try? errorPipe.fileHandleForWriting.close()
        var status: Int32 = 0
        var reaped = false
        defer {
            try? writer.close()
            try? reader.close()
            try? errorReader.close()
            if !reaped {
                // Keep the child unreaped until the group is stopped to avoid PID reuse.
                let wait = min(request.grace, 30) * 1_000_000
                Self.terminate(pid, pause: { usleep(useconds_t(wait)) })
                while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
            }
        }
        for fd in [reader.fileDescriptor, errorReader.fileDescriptor] {
            guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw ioError }
        }
        try exchange(request, writer: writer, reader: reader, errorReader: errorReader, receive: receive)
        while !reaped {
            try request.check()
            drain(errorReader.fileDescriptor, request)
            let result = waitpid(pid, &status, WNOHANG)
            if result == pid { reaped = true }
            else if result == -1 && errno != EINTR { throw ioError }
            else { usleep(20_000) }
        }
        // A cancel or timeout that raced with the child's exit still wins over a generic failure.
        try request.check()
        guard status == 0 else {
            throw Failure.invalid("CLI exited unsuccessfully (status \(status >> 8), signal \(status & 127)). Check authentication, project trust and configuration.")
        }
    }

    // Worker stderr is drained so the child never blocks, and counted as a heartbeat, never forwarded.
    // Returns false once the stream is finished, so the caller stops polling a closed pipe.
    @discardableResult
    private func drain(_ fd: Int32, _ request: Invocation) -> Bool {
        var buffer = [UInt8](repeating: 0, count: 16384)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n > 0 { request.beat("stderr"); continue }
            return n < 0 && (errno == EAGAIN || errno == EINTR)
        }
    }

    static func terminate(_ pid: pid_t, send: (pid_t, Int32) -> Int32 = kill,
                          pause: () -> Void = { usleep(500_000) }) {
        guard pid > 0, send(-pid, SIGTERM) == 0 else { return }
        pause()
        _ = send(-pid, SIGKILL)
    }

    // Multiplex the two pipes so a large prompt and a burst of events cannot
    // block each other. Never echo stderr, intermediate reasoning or raw events.
    func exchange(_ request: Invocation, writer: FileHandle, reader: FileHandle, errorReader: FileHandle,
                  receive: (JSON) throws -> Void) throws {
        let data = Data(request.input.utf8)
        var offset = 0, input = writer.fileDescriptor
        let output = reader.fileDescriptor
        var errorOutput = errorReader.fileDescriptor
        guard fcntl(input, F_SETFL, O_NONBLOCK) == 0 else { throw ioError }
        var buffer = [UInt8](repeating: 0, count: 16384)
        var lines = Lines(limit: 8 * 1024 * 1024)
        func parse(_ bytes: Data) throws {
            guard bytes.contains(where: { ![9, 13, 32].contains($0) }) else { return }
            guard let event = (try? JSONSerialization.jsonObject(with: bytes)) as? JSON else {
                throw Failure.invalid("Unexpected CLI output. Check the installed CLI version.")
            }
            try receive(event)
        }
        while true {
            try request.check()
            if offset == data.count && input >= 0 {
                try writer.close()
                input = -1
            }
            var fds = [pollfd(fd: output, events: Int16(POLLIN), revents: 0),
                       pollfd(fd: input, events: Int16(POLLOUT), revents: 0),
                       pollfd(fd: errorOutput, events: Int16(POLLIN), revents: 0)]
            if poll(&fds, 3, 50) < 0 {
                if errno == EINTR { continue }
                throw ioError
            }
            if fds[2].revents != 0, errorOutput >= 0, !drain(errorOutput, request) { errorOutput = -1 }
            if fds[1].revents != 0 && input >= 0 {
                let n = data.withUnsafeBytes { ptr in
                    write(input, ptr.baseAddress!.advanced(by: offset), data.count - offset)
                }
                if n > 0 { offset += n }
                else if errno != EAGAIN && errno != EINTR { throw ioError }
            }
            if fds[0].revents != 0 {
                let n = read(output, &buffer, buffer.count)
                if n == 0 {
                    guard offset == data.count else { throw ioError }
                    try lines.finish(parse)
                    return
                }
                if n > 0 {
                    request.beat("stdout")
                    try lines.append(Data(buffer.prefix(n)), receive: parse)
                }
                else if errno != EAGAIN && errno != EINTR { throw ioError }
            }
        }
    }
}

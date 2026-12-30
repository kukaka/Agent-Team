import Foundation
import CNative
#if canImport(CryptoKit)
import CryptoKit
#endif

func timestamp(_ seconds: Int) -> String {
    ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
}

func validID(_ id: String) -> Bool {
    id.utf8.count == 32 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
}

struct Mapping {
    let id: String
    let target: Worker
    let session: String
    let parent: String?
    let label: String
    let saved: Int
    let expires: Int

    var summary: JSON {
        var data: JSON = ["id": id, "target": target.rawValue, "saved_at": timestamp(saved),
                          "expires_at": timestamp(expires)]
        if !label.isEmpty { data["label"] = label }
        if let parent = parent { data["parent_id"] = parent }
        return data
    }
}

struct SessionStore {
    private static let accessLock = NSLock()
    static let warning = "Session storage unavailable. Check the local state directory and database."
    private let unavailable = Failure.invalid(SessionStore.warning)
    let path: URL
    let scope: String
    let host: Worker
    let days: Int
    let now: () -> Int

    init(_ config: Configuration, base: URL? = nil, now: @escaping () -> Int = { Int(Date().timeIntervalSince1970) }) {
        let state = ProcessInfo.processInfo.environment["XDG_STATE_HOME"] ?? ""
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state")
        let folder = base ?? (state.hasPrefix("/") ? URL(fileURLWithPath: state) : home)
        path = folder.appendingPathComponent("agent-team/native-sessions.sqlite3")
        host = config.host
        days = config.days
        self.now = now
        let key = "\(host.rawValue):\(config.codexWrite):\(config.claudeEdits):\(config.root)"
        #if canImport(CryptoKit)
        scope = Data(SHA256.hash(data: Data(key.utf8))).base64EncodedString()
        #else
        scope = key
        #endif
    }

    private func execute(_ db: OpaquePointer, _ sql: String, _ values: [String?] = [],
                         row: (OpaquePointer) -> Void = { _ in }) throws {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &prepared, nil) == SQLITE_OK, let stmt = prepared else { throw unavailable }
        defer { sqlite3_finalize(stmt) }
        for (index, value) in values.enumerated() {
            let n = Int32(index + 1)
            let code = value.map { sqlite3_bind_text(stmt, n, $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
                ?? sqlite3_bind_null(stmt, n)
            guard code == SQLITE_OK else { throw unavailable }
        }
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: row(stmt)
            case SQLITE_DONE: return
            default: throw unavailable
            }
        }
    }

    // Use one short transaction per operation, including global expiry.
    private func accessDB(create: Bool, _ body: (OpaquePointer, Int) throws -> Void) throws {
        let files = FileManager.default
        if days == 0 || (!create && !files.fileExists(atPath: path.path)) { return }
        Self.accessLock.lock()
        defer { Self.accessLock.unlock() }
        let dir = path.deletingLastPathComponent()
        if create {
            try files.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        var info = stat()
        guard lstat(dir.path, &info) == 0, info.st_uid == getuid(),
              (info.st_mode & S_IFMT) == S_IFDIR, info.st_mode & 0o077 == 0 else { throw unavailable }
        let fd = open(path.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | (create ? O_CREAT : 0), 0o600)
        guard fd >= 0 else { throw unavailable }
        let safe = fstat(fd, &info) == 0 && info.st_uid == getuid() && (info.st_mode & S_IFMT) == S_IFREG
            && info.st_mode & 0o077 == 0 && info.st_nlink == 1
        close(fd)
        guard safe else { throw unavailable }
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW
        // macOS /var is a symlink. Resolve ancestors only after checking the private directory.
        let canonical = resolved(dir.path) + "/" + path.lastPathComponent
        let code = sqlite3_open_v2(canonical, &handle, flags, nil)
        defer { sqlite3_close(handle) }
        guard code == SQLITE_OK, let db = handle else { throw unavailable }
        sqlite3_busy_timeout(db, 1000)
        try execute(db, "PRAGMA secure_delete = ON")
        try execute(db, "BEGIN IMMEDIATE")
        do {
            try execute(db, """
                CREATE TABLE IF NOT EXISTS sessions (
                scope TEXT NOT NULL, id TEXT PRIMARY KEY, target TEXT NOT NULL, session TEXT NOT NULL,
                parent TEXT, label TEXT NOT NULL, saved INTEGER NOT NULL, expires INTEGER NOT NULL)
                """)
            let seconds = now()
            try execute(db, "DELETE FROM sessions WHERE expires <= ?", [String(seconds)])
            try body(db, seconds)
            try execute(db, "COMMIT")
        } catch {
            try? execute(db, "ROLLBACK")
            throw unavailable
        }
    }

    func cleanup() { try? accessDB(create: false) { _, _ in } }

    func save(id: String, target: Worker, session: String, parent: String?, label: String) throws -> Int {
        var expiry = 0
        try accessDB(create: true) { db, seconds in
            expiry = seconds + days * 86400
            try execute(db, "INSERT INTO sessions VALUES(?,?,?,?,?,?,?,?)",
                        [scope, id, target.rawValue, session, parent, label, String(seconds), String(expiry)])
            try execute(db, """
                DELETE FROM sessions WHERE rowid IN
                (SELECT rowid FROM sessions WHERE scope = ? ORDER BY rowid DESC LIMIT -1 OFFSET 256)
                """, [scope])
        }
        return expiry
    }

    func records(id: String? = nil) throws -> [Mapping] {
        if let id = id, !validID(id) { return [] }
        var records = [Mapping]()
        var seen = Set<String>()
        try accessDB(create: false) { db, seconds in
            let sql = "SELECT id,target,session,parent,label,saved,expires FROM sessions WHERE scope = ?" +
                (id == nil ? " ORDER BY rowid DESC LIMIT 256" : " AND id = ?")
            try execute(db, sql, id == nil ? [scope] : [scope, id]) { stmt in
                func text(_ index: Int32) -> String? {
                    guard sqlite3_column_type(stmt, index) == SQLITE_TEXT,
                          let p = sqlite3_column_text(stmt, index) else { return nil }
                    let bytes = UnsafeBufferPointer(start: p, count: Int(sqlite3_column_bytes(stmt, index)))
                    return String(bytes: bytes, encoding: .utf8)
                }
                let parent = text(3)
                let saved = Int(sqlite3_column_int64(stmt, 5)), expires = Int(sqlite3_column_int64(stmt, 6))
                guard let task = text(0), validID(task), let target = Worker(rawValue: text(1) ?? ""),
                      target != host, let session = text(2), target.accepts(session),
                      sqlite3_column_type(stmt, 3) == SQLITE_NULL || validID(parent ?? ""),
                      let label = text(4), validLabel(label), saved >= 0, expires > saved,
                      expires > seconds, expires < 253402300800,
                      seen.insert(target.rawValue + ":" + session).inserted else { return }
                records.append(Mapping(id: task, target: target, session: session, parent: parent,
                                       label: label, saved: saved, expires: expires))
            }
        }
        return records
    }
}

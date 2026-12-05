import AppKit
import SQLite3

/// Codex lists its threads in ~/.codex/state_5.sqlite and logs every thread to a
/// "rollout" JSONL file. A turn begins with `task_started` and ends with
/// `task_complete` (or `turn_aborted`); the last of those tells whether it is working.
final class CodexSource {
    private let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    private let tracker = RolloutTracker()
    private let previews = PreviewReader()
    static let bundleID = "com.openai.codex"

    private struct Row {
        let id: String
        let name: String
        let preview: String
        let cwd: String
        let rollout: String
        let updated: Date
        let parent: String?   // set for sub-agents
        let isTopLevel: Bool
    }

    func read() -> [AgentSession] {
        let rows = queryThreads()
        guard !rows.isEmpty else { return [] }
        let appRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty
        let now = Date()

        // Running sub-agents, counted under their parent thread.
        var helpers: [String: Int] = [:]
        for r in rows where r.parent != nil && now.timeIntervalSince(r.updated) < 600 {
            if tracker.state(of: r.rollout).working { helpers[r.parent!, default: 0] += 1 }
        }

        var out: [AgentSession] = []
        for r in rows where r.isTopLevel {
            let t = tracker.state(of: r.rollout)
            // Without the app (and long silent), a started turn is stale, not running.
            let working = t.working && (appRunning || now.timeIntervalSince(r.updated) < 1800)
            // Rows get touched without a turn (read receipts, renames): judge by the last turn.
            let recent = now.timeIntervalSince(t.at ?? r.updated) < 6 * 3600
            guard working || recent else { continue }

            let title = !r.name.isEmpty ? r.name : Self.firstLine(r.preview)
            out.append(AgentSession(
                id: "codex:\(r.id)",
                provider: .codex,
                title: title.isEmpty ? "Untitled thread" : title,
                project: (r.cwd as NSString).lastPathComponent,
                state: working ? .working : .idle,
                changedAt: t.at ?? r.updated,
                helpers: helpers[r.id] ?? 0,
                open: .url(URL(string: "codex://threads/\(r.id)")!, appBundleID: Self.bundleID),
                preview: previews.preview(path: r.rollout, format: .codex),
                transcript: r.rollout,
                cwd: r.cwd.isEmpty ? nil : r.cwd
            ))
            if out.count >= 8 { break }
        }
        return out
    }

    private static func firstLine(_ s: String) -> String {
        let line = s.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("#") } ?? ""
        return String(line.prefix(80))
    }

    // The connection and the compiled query are kept between polls: opening the database
    // and preparing the statement every 2 s cost more than running it. No transaction stays
    // open between polls (the statement is reset), so Codex's checkpoints are not held up.
    private var db: OpaquePointer?
    private var stmt: OpaquePointer?
    private var dbFile: (dev: dev_t, ino: ino_t)?

    deinit { closeDB() }

    private func closeDB() {
        sqlite3_finalize(stmt); stmt = nil
        sqlite3_close(db); db = nil
        dbFile = nil
    }

    private func openDB() -> Bool {
        let path = home.appendingPathComponent("state_5.sqlite").path
        guard let file = FastFile.identity(path) else { closeDB(); return false }
        // A replaced file (new install, restored backup) needs a new connection.
        if let dbFile, dbFile != file { closeDB() }
        if stmt != nil { return true }
        closeDB()

        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { closeDB(); return false }
        sqlite3_busy_timeout(db, 250)
        let sql = """
        SELECT id, coalesce(name,''), preview, cwd, rollout_path, updated_at, source
        FROM threads
        WHERE archived = 0 AND updated_at > strftime('%s','now') - 86400
        ORDER BY updated_at DESC LIMIT 300
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { closeDB(); return false }
        dbFile = file
        return true
    }

    private func queryThreads() -> [Row] {
        guard openDB() else { return [] }
        let stmt = self.stmt
        var failed = false
        defer {
            // Reset ends the read; after an error start over with a fresh connection.
            if sqlite3_reset(stmt) != SQLITE_OK || failed { closeDB() }
        }

        func text(_ i: Int32) -> String {
            sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? ""
        }
        var rows: [Row] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc != SQLITE_ROW { failed = rc != SQLITE_DONE; break }
            let source = text(6)
            var parent: String?
            if source.hasPrefix("{"),
               let obj = try? JSONSerialization.jsonObject(with: Data(source.utf8)) as? [String: Any],
               let sub = obj["subagent"] as? [String: Any],
               let spawn = sub["thread_spawn"] as? [String: Any] {
                parent = spawn["parent_thread_id"] as? String
            }
            rows.append(Row(
                id: text(0), name: text(1), preview: text(2), cwd: text(3), rollout: text(4),
                updated: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5)),
                parent: parent,
                isTopLevel: !source.hasPrefix("{")   // sub-agents and guardian reviews are JSON sources
            ))
        }
        return rows
    }
}

/// Reads each rollout file incrementally and remembers the last turn marker seen.
final class RolloutTracker {
    private struct Entry {
        var offset: UInt64 = 0
        var carry = Data()
        var working = false
        var at: Date?
    }
    private var cache: [String: Entry] = [:]

    private static let started = [Data(#""type":"task_started""#.utf8), Data(#""type":"turn_started""#.utf8)]
    private static let ended = [Data(#""type":"task_complete""#.utf8), Data(#""type":"turn_complete""#.utf8),
                                Data(#""type":"turn_aborted""#.utf8)]
    private static let tsKey = Data(#""timestamp":""#.utf8)
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    func state(of path: String) -> (working: Bool, at: Date?) {
        var e = cache[path] ?? Entry()
        // One stat per poll; the file is opened only when it has grown.
        guard let size = FastFile.size(path) else { return (false, nil) }
        if size == e.offset, cache[path] != nil { return (e.working, e.at) }
        if size < e.offset { e = Entry() }            // file was replaced
        if size > e.offset {
            guard let fh = FileHandle(forReadingAtPath: path) else { return (false, nil) }
            defer { try? fh.close() }
            try? fh.seek(toOffset: e.offset)
            while true {
                guard let chunk = try? fh.read(upToCount: 4 << 20), !chunk.isEmpty else { break }
                e.offset += UInt64(chunk.count)
                var buf = e.carry + chunk
                while let nl = buf.firstIndex(of: 0x0A) {
                    scan(buf[buf.startIndex..<nl], into: &e)
                    buf = buf[(nl + 1)...]
                }
                e.carry = Data(buf)
            }
        }
        cache[path] = e
        return (e.working, e.at)
    }

    private func scan(_ whole: Data, into e: inout Entry) {
        // The marker and the timestamp sit at the start of the line, so only the head is
        // searched: big lines (tool output, file dumps) stay cheap, and a turn that ends
        // with a long last message (it is carried in `task_complete`) is still seen.
        let line = whole.prefix(1024)
        let isStart = Self.started.contains { line.range(of: $0) != nil }
        let isEnd = !isStart && Self.ended.contains { line.range(of: $0) != nil }
        guard isStart || isEnd else { return }
        e.working = isStart
        if let k = line.range(of: Self.tsKey),
           let q = line[k.upperBound...].firstIndex(of: 0x22),
           let s = String(data: line[k.upperBound..<q], encoding: .utf8) {
            e.at = Self.iso.date(from: s)
        }
    }
}

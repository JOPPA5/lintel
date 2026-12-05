import Foundation

/// Approve / deny Claude Code permission prompts from the notch.
///
/// Claude Code runs `Lintel --hook` as a PermissionRequest hook. The hook sends the
/// request over a Unix socket (owner-only) and waits up to 55 s for the user's answer.
/// If the app is not running, or no answer comes, the hook prints nothing and Claude
/// shows its normal prompt — so the hook can never block a session on its own.

struct PendingApproval: Identifiable, Hashable {
    let id: UUID
    let sessionID: String
    let tool: String
    let arrived: Date
    /// The exact input the tool will run with — the command or absolute path as sent,
    /// never the agent's own description of it, never cleaned up.
    let exact: String
    /// One line for the row: `exact` with line breaks shown as ⏎, cut with "…" if long.
    let display: String
    /// `display` without the tool name, for a row that shows the tool as its own tag.
    let shown: String
    /// One-click Allow only when what the row shows fully decides what runs:
    /// a Bash call whose only effective field is `command`, short enough to be shown
    /// whole (the row wraps it, no line limit), in printable ASCII with no long runs of
    /// spaces. Anything else is reviewed in Claude itself.
    let allowable: Bool

    static let displayLimit = 240
    /// Bash fields that do not change what runs.
    private static let bashInert: Set<String> = ["command", "description", "timeout", "run_in_background"]

    init(sessionID: String, tool: String, input: [String: Any]) {
        id = UUID()
        self.sessionID = sessionID
        self.tool = tool
        arrived = Date()
        exact = Self.exactInput(input)
        let oneLine = exact
            .replacingOccurrences(of: "\r\n", with: " ⏎ ")
            .replacingOccurrences(of: "\n", with: " ⏎ ")
            .replacingOccurrences(of: "\r", with: " ⏎ ")
            .replacingOccurrences(of: "\t", with: " ⇥ ")
        let truncated = oneLine.count > Self.displayLimit
        shown = truncated ? String(oneLine.prefix(Self.displayLimit)) + " …" : oneLine
        display = "\(tool) · " + shown
        allowable = tool == "Bash"
            && Set(input.keys).isSubset(of: Self.bashInert)
            && input["command"] is String
            && !truncated && !exact.isEmpty
            && Self.isPlainASCII(exact)
            && exact.range(of: "    ") == nil          // long space runs can push text out of view
    }

    /// The field Claude's own prompt is about: the command, else the target path/URL,
    /// else the whole input as JSON.
    private static func exactInput(_ input: [String: Any]) -> String {
        for key in ["command", "file_path", "notebook_path", "path", "url"] {
            if let v = input[key] as? String, !v.isEmpty { return v }
        }
        guard !input.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys, .withoutEscapingSlashes]),
              let json = String(data: data, encoding: .utf8) else { return "" }
        return json
    }

    /// Allow-list rather than block-list: printable ASCII plus tab and line breaks
    /// (shown as ⇥ / ⏎). Rules out bidi overrides, zero-width and look-alike characters.
    private static func isPlainASCII(_ s: String) -> Bool {
        s.unicodeScalars.allSatisfy { u in
            (0x20...0x7E).contains(u.value) || u.value == 0x09 || u.value == 0x0A || u.value == 0x0D
        }
    }
}

enum Decision: String { case allow, deny, ask }

enum HookSocket {
    static var dir: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Lintel").path
    }
    static var path: String { dir + "/hook.sock" }

    static func address(_ path: String) -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = path.utf8CString.map { UInt8(bitPattern: $0) }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes.prefix(raw.count - 1))
        }
        return addr
    }

    static func readLine(_ fd: Int32, limit: Int = 1 << 20) -> Data? {
        var out = Data()
        var byte: UInt8 = 0
        while out.count < limit {
            let n = read(fd, &byte, 1)
            if n <= 0 { return out.isEmpty ? nil : out }
            if byte == 0x0A { return out }
            out.append(byte)
        }
        return out
    }

    static func writeLine(_ fd: Int32, _ obj: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        data.append(0x0A)
        data.withUnsafeBytes { _ = write(fd, $0.baseAddress, data.count) }
    }
}

final class ApprovalServer {
    /// Called on the main queue whenever the set of pending requests changes.
    var onChange: (([PendingApproval]) -> Void)?

    private let lock = NSLock()
    private var pending: [UUID: PendingApproval] = [:]
    private var decisions: [UUID: Decision] = [:]

    func start() {
        let path = HookSocket.path
        try? FileManager.default.createDirectory(atPath: HookSocket.dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var addr = HookSocket.address(path)
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
        guard ok else { close(fd); return }
        chmod(path, 0o600)
        listen(fd, 16)

        Thread.detachNewThread { [weak self] in
            while true {
                let c = accept(fd, nil, nil)
                if c < 0 { continue }
                Thread.detachNewThread { self?.serve(c) }
            }
        }
    }

    /// Answers exactly the request `id`, and only while it is still pending.
    func respond(_ id: UUID, _ decision: Decision) {
        lock.lock()
        if pending[id] != nil { decisions[id] = decision }
        lock.unlock()
    }

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        guard let line = HookSocket.readLine(fd),
              let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let session = obj["session_id"] as? String else { return }
        let tool = obj["tool_name"] as? String ?? "tool"
        let input = obj["tool_input"] as? [String: Any] ?? [:]
        let p = PendingApproval(sessionID: session, tool: tool, input: input)
        update { $0[p.id] = p }

        // Wait for the user, or for the hook to give up (it closes the socket at 55 s).
        var answer: Decision?
        let start = Date()
        while Date().timeIntervalSince(start) < 58 {
            lock.lock(); answer = decisions.removeValue(forKey: p.id); lock.unlock()
            if answer != nil { break }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&pfd, 1, 200) > 0 { break }   // EOF: hook timed out or Claude moved on
        }
        // Under one lock: the request stops being answerable, and a decision that came in
        // during the last wait is picked up, so none is left behind in `decisions`.
        update {
            $0[p.id] = nil
            if let late = self.decisions.removeValue(forKey: p.id), answer == nil { answer = late }
        }
        if let answer { HookSocket.writeLine(fd, ["decision": answer.rawValue]) }
    }

    private func update(_ change: (inout [UUID: PendingApproval]) -> Void) {
        lock.lock()
        change(&pending)
        let snapshot = Array(pending.values)
        // Queued while the lock is held, so snapshots reach the main queue in the order
        // they were taken and the last one delivered is the current state.
        DispatchQueue.main.async { self.onChange?(snapshot) }
        lock.unlock()
    }
}

/// `Lintel --hook`: the PermissionRequest hook side. Never blocks Claude for long
/// and never decides anything by itself.
enum HookClient {
    static func run() -> Never {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        guard let obj = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
              obj["hook_event_name"] as? String == "PermissionRequest" else { exit(0) }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { exit(0) }
        var addr = HookSocket.address(HookSocket.path)
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
        guard connected else { exit(0) }   // app not running: Claude asks as usual

        var tv = timeval(tv_sec: 55, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        HookSocket.writeLine(fd, [
            "session_id": obj["session_id"] ?? "",
            "tool_name": obj["tool_name"] ?? "",
            "tool_input": obj["tool_input"] ?? [:],
        ])
        guard let line = HookSocket.readLine(fd),
              let reply = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let decision = reply["decision"] as? String else { exit(0) }
        close(fd)

        let out: [String: Any]
        switch decision {
        case "allow":
            out = ["hookSpecificOutput": ["hookEventName": "PermissionRequest",
                                          "decision": ["behavior": "allow"]]]
        case "deny":
            out = ["hookSpecificOutput": ["hookEventName": "PermissionRequest",
                                          "decision": ["behavior": "deny",
                                                       "message": "Denied from Lintel"]]]
        default:
            exit(0)   // "ask": hand the prompt back to Claude
        }
        if let data = try? JSONSerialization.data(withJSONObject: out) {
            FileHandle.standardOutput.write(data)
        }
        exit(0)
    }
}

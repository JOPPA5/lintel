import Foundation

/// Claude Code keeps one status file per live session in ~/.claude/sessions/<pid>.json,
/// updated by the session itself ("busy" / "idle" / ...). A file whose pid is gone is stale.
final class ClaudeSource {
    let dir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/sessions", isDirectory: true)
    private let projects = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/projects", isDirectory: true)
    private let previews = PreviewReader()
    private var transcripts: [String: String] = [:]   // session id -> transcript path

    /// Transcripts live in ~/.claude/projects/<cwd-slug>/<session id>.jsonl.
    private func transcript(for session: String) -> String? {
        if let p = transcripts[session], FileManager.default.fileExists(atPath: p) { return p }
        let dirs = (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? []
        for d in dirs {
            let p = projects.appendingPathComponent(d).appendingPathComponent("\(session).jsonl").path
            if FileManager.default.fileExists(atPath: p) { transcripts[session] = p; return p }
        }
        return nil
    }

    private struct File: Decodable {
        let pid: Int32
        let sessionId: String
        let cwd: String?
        let kind: String?
        let entrypoint: String?
        let hostSessionId: String?
        let name: String?
        let status: String?
        let statusUpdatedAt: Double?
        let waitingFor: String?
    }

    func read() -> [AgentSession] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        var out: [AgentSession] = []
        for name in names where name.hasSuffix(".json") {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)),
                  let f = try? JSONDecoder().decode(File.self, from: data),
                  isAlive(f.pid)
            else { continue }
            if let kind = f.kind, kind != "interactive" { continue }

            let status = (f.status ?? "idle").lowercased()
            let state: RunState
            if status == "idle" { state = .idle }
            else if status.contains("wait") || status.contains("input") || status.contains("permission") { state = .waiting }
            else { state = .working }

            let project = (f.cwd as NSString?)?.lastPathComponent ?? ""
            let title = (f.name?.isEmpty == false ? f.name! : project)

            let target: OpenTarget
            if f.entrypoint == "claude-desktop", let host = f.hostSessionId,
               let url = URL(string: "claude://code/continue?session=\(host)") {
                target = .url(url, appBundleID: "com.anthropic.claudefordesktop")
            } else {
                target = .activateAncestor(pid: f.pid)
            }

            var detail: String?
            if state == .waiting {
                let w = (f.waitingFor ?? "").lowercased()
                detail = w.contains("permission") ? "approve" : w.contains("input") ? "question" : w.isEmpty ? nil : w
            }

            out.append(AgentSession(
                id: "claude:\(f.sessionId)",
                provider: .claude,
                title: title,
                project: project,
                state: state,
                changedAt: f.statusUpdatedAt.map { Date(timeIntervalSince1970: $0 / 1000) },
                helpers: 0,
                detail: detail,
                open: target,
                preview: transcript(for: f.sessionId).flatMap { previews.preview(path: $0, format: .claude) }
            ))
        }
        return out
    }
}

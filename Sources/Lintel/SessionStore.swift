import Foundation

enum SessionEvent {
    case finished(AgentSession)
    case needsYou(AgentSession)
}

/// Polls both sources every 2 s and keeps the "finished" set: a session lands there
/// when it goes from working to idle, and leaves when it is clicked or starts again.
/// Pending approvals from the hook are merged in as "needs you".
final class SessionStore: ObservableObject {
    @Published private(set) var sessions: [AgentSession] = []
    @Published private(set) var finished: Set<String> = []
    /// Pending permission requests by Claude session id, oldest first. The row shows the
    /// first one; Allow/Deny always name the request id they were shown for.
    @Published private(set) var approvals: [String: [PendingApproval]] = [:]

    /// Fired on the main queue when a session finishes or starts needing the user.
    var onEvent: ((SessionEvent) -> Void)?
    /// Fired when the user opens a session from the panel.
    var onOpen: (() -> Void)?

    private let claude = ClaudeSource()
    private let codex = CodexSource()
    let approvalServer = ApprovalServer()
    private let queue = DispatchQueue(label: "lintel.poll", qos: .utility)
    private var raw: [AgentSession] = []
    private var last: [String: RunState] = [:]
    private var firstPoll = true
    private var loaded = false     // the sources have been read at least once
    private var polling = false
    private var timer: Timer?

    var working: Int { sessions.filter { $0.state == .working }.count }
    var waiting: Int { sessions.filter { $0.state == .waiting }.count }

    func start() {
        approvalServer.onChange = { [weak self] list in
            guard let self else { return }
            self.approvals = Dictionary(grouping: list.sorted { $0.arrived < $1.arrived }, by: \.sessionID)
            // Before the first read there is nothing to merge into, and a rebuild would
            // use up `firstPoll` on an empty list.
            if self.loaded { self.rebuild() }
        }
        approvalServer.start()
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.poll() }
    }

    func poll() {
        guard !polling else { return }
        polling = true
        queue.async { [claude, codex] in
            let readAt = Date()
            let fresh = claude.read() + codex.read()
            DispatchQueue.main.async {
                self.raw = fresh
                self.loaded = true
                self.releaseUnshown(readAt: readAt)
                self.rebuild()
                self.polling = false
            }
        }
    }

    /// Fixed sample data for the README images (`--demo`).
    func setDemo(sessions: [AgentSession], finished: Set<String>, approvals: [String: [PendingApproval]]) {
        self.sessions = sessions
        self.finished = finished
        self.approvals = approvals
    }

    /// Synchronous load, used by `--snapshot`.
    func loadNow() { raw = claude.read() + codex.read(); loaded = true; rebuild() }

    func open(_ s: AgentSession) {
        for p in approvals[s.nativeID] ?? [] { approvalServer.respond(p.id, .ask) }   // review them in Claude
        finished.remove(s.id)
        Opener.open(s.open)
        onOpen?()
    }

    /// Answers the request that was on screen. A request that is gone (answered in
    /// Claude, timed out) is ignored rather than passed on to the next one.
    func decide(_ approval: PendingApproval, _ d: Decision) {
        if d == .allow && !approval.allowable { return }
        approvalServer.respond(approval.id, d)
    }

    /// A request from a session that has no row (a headless run, a status file that cannot
    /// be read) cannot be answered here, so it goes back to Claude at once instead of
    /// holding Claude's own prompt until the hook times out. Only requests older than the
    /// read are judged: that read would have seen their session.
    private func releaseUnshown(readAt: Date) {
        let shown = Set(raw.filter { $0.provider == .claude }.map(\.nativeID))
        for (session, list) in approvals where !shown.contains(session) {
            for p in list where p.arrived < readAt { approvalServer.respond(p.id, .ask) }
        }
    }

    /// Sessions in the order the panel shows them (for keyboard navigation).
    /// Sessions whose title, project, folder or last message has every word of `query`,
    /// ignoring case and accents. Idle ones too: search is how you get to them.
    func matching(_ query: String) -> [AgentSession] {
        let words = query.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }
        return sessions.filter { s in
            let hay = [s.title, s.project, s.preview ?? "", s.cwd ?? "", s.provider == .claude ? "claude" : "codex"]
                .joined(separator: " ")
            return words.allSatisfy { hay.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    func visibleOrder(showIdle: Bool, pinned: Set<String> = []) -> [AgentSession] {
        let needs = sessions.filter { $0.state == .waiting }
        let active = sessions.filter { $0.state == .working && !$0.isLooping }
        let loops = sessions.filter { $0.isLooping }
        let done = sessions.filter { $0.state == .idle && finished.contains($0.id) && !$0.isLooping }
        let idle = sessions.filter { $0.state == .idle && !finished.contains($0.id) && !$0.isLooping }
        let kept = idle.filter { pinned.contains($0.id) }
        return needs + active + loops + done + kept + (showIdle ? idle.filter { !pinned.contains($0.id) } : [])
    }

    private func rebuild() {
        let now = Date()
        var merged = raw
        for i in merged.indices where merged[i].provider == .claude {
            if let p = approvals[merged[i].nativeID]?.first {
                merged[i].state = .waiting
                merged[i].detail = "approve"
                merged[i].preview = p.display
            }
        }

        var done = finished
        var events: [SessionEvent] = []
        for s in merged {
            let prev = last[s.id]
            switch s.state {
            case .idle:
                if s.isLooping {
                    // One turn of a loop ending is not "finished": no mark, no banner, no sound.
                    done.remove(s.id)
                } else if prev == .working || prev == .waiting {
                    done.insert(s.id)
                    if prev == .working { events.append(.finished(s)) }
                } else if firstPoll, let t = s.changedAt, now.timeIntervalSince(t) < 15 * 60 {
                    done.insert(s.id)   // finished shortly before the app started
                }
            case .waiting:
                done.remove(s.id)
                if prev != .waiting && !firstPoll { events.append(.needsYou(s)) }
            case .working:
                done.remove(s.id)
            }
            last[s.id] = s.state
        }
        let ids = Set(merged.map(\.id))
        done.formIntersection(ids)
        last = last.filter { ids.contains($0.key) }
        firstPoll = false

        func rank(_ s: AgentSession) -> Int {
            switch s.state {
            case .waiting: return 0
            case .working: return s.isLooping ? 2 : 1
            case .idle: return s.isLooping ? 2 : done.contains(s.id) ? 3 : 4
            }
        }
        let sorted = merged.sorted {
            let a = rank($0), b = rank($1)
            if a != b { return a < b }
            return ($0.changedAt ?? .distantPast) > ($1.changedAt ?? .distantPast)
        }
        if sorted != sessions { sessions = sorted }
        if done != finished { finished = done }
        events.forEach { onEvent?($0) }
    }
}

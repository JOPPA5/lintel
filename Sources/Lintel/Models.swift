import AppKit

enum Provider: String, CaseIterable {
    case claude = "Claude Code"
    case codex = "Codex"
}

enum RunState {
    case working
    case waiting   // needs the user (permission, question)
    case idle
}

enum OpenTarget: Hashable {
    case url(URL, appBundleID: String)
    case activateAncestor(pid: pid_t)
    case app(bundleID: String)
}

/// A session that keeps waking itself up (/loop, a scheduled task).
struct LoopInfo: Hashable {
    let nextAt: Date?         // when it wakes next, if it said so
    let since: Date           // when it last scheduled itself
    let reason: String?

    /// Still looping: the next run is ahead, or was due within the last hour (it may be
    /// running that turn right now). A schedule with no time counts for a day.
    func isLive(_ now: Date = Date()) -> Bool {
        if let nextAt { return nextAt > now.addingTimeInterval(-3600) }
        return since > now.addingTimeInterval(-86400)
    }
}

struct AgentSession: Identifiable, Hashable {
    let id: String            // "<provider>:<native id>", stable across polls
    let provider: Provider
    let title: String
    let project: String
    var state: RunState
    let changedAt: Date?      // when `state` last changed, if known
    let helpers: Int          // running sub-agents (Codex)
    var detail: String? = nil // what a waiting session needs: approve / question
    let open: OpenTarget
    var preview: String? = nil   // last message, or the tool about to run
    var transcript: String? = nil   // file the full last answer can be read from
    var loop: LoopInfo? = nil       // set while the session is running itself in a loop
    var cwd: String? = nil          // the folder it works in

    /// Looping and not asking for anything: shown in purple, in its own group.
    var isLooping: Bool { state != .waiting && loop?.isLive() == true }

    /// The id the agent itself uses (Claude session id / Codex thread id).
    var nativeID: String { String(id.drop(while: { $0 != ":" }).dropFirst()) }
}

/// Opens the app (and, where possible, the exact session) behind a row.
enum Opener {
    static func open(_ target: OpenTarget) {
        switch target {
        case let .url(url, bundleID):
            if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.activates = true
                NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: cfg)
            } else {
                NSWorkspace.shared.open(url)
            }
        case let .activateAncestor(pid):
            // A CLI session: bring forward the terminal (or IDE) it runs in.
            var p = pid
            for _ in 0..<12 {
                if let app = NSRunningApplication(processIdentifier: p), app.activationPolicy == .regular {
                    app.activate()
                    return
                }
                guard let parent = parentPID(of: p), parent > 1 else { return }
                p = parent
            }
        case let .app(bundleID):
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.activate()
        }
    }

    static func parentPID(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }
}

func isAlive(_ pid: pid_t) -> Bool {
    kill(pid, 0) == 0 || errno == EPERM
}

func shortAge(_ date: Date?, now: Date = Date()) -> String {
    guard let date else { return "" }
    let s = max(0, Int(now.timeIntervalSince(date)))
    switch s {
    case ..<45: return "now"
    case ..<3600: return "\(s / 60 == 0 ? 1 : s / 60)m"
    case ..<86400: return "\(s / 3600)h"
    default: return "\(s / 86400)d"
    }
}

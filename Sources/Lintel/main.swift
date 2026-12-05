import AppKit
import SwiftUI

// Both ends of the hook socket write to a peer that may have gone away (the hook timed
// out, the app closed an oversized request). That must be a failed write, not the
// default SIGPIPE, which would kill the app or the hook.
signal(SIGPIPE, SIG_IGN)

// `Lintel --hook`: run by Claude Code as a PermissionRequest hook (see README).
if CommandLine.arguments.contains("--hook") {
    HookClient.run()
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = SessionStore()
    private let usage = UsageStore()
    private let notes = NotesStore()
    private let prs = PullRequestStore()
    private var notch: NotchController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        store.start()
        notch = NotchController(store: store, usage: usage, notes: notes, prs: prs)
    }
}

// `Lintel --dump` prints what the readers see, for debugging.
if CommandLine.arguments.contains("--dump") {
    for s in ClaudeSource().read() + CodexSource().read() {
        print(s.provider.rawValue, s.state, shortAge(s.changedAt), "+\(s.helpers)", s.title, "|", s.project,
              "|", s.preview ?? "-")
        if CommandLine.arguments.contains("--answers"), let path = s.transcript {
            let a = PreviewReader.fullAnswer(path: path, format: s.provider == .claude ? .claude : .codex)
            print("    answer (\(a?.count ?? 0) chars):", a.map { String($0.prefix(160)).replacingOccurrences(of: "\n", with: " ⏎ ") } ?? "-")
        }
    }
    exit(0)
}

// `Lintel --check-loop <transcript>` / `--check-prs <json>`: what the parsers make of a file.
if let i = CommandLine.arguments.firstIndex(of: "--check-loop"), i + 1 < CommandLine.arguments.count {
    let data = FileManager.default.contents(atPath: CommandLine.arguments[i + 1]) ?? Data()
    print(PreviewReader.loopState(in: data))
    exit(0)
}
if let i = CommandLine.arguments.firstIndex(of: "--check-prs"), i + 1 < CommandLine.arguments.count {
    let data = FileManager.default.contents(atPath: CommandLine.arguments[i + 1]) ?? Data()
    for pr in PullRequestStore.parse(data) ?? [] { print(pr.mine ? "mine " : "asked", pr.repo, pr.number, "|", pr.status, "|", pr.title) }
    exit(0)
}

// `Lintel --demo <dir>` renders the README images from made-up sessions.
if let i = CommandLine.arguments.firstIndex(of: "--demo"), i + 1 < CommandLine.arguments.count {
    MainActor.assumeIsolated { Demo.render(to: CommandLine.arguments[i + 1]) }
    exit(0)
}

// `Lintel --snapshot out.png` renders the open panel with live data to a PNG.
if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
    MainActor.assumeIsolated {
        let store = SessionStore(); store.loadNow()
        let usage = UsageStore(); usage.refresh(includeClaude: false)   // no keychain prompt from a debug render
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))   // let the Codex meter load
        let ui = NotchUI(); ui.expanded = true; ui.notchSize = CGSize(width: 185, height: 38)
        let r = ImageRenderer(content: NotchView(store: store, ui: ui, usage: usage, notes: NotesStore(), prs: PullRequestStore())
            .frame(width: ui.parallel ? 1120 : 580, height: 680).background(Color(white: 0.55)))
        r.scale = 2
        if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
        }
    }
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // no Dock icon, no menu bar
app.run()

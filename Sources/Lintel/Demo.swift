import AppKit
import SwiftUI

/// `Lintel --demo <dir>`: renders the real NotchView with made-up sessions onto a Mac
/// backdrop (wallpaper, menu bar, notch) — the images in the README. No real data.
@MainActor
enum Demo {
    static func render(to dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        WorkingIndicator.staticFrame = 0.78

        let store = SessionStore()
        let usage = UsageStore()
        let now = Date()
        let open = OpenTarget.app(bundleID: "")
        func s(_ id: String, _ title: String, _ project: String, _ state: RunState, _ ago: Double,
               _ preview: String?, provider: Provider = .claude, helpers: Int = 0) -> AgentSession {
            AgentSession(id: "\(provider == .claude ? "claude" : "codex"):\(id)", provider: provider, title: title,
                         project: project, state: state, changedAt: now.addingTimeInterval(-ago),
                         helpers: helpers, open: open, preview: preview)
        }
        let approval = PendingApproval(sessionID: "auth", tool: "Bash",
                                       input: ["command": "npm test -- --coverage", "description": "Run the tests"])
        var needs = s("auth", "Refactor auth module", "api", .waiting, 20, nil)
        needs.detail = "approve"
        var loop = s("deploy", "Watch the deploy", "ops", .idle, 180, "Build passed, waiting for the CDN")
        loop.loop = LoopInfo(nextAt: now.addingTimeInterval(12 * 60), since: now.addingTimeInterval(-180), reason: "checking the deploy")
        let sessions = [
            needs,
            s("landing", "Landing page polish", "web", .working, 300, "Tightened the hero spacing on mobile"),
            s("audit", "Audit training pipeline", "ml", .working, 840, "Reading data/loader.py",
              provider: .codex, helpers: 2),
            loop,
            s("flaky", "Fix flaky checkout test", "shop", .idle, 240, "All 214 tests pass now"),
            s("docs", "Write API docs", "api", .idle, 3600 * 3, "Documented the auth endpoints"),
            s("migr", "Postgres migration", "api", .idle, 3600 * 26, "Migration is ready to run"),
            s("icons", "App icon variants", "design", .idle, 3600 * 50, "Exported 6 sizes"),
        ]
        store.setDemo(sessions: sessions, finished: ["claude:flaky"], approvals: ["auth": [approval]])
        usage.setDemo(
            claude: [Meter(label: "5h", percent: 31, resetsAt: now.addingTimeInterval(2 * 3600 + 600)),
                     Meter(label: "week", percent: 58, resetsAt: now.addingTimeInterval(3 * 86400 + 600))],
            codex: [Meter(label: "week", percent: 22, resetsAt: now.addingTimeInterval(5 * 86400 + 600))])

        let notch = CGSize(width: 185, height: 38)
        let prs = PullRequestStore()
        prs.setDemo([
            PullRequest(url: "https://github.com/acme/shop/pull/61", number: 61, title: "Retry failed payments once",
                        repo: "acme/shop", isDraft: false, checks: "SUCCESS", review: nil, mine: false),
            PullRequest(url: "https://github.com/acme/shop/pull/57", number: 57, title: "Fix flaky checkout test",
                        repo: "acme/shop", isDraft: false, checks: "SUCCESS", review: "APPROVED", mine: true),
            PullRequest(url: "https://github.com/acme/web/pull/42", number: 42, title: "Landing page polish",
                        repo: "acme/web", isDraft: false, checks: "FAILURE", review: "REVIEW_REQUIRED", mine: true),
        ])
        let notes = NotesStore(persist: false)
        notes.setDemo(notes: [
            Note(text: "Show variant B to the team before merging", todo: false,
                 created: now.addingTimeInterval(-600), sessionID: "claude:landing", sessionTitle: "Landing page polish"),
            Note(text: "Run the migration on staging first", todo: true,
                 created: now.addingTimeInterval(-1200), sessionID: "claude:migr", sessionTitle: "Postgres migration"),
            Note(text: "Ask about the rate limit numbers", todo: true, created: now.addingTimeInterval(-3000)),
            Note(text: "Export icons at 1024 too", todo: true, done: true,
                 created: now.addingTimeInterval(-9000), sessionID: "claude:icons", sessionTitle: "App icon variants"),
        ], pinned: ["claude:migr"])

        let collapsed = NotchUI(); collapsed.persists = false; collapsed.parallel = false; collapsed.notchSize = notch
        write(MacBackdrop(height: 150) { NotchView(store: store, ui: collapsed, usage: usage, notes: notes, prs: prs) }, "\(dir)/collapsed.png")

        let peek = NotchUI(); peek.persists = false; peek.parallel = false; peek.notchSize = notch
        peek.peek = Peek(session: sessions.first { $0.id == "claude:flaky" }!, needsYou: false)
        write(MacBackdrop(height: 190) { NotchView(store: store, ui: peek, usage: usage, notes: notes, prs: prs) }, "\(dir)/peek.png")

        let toast = NotchUI(); toast.persists = false; toast.parallel = false; toast.notchSize = notch
        toast.toast = "Copied — paste into the chat with ⌘V, then Return"
        write(MacBackdrop(height: 150) { NotchView(store: store, ui: toast, usage: usage, notes: notes, prs: prs) },
              "\(dir)/toast.png")

        let expanded = NotchUI(); expanded.notchSize = notch; expanded.expanded = true
        expanded.persists = false; expanded.parallel = false
        write(MacBackdrop(height: 560) { NotchView(store: store, ui: expanded, usage: usage, notes: notes, prs: prs) }, "\(dir)/open.png")

        let wide = NotchUI(); wide.notchSize = notch; wide.expanded = true
        wide.persists = false; wide.parallel = true
        wide.focusID = "claude:flaky"
        wide.demoAnswer = """
        All 214 tests pass now.

        ## What was wrong
        **checkout applies coupon** shared one cart with another test, so whichever ran second saw the other's items. Each test now builds its own cart.

        | Run | Before | After |
        |---|---|---|
        | 20 in a row | 3 failed | 0 failed |
        | Suite time | 48 s | 46 s |

        ```
        npm test -- checkout
        ```

        - Changed `tests/checkout/helpers.ts` and 3 test files
        - Not done: the wishlist tests have the same pattern
        """
        write(MacBackdrop(height: 560) { NotchView(store: store, ui: wide, usage: usage, notes: notes, prs: prs) }, "\(dir)/parallel.png")
    }

    private static func write<V: View>(_ view: V, _ path: String) {
        let r = ImageRenderer(content: view)
        r.scale = 2
        guard let img = r.nsImage, let tiff = img.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: URL(fileURLWithPath: path))
        print("wrote \(path)")
    }
}

/// The top of a Mac screen: wallpaper, menu bar, and the notch drawn by NotchView.
private struct MacBackdrop<Content: View>: View {
    let height: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.13, green: 0.16, blue: 0.33),
                                    Color(red: 0.42, green: 0.28, blue: 0.52),
                                    Color(red: 0.86, green: 0.52, blue: 0.47)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 900)
                .frame(height: height, alignment: .top)
                .clipped()
            HStack(spacing: 20) {
                Text("Finder").fontWeight(.bold)
                Text("File"); Text("Edit"); Text("View"); Text("Go"); Text("Window")
                Spacer()
                Image(systemName: "wifi")
                Image(systemName: "battery.75percent")
                Text("Sat 29 Nov  14:32")
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white.opacity(0.92))
            .padding(.horizontal, 18)
            .frame(height: 38)
            .background(Color.black.opacity(0.16))
            content()
        }
        .frame(width: 1180, height: height, alignment: .top)
        .clipped()
        .environment(\.colorScheme, .dark)
    }
}

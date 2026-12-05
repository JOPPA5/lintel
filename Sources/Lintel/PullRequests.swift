import AppKit

struct PullRequest: Identifiable, Hashable {
    var id: String { url }
    let url: String
    let number: Int
    let title: String
    let repo: String            // owner/name
    let isDraft: Bool
    let checks: String?         // SUCCESS / FAILURE / ERROR / PENDING / EXPECTED
    let review: String?         // APPROVED / CHANGES_REQUESTED / REVIEW_REQUIRED
    let mine: Bool              // false: someone asked you to review it

    /// One line on where it stands, the most pressing thing first.
    var status: String {
        if !mine { return "wants your review" }
        if isDraft { return "draft" }
        switch checks {
        case "FAILURE", "ERROR": return "checks failed"
        case "PENDING", "EXPECTED": return "checks running"
        default: break
        }
        switch review {
        case "CHANGES_REQUESTED": return "changes requested"
        case "APPROVED": return "approved"
        case "REVIEW_REQUIRED": return "waiting for review"
        default: return checks == "SUCCESS" ? "checks passed" : "open"
        }
    }
}

/// Your open pull requests and the ones waiting for your review, asked from GitHub through
/// the `gh` command line tool (its sign-in, not Lintel's). Off until turned on in the panel.
final class PullRequestStore: ObservableObject {
    @Published private(set) var items: [PullRequest] = []
    @Published private(set) var note: String?
    @Published var enabled = UserDefaults.standard.bool(forKey: "pullRequests") {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "pullRequests")
            if enabled { last = .distantPast; refresh() } else { items = []; note = nil }
        }
    }

    private var last: Date = .distantPast
    private var running = false
    private let queue = DispatchQueue(label: "lintel.prs", qos: .utility)

    private var demo = false
    /// The widget shows the list (not the "off" line).
    var isOn: Bool { enabled || demo }
    func setDemo(_ items: [PullRequest]) { self.items = items; note = nil; demo = true }

    /// At most every two minutes, and only while turned on.
    func refresh() {
        guard enabled, !running, Date().timeIntervalSince(last) > 120 else { return }
        last = Date()
        running = true
        if items.isEmpty { note = "loading" }
        queue.async {
            let result = Self.fetch()
            DispatchQueue.main.async {
                self.running = false
                guard self.enabled else { return }
                switch result {
                case let .success(list): self.items = list; self.note = list.isEmpty ? "none open" : nil
                case let .failure(why): self.items = []; self.note = why.text
                }
            }
        }
    }

    private struct Failure: Error { let text: String }

    private static let query = """
    query {
      viewer { pullRequests(first: 20, states: OPEN, orderBy: {field: UPDATED_AT, direction: DESC}) { nodes { ...F } } }
      search(query: "is:open is:pr review-requested:@me archived:false", type: ISSUE, first: 20) { nodes { ... on PullRequest { ...F } } }
    }
    fragment F on PullRequest {
      number title url isDraft reviewDecision
      repository { nameWithOwner }
      commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
    }
    """

    private static func fetch() -> Result<[PullRequest], Failure> {
        let paths = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]
        guard let gh = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return .failure(Failure(text: "needs the GitHub CLI · brew install gh"))
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: gh)
        p.arguments = ["api", "graphql", "-f", "query=\(query)"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return .failure(Failure(text: "could not run gh")) }
        // Never wait on the network for long: stop it after 20 s.
        let stop = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: stop)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        stop.cancel()
        guard p.terminationStatus == 0 else {
            return .failure(Failure(text: "gh is not signed in · run gh auth login"))
        }
        guard let list = parse(data) else { return .failure(Failure(text: "GitHub's answer was not understood")) }
        return .success(list)
    }

    /// Requests for your review first, then your own, in GitHub's order (newest change first).
    static func parse(_ data: Data) -> [PullRequest]? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let d = obj["data"] as? [String: Any] else { return nil }
        func list(_ nodes: Any?, mine: Bool) -> [PullRequest] {
            (nodes as? [[String: Any]] ?? []).compactMap { n in
                guard let url = n["url"] as? String, let number = n["number"] as? Int,
                      let title = n["title"] as? String else { return nil }
                let commit = ((n["commits"] as? [String: Any])?["nodes"] as? [[String: Any]])?.first?["commit"] as? [String: Any]
                return PullRequest(
                    url: url, number: number, title: title,
                    repo: (n["repository"] as? [String: Any])?["nameWithOwner"] as? String ?? "",
                    isDraft: n["isDraft"] as? Bool ?? false,
                    checks: (commit?["statusCheckRollup"] as? [String: Any])?["state"] as? String,
                    review: n["reviewDecision"] as? String,
                    mine: mine)
            }
        }
        let own = list(((d["viewer"] as? [String: Any])?["pullRequests"] as? [String: Any])?["nodes"], mine: true)
        let asked = list((d["search"] as? [String: Any])?["nodes"], mine: false)
        let ownURLs = Set(own.map(\.url))
        return asked.filter { !ownURLs.contains($0.url) } + own
    }

    /// Opens a pull request in the browser — only a real github.com page.
    static func open(_ pr: PullRequest) {
        guard let url = URL(string: pr.url), url.scheme == "https", url.host == "github.com" else { return }
        NSWorkspace.shared.open(url)
    }
}

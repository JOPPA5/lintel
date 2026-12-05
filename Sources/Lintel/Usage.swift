import Foundation
import Security

struct Meter: Hashable {
    let label: String      // "5h", "week"
    let percent: Double    // 0...100
    let resetsAt: Date?
}

/// Plan limits. Codex writes them into its rollouts (local, free). Claude has no local
/// copy, so they come from the endpoint Claude Code itself uses, with the token Claude
/// Code keeps in the keychain (macOS asks once before the app may read it).
final class UsageStore: ObservableObject {
    @Published private(set) var claude: [Meter] = []
    @Published private(set) var codex: [Meter] = []
    @Published private(set) var claudeNote: String?
    /// Off until the user turns it on in the panel: the Claude meter is the only thing
    /// that reads the keychain, and macOS asks for the password again after every rebuild.
    @Published var claudeEnabled = UserDefaults.standard.bool(forKey: "claudeMeter") {
        didSet {
            UserDefaults.standard.set(claudeEnabled, forKey: "claudeMeter")
            if claudeEnabled { lastClaude = .distantPast; refresh() } else { claude = []; claudeNote = nil }
        }
    }

    private var lastClaude: Date = .distantPast
    private var lastCodex: Date = .distantPast
    private let queue = DispatchQueue(label: "lintel.usage", qos: .utility)

    /// Fixed sample data for the README images (`--demo`).
    func setDemo(claude: [Meter], codex: [Meter]) {
        self.claude = claude
        self.codex = codex
        claudeNote = nil
    }

    /// Called when the panel opens and on a slow timer; refreshes what is stale.
    func refresh(includeClaude: Bool = true) {
        let now = Date()
        if now.timeIntervalSince(lastCodex) > 30 {
            lastCodex = now
            queue.async { let m = Self.readCodex(); DispatchQueue.main.async { self.codex = m } }
        }
        if includeClaude && claudeEnabled && now.timeIntervalSince(lastClaude) > 300 {
            lastClaude = now
            fetchClaude()
        }
    }

    // MARK: Codex

    private static func readCodex() -> [Meter] {
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions")
        let cal = Calendar.current
        var files: [(URL, Date)] = []
        for back in 0...2 {
            guard let day = cal.date(byAdding: .day, value: -back, to: Date()) else { continue }
            let c = cal.dateComponents([.year, .month, .day], from: day)
            let dir = root.appendingPathComponent(String(format: "%04d/%02d/%02d", c.year!, c.month!, c.day!))
            let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for u in urls where u.pathExtension == "jsonl" {
                let d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                files.append((u, d))
            }
        }
        let mark = Data(#""rate_limits":{"#.utf8)
        for (url, _) in files.sorted(by: { $0.1 > $1.1 }).prefix(6) {
            guard let fh = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? fh.close() }
            let size = (try? fh.seekToEnd()) ?? 0
            try? fh.seek(toOffset: size > 512 * 1024 ? size - 512 * 1024 : 0)
            guard let data = try? fh.readToEnd() else { continue }
            for line in data.split(separator: 0x0A).reversed() where Data(line).range(of: mark) != nil {
                guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                      let rl = find("rate_limits", in: obj) as? [String: Any] else { continue }
                var out: [Meter] = []
                for key in ["secondary", "primary"] {
                    guard let w = rl[key] as? [String: Any], let pct = w["used_percent"] as? Double else { continue }
                    let mins = (w["window_minutes"] as? Double) ?? 0
                    let reset = (w["resets_at"] as? Double).map { Date(timeIntervalSince1970: $0) }
                    if let reset, reset < Date() { continue }   // window already rolled over
                    out.append(Meter(label: windowLabel(minutes: mins), percent: pct, resetsAt: reset))
                }
                return out.sorted { $0.label == "5h" && $1.label != "5h" }
            }
        }
        return []
    }

    private static func windowLabel(minutes: Double) -> String {
        if abs(minutes - 300) < 1 { return "5h" }
        if abs(minutes - 10080) < 1 { return "week" }
        return minutes >= 1440 ? "\(Int(minutes / 1440))d" : "\(Int(minutes / 60))h"
    }

    private static func find(_ key: String, in obj: Any) -> Any? {
        if let d = obj as? [String: Any] {
            if let v = d[key], !(v is NSNull) { return v }
            for v in d.values { if let r = find(key, in: v) { return r } }
        } else if let a = obj as? [Any] {
            for v in a { if let r = find(key, in: v) { return r } }
        }
        return nil
    }

    // MARK: Claude

    private func fetchClaude() {
        queue.async {
            let token: String
            switch Self.claudeToken() {
            case .ok(let t): token = t
            case .expired:
                // The keychain sign-in belongs to the Claude Code CLI and is renewed only
                // while the CLI runs; the desktop app keeps its own.
                DispatchQueue.main.async { self.claude = []; self.claudeNote = "sign-in expired · run claude in Terminal" }
                return
            case .missing:
                DispatchQueue.main.async { self.claude = []; self.claudeNote = "no Claude Code CLI sign-in" }
                return
            }
            var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
            req.timeoutInterval = 15
            URLSession.shared.dataTask(with: req) { data, resp, _ in
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200, let data,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    DispatchQueue.main.async {
                        // The note is drawn only when there are no meters, and meters from
                        // a sign-in that is no longer accepted would never be replaced.
                        if code == 401 { self.claude = [] }
                        self.claudeNote = code == 401 ? "Claude sign-in expired" : nil
                    }
                    return
                }
                var out: [Meter] = []
                for (key, label) in [("five_hour", "5h"), ("seven_day", "week")] {
                    guard let w = obj[key] as? [String: Any], let u = w["utilization"] as? Double else { continue }
                    out.append(Meter(label: label, percent: u, resetsAt: Self.date(w["resets_at"])))
                }
                DispatchQueue.main.async { self.claude = out; self.claudeNote = nil }
            }.resume()
        }
    }

    private static func date(_ v: Any?) -> Date? {
        if let s = v as? String {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
        }
        if let d = v as? Double { return Date(timeIntervalSince1970: d > 1e12 ? d / 1000 : d) }
        return nil
    }

    private enum TokenResult { case ok(String), expired, missing }

    private static func claudeToken() -> TokenResult {
        // Test builds are signed anew each time, so macOS would ask for the keychain
        // password on every run: LINTEL_NO_KEYCHAIN=1 makes them skip the read.
        if ProcessInfo.processInfo.environment["LINTEL_NO_KEYCHAIN"] != nil { return .missing }
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Claude Code-credentials",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = obj["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String else { return .missing }
        if let exp = oauth["expiresAt"] as? Double, Date(timeIntervalSince1970: exp / 1000) < Date() { return .expired }
        return .ok(token)
    }
}

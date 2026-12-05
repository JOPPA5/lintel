import AppKit

/// Something the user wrote down for themselves: a note or a todo, usually about one
/// session. Lives only in Lintel's own folder until the user moves it somewhere.
struct Note: Codable, Identifiable, Hashable {
    var id = UUID()
    var text: String
    var todo: Bool
    var done = false
    var created = Date()
    var sessionID: String?      // AgentSession.id it was written on
    var sessionTitle: String?
    var link: String?           // deep link back to that session, if it has one
    var appBundleID: String?
    var sentTo: String?         // "Notes" / "Claude": where it was last moved
}

/// Notes, todos and pinned sessions, kept in one small JSON file readable only by the user.
final class NotesStore: ObservableObject {
    @Published private(set) var notes: [Note] = []
    @Published private(set) var pinned: Set<String> = []

    private struct File: Codable { var notes: [Note]; var pinned: [String] }
    private let path: String?

    /// `persist: false` keeps everything in memory (the README renderer).
    init(persist: Bool = true) {
        path = persist ? HookSocket.dir + "/notes.json" : nil
        guard let path, let data = FileManager.default.contents(atPath: path),
              let f = try? JSONDecoder().decode(File.self, from: data) else { return }
        notes = f.notes
        pinned = Set(f.pinned)
    }

    /// Open items first (newest on top), finished todos last.
    var ordered: [Note] {
        notes.sorted { a, b in a.done != b.done ? !a.done : a.created > b.created }
    }
    var open: Int { notes.filter { !$0.done }.count }
    func count(for sessionID: String) -> Int { notes.filter { $0.sessionID == sessionID && !$0.done }.count }

    func add(_ text: String, todo: Bool, session: AgentSession?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        var n = Note(text: t, todo: todo)
        if let s = session {
            n.sessionID = s.id
            n.sessionTitle = s.title
            if case let .url(u, b) = s.open { n.link = u.absoluteString; n.appBundleID = b }
        }
        notes.append(n)
        save()
    }

    func toggleDone(_ id: UUID) { change(id) { $0.done.toggle() } }
    func markSent(_ id: UUID, to place: String) { change(id) { $0.sentTo = place } }
    func remove(_ id: UUID) { notes.removeAll { $0.id == id }; save() }

    func togglePin(_ sessionID: String) {
        if pinned.contains(sessionID) { pinned.remove(sessionID) } else { pinned.insert(sessionID) }
        save()
    }

    func setDemo(notes: [Note], pinned: Set<String>) { self.notes = notes; self.pinned = pinned }

    private func change(_ id: UUID, _ f: (inout Note) -> Void) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        f(&notes[i])
        save()
    }

    private func save() {
        guard let path, let data = try? JSONEncoder().encode(File(notes: notes, pinned: pinned.sorted())) else { return }
        try? FileManager.default.createDirectory(atPath: HookSocket.dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let url = URL(fileURLWithPath: path)
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }
}

/// Moving a note out of Lintel: into Apple Notes, or into a chat with Claude.
enum NoteMover {
    static func plain(_ n: Note) -> String {
        let mark = n.todo ? (n.done ? "☑ " : "☐ ") : ""
        return mark + n.text + (n.sessionTitle.map { "\n— \($0)" } ?? "")
    }

    static func plain(_ notes: [Note]) -> String {
        notes.map { n in
            (n.todo ? (n.done ? "☑ " : "☐ ") : "• ") + n.text + (n.sessionTitle.map { " (\($0))" } ?? "")
        }.joined(separator: "\n")
    }

    /// Hands the text to Notes' own share sheet (you pick the note or folder and press
    /// Save). If that sheet is not available, makes a new note by script instead, for
    /// which macOS asks once whether Lintel may control Notes.
    @discardableResult
    static func toNotes(_ text: String) -> Bool {
        if let service = NSSharingService(named: NSSharingService.Name("com.apple.Notes.SharingExtension")),
           service.canPerform(withItems: [text]) {
            NSApp.activate(ignoringOtherApps: true)
            service.perform(withItems: [text])
            return true
        }
        let html = text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\n", with: "<br>")
        let quoted = html
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        var error: NSDictionary?
        NSAppleScript(source: "tell application \"Notes\" to make new note with properties {body:\"\(quoted)\"}")?
            .executeAndReturnError(&error)
        return error == nil
    }

    /// A new Claude Code chat with the text already in the message box (not sent).
    @discardableResult
    static func toNewClaudeChat(_ text: String) -> Bool {
        var c = URLComponents()
        c.scheme = "claude"; c.host = "code"; c.path = "/new"
        // The app refuses a prefilled text that starts with "/" (it would read as a command).
        let q = text.hasPrefix("/") ? " " + text : text
        c.queryItems = [URLQueryItem(name: "q", value: String(q.prefix(4000)))]
        guard let url = c.url else { return false }
        Opener.open(.url(url, appBundleID: "com.anthropic.claudefordesktop"))
        return true
    }

    /// A new, empty Claude Code chat in a folder.
    @discardableResult
    static func newClaudeChat(in folder: String) -> Bool {
        var c = URLComponents()
        c.scheme = "claude"; c.host = "code"; c.path = "/new"
        c.queryItems = [URLQueryItem(name: "folder", value: folder)]
        guard let url = c.url else { return false }
        Opener.open(.url(url, appBundleID: "com.anthropic.claudefordesktop"))
        return true
    }

    /// An existing chat cannot be typed into from outside: the text goes to the
    /// clipboard and the chat opens, ready for ⌘V.
    static func toClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

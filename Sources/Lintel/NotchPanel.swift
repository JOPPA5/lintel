import AppKit
import Carbon
import ServiceManagement
import SwiftUI

/// A note being written in the panel, for one session or for none.
struct Compose: Equatable {
    var session: AgentSession?
    var todo: Bool
    /// Not a note at all: the text becomes a `/goal …` message for that session's chat.
    var goal = false
}

struct Peek: Equatable {
    let session: AgentSession
    let needsYou: Bool
}

final class NotchUI: ObservableObject {
    // The three the 30 Hz mouse timer reads announce their changes by hand: reading a
    // @Published property goes through a key path and a dynamic cast (about 10 µs each,
    // several per tick). For SwiftUI this is the same thing @Published does.
    var expanded = false { willSet { if newValue != expanded { objectWillChange.send() } } }
    var notchSize = CGSize(width: 190, height: 32) { willSet { if newValue != notchSize { objectWillChange.send() } } }
    var keyboardMode = false { willSet { if newValue != keyboardMode { objectWillChange.send() } } }
    @Published var peek: Peek?
    /// Off (⌃⌥L): only the screen's own notch is left; nothing opens, drops down or sounds.
    /// Not kept across launches: an app that starts invisible looks like one that did not start.
    @Published var on = true
    @Published var finishedPulse = 0     // goes up by one when a session finishes: one run of light
    @Published var near = false          // the pointer is close to the closed notch
    @Published var selectedID: String?
    @Published var showIdle = false
    @Published var soundOn = UserDefaults.standard.object(forKey: "soundOn") as? Bool ?? true {
        didSet { UserDefaults.standard.set(soundOn, forKey: "soundOn") }
    }
    @Published var openAtLogin = SMAppService.mainApp.status == .enabled
    /// Parallel view: the answer widget left of the notch and the notes widget right of it.
    @Published var parallel = UserDefaults.standard.bool(forKey: "parallel") {
        didSet { if persists { UserDefaults.standard.set(parallel, forKey: "parallel") } }
    }
    @Published var focusID: String?       // the row last pointed at: its answer is shown
    @Published var compose: Compose? { didSet { if compose != nil { wantsKey?() } } }
    @Published var draft = ""
    /// Find a session: ⌘F (or ⌃F) while the panel is open. The field shows only then.
    @Published var searching = false { didSet { if searching && !oldValue { wantsKey?() } } }
    @Published var query = ""
    @Published var flash: String?         // one line of feedback in the notes widget
    @Published var toast: String?         // one line under the closed notch, after an action that closed it
    private var toastToken = 0

    /// Shown under the closed notch for a few seconds: the panel has just closed behind an
    /// action, and this is where the user learns what to do next.
    func showToast(_ text: String) {
        toastToken += 1
        let token = toastToken
        toast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            if self?.toastToken == token { self?.toast = nil }
        }
    }
    var persists = true                   // false in image renders: they must not change settings
    /// Answers already read, by session and the preview they belong to: pointing back at a
    /// row shows its answer at once.
    var answers: [String: String?] = [:]
    var answerHeight: CGFloat = 60        // last laid-out height, so the widget opens at its size
    var dismiss: (() -> Void)?            // the user is leaving for another app: close now
    private var pointToken = 0

    /// Pointing at a row shows its answer only after the pointer rests there a moment, so
    /// crossing rows on the way to a widget does not flip through their answers.
    func point(_ id: String?) {
        pointToken += 1
        let token = pointToken
        guard let id, id != focusID else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
            if self?.pointToken == token { self?.focusID = id }
        }
    }
    var demoAnswer: String?               // fixed text for the README renderer
    var wantsKey: (() -> Void)?           // typing needs the panel to be key
    private var flashToken = 0

    func say(_ text: String) {
        flashToken += 1
        let token = flashToken
        flash = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            if self?.flashToken == token { self?.flash = nil }
        }
    }

    var contentSize: CGSize = .zero
    /// Where the notch and each widget are drawn, in the panel's own coordinates (top-left
    /// origin). The pointer keeps the panel open only over one of these, not over the
    /// empty space between or under them.
    var zones: [String: CGRect] = [:]

    func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            NSLog("Lintel: login item change failed: \(error)")
        }
        openAtLogin = SMAppService.mainApp.status == .enabled
    }
}

/// Borderless panels refuse key status by default; this one takes it while the shortcut
/// has it open, so arrow keys / Return / Esc reach it — without activating the app.
private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// A transparent, click-through panel pinned to the top centre of the notched screen.
/// Mouse position is polled (no Accessibility permission needed); the panel only takes
/// clicks while the pointer is over the black notch shape.
final class NotchController {
    private let panel: NSPanel
    private let ui = NotchUI()
    private let store: SessionStore
    private let usage: UsageStore
    private let notes: NotesStore
    private let prs: PullRequestStore
    private var leftAt: Date?
    private var enteredAt: Date?          // pointer came onto the closed notch
    private var lastDistance: CGFloat = 0
    private var suppressed = false        // just dismissed: stay closed until the pointer leaves
    private var timers: [Timer] = []
    private var hotKey: HotKey?
    private var powerKey: HotKey?
    private var findKeys: [HotKey] = []   // ⌘F / ⌃F, held only while the panel is open
    private var peekToken = 0
    private var usageArmed = false
    private var debugForceOpen = false
    private static let canvas = CGSize(width: 1120, height: 680)

    init(store: SessionStore, usage: UsageStore, notes: NotesStore, prs: PullRequestStore) {
        self.prs = prs
        self.store = store
        self.usage = usage
        self.notes = notes
        panel = KeyablePanel(contentRect: NSRect(origin: .zero, size: Self.canvas),
                             styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        // Key only when the shortcut asks for it. Otherwise a click on Allow, Deny, the
        // bell or "Idle" made the panel key, and typing went to it instead of the app in
        // front until the user clicked elsewhere.
        panel.becomesKeyOnlyIfNeeded = true

        let root = NotchView(store: store, ui: ui, usage: usage, notes: notes, prs: prs)
        let host = FirstMouseHostingView(rootView: root)
        host.sizingOptions = []
        panel.contentView = host

        place()
        panel.orderFrontRegardless()

        let nc = NotificationCenter.default
        nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.place()
        }
        nc.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            self?.ui.compose = nil            // the draft text stays for next time
            self?.ui.searching = false
            self?.closeKeyboardMode()
        }
        ui.wantsKey = { [weak self] in self?.panel.makeKeyAndOrderFront(nil) }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.panel.isKeyWindow else { return e }
            return self.handleKey(e) ? nil : e
        }

        store.onEvent = { [weak self] e in self?.handle(e) }
        // Opening a session, Notes or a new chat means the user is going there.
        store.onOpen = { [weak self] in self?.dismiss() }
        ui.dismiss = { [weak self] in self?.dismiss() }

        // ⌃⌥N opens the list with keyboard control.
        hotKey = HotKey(keyCode: UInt32(kVK_ANSI_N), modifiers: UInt32(controlKey | optionKey)) { [weak self] in
            self?.toggleKeyboardMode()
        }

        // ⌃⌥L turns Lintel off and on. (Not ⌘L: a global shortcut would take it from every
        // browser's address bar.)
        powerKey = HotKey(keyCode: UInt32(kVK_ANSI_L), modifiers: UInt32(controlKey | optionKey)) { [weak self] in
            self?.togglePower()
        }

        if ProcessInfo.processInfo.environment["LINTEL_DEBUG"] != nil {
            ui.expanded = true
            debugForceOpen = true
            timers.append(Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                guard let self else { return }
                print("expanded=\(self.ui.expanded) zones=\(self.ui.zones) content=\(self.ui.contentSize) approvals=\(self.store.approvals.mapValues { $0.map { "\($0.display) [allow=\($0.allowable)]" } }) waiting=\(self.store.waiting)")
                fflush(stdout)
            })
        }
        timers.append(Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.trackMouse() })
        timers.append(Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            guard let self, self.usageArmed else { return }
            self.usage.refresh()
        })
    }

    private static func notchScreen() -> NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main
    }

    private func place() {
        guard let s = Self.notchScreen() else { return }
        let f = s.frame
        var w: CGFloat = 0
        if let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            w = f.width - l.width - r.width
        }
        // Screens without a notch get a small pill under the menu bar's centre.
        let h = s.safeAreaInsets.top > 0 ? s.safeAreaInsets.top : max(24, f.maxY - s.visibleFrame.maxY)
        ui.notchSize = CGSize(width: w > 0 ? w : 150, height: h)
        panel.setFrame(NSRect(x: f.midX - Self.canvas.width / 2, y: f.maxY - Self.canvas.height,
                              width: Self.canvas.width, height: Self.canvas.height), display: true)
    }

    private func setExpanded(_ open: Bool) {
        guard ui.expanded != open else { return }
        ui.expanded = open
        if open {
            // While the panel is open ⌘F is its search, as in any window you are looking at;
            // the app in front gets the shortcut back the moment the panel closes.
            let find: () -> Void = { [weak self] in self?.ui.searching = true }
            findKeys = [HotKey(keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(cmdKey), action: find),
                        HotKey(keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(controlKey), action: find)]
        } else {
            findKeys = []
            ui.searching = false
            ui.query = ""
        }
        if open {
            ui.peek = nil
            ui.toast = nil
            usageArmed = true      // the keychain prompt (if any) comes when you first look
            usage.refresh()
            if ui.parallel { prs.refresh() }      // only while its widget can be seen
        }
    }

    private func togglePower() {
        ui.on.toggle()
        guard !ui.on else { return }
        if ui.keyboardMode { closeKeyboardMode() }
        setExpanded(false)
        ui.peek = nil
        ui.toast = nil
        ui.near = false
        panel.ignoresMouseEvents = true
    }

    private func trackMouse() {
        if debugForceOpen || !ui.on { return }
        let m = NSEvent.mouseLocation
        let fr = panel.frame
        let margin: CGFloat = ui.expanded ? 8 : 2
        // Collapsed, only the notch counts; open, the notch and both widgets do.
        var zones = ui.expanded ? Array(ui.zones.values) : ui.zones["notch"].map { [$0] } ?? []
        if zones.isEmpty {
            zones = [CGRect(x: (fr.width - ui.notchSize.width) / 2, y: 0, width: ui.notchSize.width, height: ui.notchSize.height)]
        }
        // How far the pointer is from the nearest part of the panel (0 = on it).
        let distance = zones.map { z -> CGFloat in
            let r = NSRect(x: fr.minX + z.minX, y: fr.maxY - z.maxY, width: z.width, height: z.height + 2)
            return hypot(max(r.minX - m.x, 0, m.x - r.maxX), max(r.minY - m.y, 0, m.y - r.maxY))
        }.min() ?? .infinity
        let inside = distance <= margin
        // The edge lights up as the pointer comes close, before the panel opens.
        let near = !ui.expanded && distance <= 20
        if ui.near != near { ui.near = near }
        let now = Date()

        if inside {
            leftAt = nil
            if !ui.expanded && !suppressed {
                // Open only for a pointer that rests on the notch: one passing through on
                // its way to the menu bar is not asking for the panel.
                // An approval banner has buttons: resting on it must not open the panel over them.
                let onButtons = ui.peek.map { $0.needsYou && store.approvals[$0.session.nativeID] != nil } == true
                    && m.y < fr.maxY - ui.notchSize.height - 2
                if onButtons { enteredAt = nil }
                else if enteredAt == nil { enteredAt = now }
                else if now.timeIntervalSince(enteredAt!) >= 0.15 { enteredAt = nil; setExpanded(true) }
            }
        } else {
            enteredAt = nil
            suppressed = false
            // Never close under a note or a search being typed.
            if ui.expanded && !ui.keyboardMode && ui.compose == nil && !ui.searching {
                // Guess where the pointer is going. Still close by, or coming back: wait.
                // Well away: the user is back at their work, close at once.
                if leftAt == nil || distance < lastDistance - 0.5 { leftAt = now }
                let grace: TimeInterval = distance > 140 ? 0 : distance > 40 ? 0.18 : 0.45
                if now.timeIntervalSince(leftAt!) >= grace {
                    setExpanded(false); leftAt = nil
                    // A click that did need the keyboard (selecting text) must not keep it.
                    if panel.isKeyWindow { panel.orderOut(nil); panel.orderFrontRegardless() }
                }
            }
        }
        lastDistance = distance
        let ignore = !inside
        if panel.ignoresMouseEvents != ignore { panel.ignoresMouseEvents = ignore }
    }

    /// The user picked something that takes them to another app: close now, and do not
    /// reopen just because the pointer is still on the notch.
    private func dismiss() {
        ui.compose = nil
        ui.searching = false
        ui.query = ""
        if ui.keyboardMode { closeKeyboardMode() }
        setExpanded(false)
        leftAt = nil
        enteredAt = nil
        suppressed = true
        if panel.isKeyWindow { panel.orderOut(nil); panel.orderFrontRegardless() }
    }

    // MARK: Keyboard mode (⌃⌥N)

    private func toggleKeyboardMode() {
        if ui.keyboardMode { closeKeyboardMode(); return }
        ui.on = true      // asking for the list is asking for Lintel
        ui.keyboardMode = true
        setExpanded(true)
        ui.selectedID = store.visibleOrder(showIdle: ui.showIdle, pinned: notes.pinned).first?.id
        panel.makeKeyAndOrderFront(nil)
    }

    private func closeKeyboardMode() {
        guard ui.keyboardMode else { return }
        ui.keyboardMode = false
        ui.selectedID = nil
        setExpanded(false)
        if panel.isKeyWindow { panel.orderOut(nil); panel.orderFrontRegardless() }
    }

    private func handleKey(_ e: NSEvent) -> Bool {
        if ui.compose != nil {
            // Typing a note: every key belongs to the text field, except Esc, which cancels.
            if e.keyCode == 53 { ui.compose = nil; return true }
            return false
        }
        let found = !ui.query.trimmingCharacters(in: .whitespaces).isEmpty
        let order = found ? store.matching(ui.query) : store.visibleOrder(showIdle: ui.showIdle, pinned: notes.pinned)
        let idx = order.firstIndex { $0.id == ui.selectedID }
        // Return on a search opens the first match when none was picked with the arrows.
        let selected = idx.map { order[$0] } ?? (found ? order.first : nil)
        let cmd = e.modifierFlags.contains(.command)
        if ui.searching {
            // Typing a search: letters belong to the field; Esc, the arrows and Return act.
            guard [53, 125, 126, 36, 76].contains(Int(e.keyCode)) else { return false }
            if e.keyCode == 53 {
                // Esc clears the search first, then leaves it.
                if !ui.query.isEmpty { ui.query = ""; ui.selectedID = nil; return true }
                ui.searching = false
                if !ui.keyboardMode {
                    ui.selectedID = nil
                    if panel.isKeyWindow { panel.orderOut(nil); panel.orderFrontRegardless() }
                    return true
                }
            }
        }
        switch (e.keyCode, e.charactersIgnoringModifiers?.lowercased()) {
        case (53, _):                                   // Esc
            closeKeyboardMode()
        case (125, _):                                  // ↓
            if !order.isEmpty { ui.selectedID = order[min((idx ?? -1) + 1, order.count - 1)].id }
        case (126, _):                                  // ↑
            if !order.isEmpty { ui.selectedID = order[max((idx ?? order.count) - 1, 0)].id }
        case (36, _), (76, _):                          // Return
            if let s = selected { closeKeyboardMode(); store.open(s) }       // opening closes the panel
        case (_, "y") where cmd, (_, "n") where cmd:
            // The request shown on the selected row (or the first row that has one).
            let s = selected.flatMap { store.approvals[$0.nativeID] != nil ? $0 : nil }
                ?? order.first { store.approvals[$0.nativeID] != nil }
            if let s, let p = store.approvals[s.nativeID]?.first {
                // A long list scrolls, so a request on another row than the selected one
                // may be out of view: select it (which scrolls to it), answer on the next press.
                if s.id != ui.selectedID && order.count > 8 { ui.selectedID = s.id; break }
                store.decide(p, e.charactersIgnoringModifiers?.lowercased() == "y" ? .allow : .deny)
            }
        default:
            return false
        }
        return true
    }

    // MARK: Finished / needs-you: sound + peek

    private func handle(_ e: SessionEvent) {
        guard ui.on else { return }
        let (s, needs): (AgentSession, Bool) = {
            switch e {
            case .finished(let s): return (s, false)
            case .needsYou(let s): return (s, true)
            }
        }()
        // Stay quiet if you are already looking at the app that owns the session.
        let owner: String? = {
            switch s.open {
            case let .url(_, b): return b
            case let .app(b): return b
            case .activateAncestor: return nil
            }
        }()
        let looking = owner != nil && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == owner
        if ui.soundOn && !looking {
            NSSound(named: needs ? "Ping" : "Glass")?.play()
        }
        guard !ui.expanded else { return }
        if !needs { ui.finishedPulse += 1 }
        peekToken += 1
        let token = peekToken
        ui.peek = Peek(session: s, needsYou: needs)
        // A command waiting for Allow stays long enough to be read and answered.
        let stays: TimeInterval = store.approvals[s.nativeID] != nil ? 30 : needs ? 8 : 5
        DispatchQueue.main.asyncAfter(deadline: .now() + stays) { [weak self] in
            guard let self, self.peekToken == token else { return }
            self.ui.peek = nil
        }
    }
}

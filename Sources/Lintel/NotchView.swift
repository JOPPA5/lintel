import SwiftUI

let doneGreen = Color(red: 0.36, green: 0.84, blue: 0.52)
let waitAmber = Color(red: 1.0, green: 0.74, blue: 0.3)
let denyRed = Color(red: 1.0, green: 0.42, blue: 0.4)
let loopPurple = Color(red: 0.71, green: 0.62, blue: 1.0)

struct NotchView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var ui: NotchUI
    @ObservedObject var usage: UsageStore
    @ObservedObject var notes: NotesStore
    @ObservedObject var prs: PullRequestStore

    private let wing: CGFloat = 62
    private let lip: CGFloat = 1
    private let expandedWidth: CGFloat = 460
    private let peekWidth: CGFloat = 380
    private let sideWidth: CGFloat = 300

    private var showSides: Bool { ui.expanded && ui.parallel }

    /// The session whose answer the left widget shows: the row last pointed at, else the
    /// newest finished one, else the first row.
    private var focused: AgentSession? {
        store.sessions.first { $0.id == ui.focusID }
            ?? store.sessions.first { store.finished.contains($0.id) }
            ?? store.sessions.first
    }

    var body: some View {
        // Parallel view: two floating widgets beside the notch, equal widths so the notch
        // stays on the camera.
        HStack(alignment: .top, spacing: 10) {
            if showSides {
                AnswerWidget(session: focused, ui: ui, onOpen: { store.open($0) })
                    .frame(width: sideWidth)
                    .zone("answer", ui)
                    .padding(.top, ui.notchSize.height + 6)
                    .transition(.opacity)
            }
            notch.zone("notch", ui)
            if showSides {
                VStack(spacing: 10) {
                    NotesWidget(notes: notes, ui: ui, store: store)
                    PullRequestWidget(prs: prs, ui: ui)
                }
                    .frame(width: sideWidth)
                    .zone("notes", ui)
                    .padding(.top, ui.notchSize.height + 6)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16).delay(showSides ? 0.12 : 0), value: showSides)
            // The hover zone follows this measured size. (A preference key never fired
            // inside the NSHostingView here, so the size is pushed straight from the reader.)
            .background(GeometryReader { g in
                Color.clear
                    .onAppear { ui.contentSize = g.size }
                    .onChange(of: g.size) { _, size in ui.contentSize = size }
            })
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .environment(\.colorScheme, .dark)
            // The panel is rarely the key window; without this the system greys its controls.
            .environment(\.controlActiveState, .key)
    }

    private var width: CGFloat {
        if ui.expanded { return expandedWidth }
        if ui.peek != nil || ui.toast != nil { return max(peekWidth, ui.notchSize.width + wing * 2) }
        return ui.notchSize.width + wing * 2
    }

    private var notch: some View {
        let radius: CGFloat = ui.expanded ? 20 : (ui.peek != nil || ui.toast != nil ? 16 : 10)
        return VStack(spacing: 0) {
            bar
            // The screen's own notch ends exactly at the bar's height and would cut the
            // light on our bottom edge where the camera is: the shape reaches a little lower.
            Color.clear.frame(height: lip)
            if ui.expanded {
                panel.transition(.opacity.combined(with: .move(edge: .top)))
            } else if let peek = ui.peek {
                banner(peek)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            } else if let toast = ui.toast {
                HStack(spacing: 8) {
                    Image(systemName: "doc.on.clipboard").foregroundStyle(.white.opacity(0.6))
                    Text(toast).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.white.opacity(0.9))
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, PeekBanner.inset).padding(.top, 2).padding(.bottom, 14)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .frame(width: width)
        .background {
            if isStill || !ui.expanded {
                NotchShape(radius: radius).fill(Color.black)
            } else {
                // Open, the panel is the same black glass as the widgets. The strip beside
                // the camera stays pure black and fades into the glass just under it, so no
                // edge shows where the screen's own notch ends.
                ZStack(alignment: .top) {
                    Glass().overlay(Color.black.opacity(0.86))
                    LinearGradient(stops: [.init(color: .black, location: 0),
                                           .init(color: .black, location: 0.55),
                                           .init(color: .clear, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: ui.notchSize.height + 30)
                }
            }
        }
        .clipShape(NotchShape(radius: radius))
        // Behind the notch, so only the half below its edge shows.
        .background(alignment: .bottom) {
            if ui.on && !ui.expanded && store.working > 0 {
                Aura(level: LimitLevel(usage.tightest?.percent), width: ui.notchSize.width + wing * 2 - 16)
                    .offset(y: Aura.height / 2)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.7), value: store.working > 0 && ui.on)
        // Off (⌃⌥L) the whole notch fades to nothing. Its shape never changes size for
        // this, so the light that runs along its edge has a still line to follow: coming
        // on, the notch fades in under the light; going off, it stays until the light is back.
        .opacity(ui.on ? 1 : 0)
        .animation(ui.on ? .easeOut(duration: 0.18) : .easeIn(duration: 0.16).delay(PowerTrace.run - 0.06), value: ui.on)
        .overlay { PowerTrace(on: ui.on, radius: radius) }
        .overlay { FinishSweep(pulse: ui.finishedPulse, radius: radius) }
        .overlay { EdgeGlow(radius: radius, lit: ui.near && ui.on && !ui.expanded) }
        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: ui.expanded)
        .animation(.spring(response: 0.5, dampingFraction: 0.86), value: ui.peek)
        .animation(.spring(response: 0.5, dampingFraction: 0.86), value: ui.toast)
    }

    /// Beside the camera: what is happening on the left, the sessions by state on the right.
    private var bar: some View {
        let busy = store.sessions.filter { $0.state == .working }
        let looping = busy.filter(\.isLooping).count
        // With a banner out, or the panel open, the notch is wider: the wings slide to its
        // edges and line up with what is shown below them, instead of floating where they were.
        let wide = ui.expanded || ui.peek != nil || ui.toast != nil
        let finished = ui.peek.map { !$0.needsYou } == true
        return HStack(spacing: 0) {
            LeftWing(working: busy.count, allLoops: !busy.isEmpty && looping == busy.count, limit: usage.tightest)
                .frame(width: wing, alignment: wide ? .leading : .center)
            Spacer(minLength: ui.notchSize.width)
            ZStack {
                if finished {
                    DrawnCheck().id(ui.peek?.session.id).transition(LeftWing.swap)
                } else {
                    StateCounts(waiting: store.waiting, done: store.finished.count,
                                loops: store.sessions.filter(\.isLooping).count)
                        .transition(LeftWing.swap)
                }
            }
            .animation(.spring(response: 0.45, dampingFraction: 0.85), value: finished)
            .frame(width: wing, alignment: wide ? .trailing : .center)
        }
        .padding(.horizontal, ui.expanded ? 22 : wide ? PeekBanner.inset : 0)
        .font(.system(size: 11, weight: .semibold).monospacedDigit())
        .frame(height: ui.notchSize.height)
    }

    private func banner(_ peek: Peek) -> some View {
        PeekBanner(peek: peek, approval: peek.needsYou ? store.approvals[peek.session.nativeID]?.first : nil,
                   onOpen: { store.open(peek.session); ui.peek = nil },
                   onDecide: { store.decide($0, $1); ui.peek = nil })
    }

    private var panel: some View {
        let needs = store.sessions.filter { $0.state == .waiting }
        let active = store.sessions.filter { $0.state == .working && !$0.isLooping }
        let loops = store.sessions.filter { $0.isLooping }
        let done = store.sessions.filter { $0.state == .idle && store.finished.contains($0.id) && !$0.isLooping }
        let quiet = store.sessions.filter { $0.state == .idle && !store.finished.contains($0.id) && !$0.isLooping }
        let kept = quiet.filter { notes.pinned.contains($0.id) }      // pinned: never folded away
        let idle = quiet.filter { !notes.pinned.contains($0.id) }
        let shown = needs.count + active.count + loops.count + done.count + kept.count + (ui.showIdle ? idle.count : 0)

        let asked = !ui.query.trimmingCharacters(in: .whitespaces).isEmpty
        let found = asked ? store.matching(ui.query) : []
        return VStack(alignment: .leading, spacing: 10) {
            // Only once asked for (⌘F): the panel stays as short as its sessions.
            if ui.searching || asked { SearchField(ui: ui) }
            let list = VStack(alignment: .leading, spacing: 12) {
                if asked {
                    // A search shows its matches and nothing else, idle sessions included.
                    if found.isEmpty {
                        Text("No session matches “\(ui.query)”")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.35))
                            .padding(.horizontal, 8)
                    }
                    StateGroup(title: "Found", tint: .white.opacity(0.6), items: found, store: store, ui: ui, notes: notes)
                } else {
                if shown == 0 && idle.isEmpty {
                    Text("No sessions running")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.35))
                        .padding(.horizontal, 8)
                }
                StateGroup(title: "Needs you", tint: waitAmber, items: needs, store: store, ui: ui, notes: notes)
                StateGroup(title: "Active", tint: .white.opacity(0.6), items: active, store: store, ui: ui, notes: notes)
                StateGroup(title: "Loops", tint: loopPurple, items: loops, store: store, ui: ui, notes: notes)
                StateGroup(title: "Finished", tint: doneGreen, items: done, store: store, ui: ui, notes: notes)
                StateGroup(title: "Pinned", tint: .white.opacity(0.6), items: kept, store: store, ui: ui, notes: notes)
                if !idle.isEmpty {
                    Button {
                        ui.showIdle.toggle()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: ui.showIdle ? "chevron.down" : "chevron.right")
                                .font(.system(size: 8, weight: .bold))
                            Text("IDLE · \(idle.count)")
                            Spacer()
                        }
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.35))
                        .padding(.horizontal, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if ui.showIdle {
                        StateGroup(title: nil, tint: .clear, items: idle, store: store, ui: ui, notes: notes)
                            .padding(.top, -8)
                    }
                }
                }
            }
            // A plain stack sizes the notch to its rows; scroll only when it would get too tall.
            if (asked ? found.count : shown) <= 8 {
                list
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) { list }
                        .frame(height: 440)
                        // The keyboard can select a row below the fold: bring it into view.
                        .onChange(of: ui.selectedID) { _, id in
                            if let id { proxy.scrollTo(id) }
                        }
                }
            }

            UsageFooter(usage: usage)
            controls
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private var controls: some View {
        HStack(spacing: 14) {
            Button { ui.soundOn.toggle() } label: {
                Image(systemName: ui.soundOn ? "bell.fill" : "bell.slash")
            }
            .help(ui.soundOn ? "Sound on finish: on" : "Sound on finish: off")
            Button { ui.toggleLogin() } label: {
                Label("Login", systemImage: ui.openAtLogin ? "checkmark.square.fill" : "square")
            }
            .help("Open Lintel at login")
            Button { ui.parallel.toggle() } label: {
                Label(notes.open > 0 && !ui.parallel ? "Parallel · \(notes.open)" : "Parallel",
                      systemImage: ui.parallel ? "checkmark.square.fill" : "square")
            }
            .help("Parallel view: the full answer on the left, your notes on the right")
            Spacer()
            Text(ui.keyboardMode ? "↑↓ select · ↩ open · ⌘Y allow · ⌘N deny · esc" : "⌃⌥N")
                .foregroundStyle(.white.opacity(0.3))
            Button("Quit") { NSApp.terminate(nil) }
        }
        .buttonStyle(.plain)
        .font(.system(size: 10.5))
        .foregroundStyle(.white.opacity(0.45))
        .padding(.horizontal, 4)
    }
}

/// Find a session by its title, project or last message. ⌘F (or ⌃F) while the panel is
/// open brings the field up; Esc clears it and then puts it away, ↑↓ pick a match, Return
/// opens it.
private struct SearchField: View {
    @ObservedObject var ui: NotchUI
    @FocusState private var typing: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
            if ui.searching && ui.persists {
                TextField("Search sessions", text: $ui.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.white)
                    .focused($typing)
                    .onAppear { typing = true }
            } else {
                Text(ui.query.isEmpty ? "Search" : ui.query)
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(ui.query.isEmpty ? 0.35 : 0.9))
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(ui.searching ? 0.12 : 0.07)))
        // While typing, the same silver light as the notch's edge: a fine line and a soft halo.
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .strokeBorder(Color.white.opacity(ui.searching ? 0.7 : 0), lineWidth: 1)
            .shadow(color: .white.opacity(ui.searching ? 0.5 : 0), radius: 4))
        .animation(.easeOut(duration: 0.18), value: ui.searching)
        .contentShape(Rectangle())
        .onTapGesture { ui.searching = true }
    }
}

/// One state group; draws nothing when empty.
private struct StateGroup: View {
    /// Clipboard + open + a line under the notch saying what to do.
    private func handOver(_ s: AgentSession, _ text: String) {
        NoteMover.toClipboard(text)
        store.open(s)
        ui.showToast("Copied — paste into the chat with ⌘V, then Return")
    }

    let title: String?
    let tint: Color
    let items: [AgentSession]
    @ObservedObject var store: SessionStore
    @ObservedObject var ui: NotchUI
    @ObservedObject var notes: NotesStore

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                if let title {
                    Text("\(title.uppercased()) · \(items.count)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 2)
                }
                ForEach(items) { s in
                    let queue = store.approvals[s.nativeID] ?? []
                    SessionRow(session: s,
                               finished: store.finished.contains(s.id),
                               approval: queue.first,
                               queued: queue.count,
                               selected: ui.selectedID == s.id,
                               pinned: notes.pinned.contains(s.id),
                               noteCount: notes.count(for: s.id),
                               onOpen: { store.open(s) },
                               onDecide: { p, d in store.decide(p, d) },
                               shownInAnswer: ui.parallel && ui.focusID == s.id,
                               onPoint: { ui.point($0 ? s.id : nil) })
                        .id(s.id)
                        .contextMenu {
                            Button(notes.pinned.contains(s.id) ? "Unpin" : "Pin") { notes.togglePin(s.id) }
                            Button("Add note…") { ui.parallel = true; ui.compose = Compose(session: s, todo: false) }
                            Button("Add todo…") { ui.parallel = true; ui.compose = Compose(session: s, todo: true) }
                            if s.provider == .claude {
                                Divider()
                                // A running chat cannot be typed into from outside, so these
                                // put the message on the clipboard and open the chat.
                                Button("Set a goal…") {
                                    ui.parallel = true
                                    ui.compose = Compose(session: s, todo: false, goal: true)
                                }
                                if case .url = s.open {
                                    Button("Move to the cloud") { handOver(s, "Move this session to the cloud.") }
                                }
                                if let cwd = s.cwd {
                                    Button("New chat in this folder") { if NoteMover.newClaudeChat(in: cwd) { ui.dismiss?() } }
                                }
                            }
                            Divider()
                            Button("Open session") { store.open(s) }
                        }
                }
            }
        }
    }
}

private struct SessionRow: View {
    let session: AgentSession
    let finished: Bool
    let approval: PendingApproval?
    let queued: Int
    let selected: Bool
    let pinned: Bool
    let noteCount: Int
    let onOpen: () -> Void
    let onDecide: (PendingApproval, Decision) -> Void
    let shownInAnswer: Bool                // its answer is the one in the left widget
    let onPoint: (Bool) -> Void
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                icon.frame(width: 16, height: 16)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(session.title)
                            .font(.system(size: 12.5, weight: finished || session.state != .idle ? .semibold : .regular))
                            .foregroundStyle(.white.opacity(session.state == .idle && !finished ? 0.7 : 1))
                            .lineLimit(1)
                        if pinned {
                            Image(systemName: "pin.fill").font(.system(size: 8)).foregroundStyle(waitAmber)
                        }
                        if noteCount > 0 {
                            Label("\(noteCount)", systemImage: "note.text")
                                .labelStyle(.titleAndIcon)
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(waitAmber.opacity(0.9))
                        }
                    }
                    subtitle
                        .font(.system(size: 10.5))
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(approval == nil ? label : (queued > 1 ? "1 of \(queued)" : "wants to run"))
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(labelColor)
            }
            if let approval { request(approval) }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(0.55)
                      : Color.white.opacity(hover ? 0.10 : shownInAnswer ? 0.08 : (finished || approval != nil ? 0.045 : 0)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(Color.white.opacity(0), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onHover { hover = $0; onPoint($0) }
        .onTapGesture(perform: onOpen)
        .help(approval.map { "\($0.tool)\n\n\($0.exact)" } ?? session.preview ?? "")
    }

    private var subtitle: some View {
        HStack(spacing: 4) {
            Text(session.project).foregroundStyle(.white.opacity(0.38))
            if session.helpers > 0 {
                Text("+\(session.helpers) agent\(session.helpers == 1 ? "" : "s")").foregroundStyle(.white.opacity(0.38))
            }
            if approval != nil {
                Text("·").foregroundStyle(.white.opacity(0.25))
                Text("waiting for your answer").foregroundStyle(waitAmber.opacity(0.8))
            } else if let p = session.preview {
                Text("·").foregroundStyle(.white.opacity(0.25))
                Text(p).foregroundStyle(.white.opacity(0.55))
            }
        }
    }

    /// What it wants to run, whole, and the two answers under it — in the panel's own
    /// language: white for the main action, a quiet capsule for the other, no colour blocks.
    private func request(_ approval: PendingApproval) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(approval.tool)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.4))
                // The exact input, whole: wrapped, never cut by the row width, so what
                // you allow is everything you read.
                Text(approval.shown)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.06)))

            HStack(spacing: 6) {
                Spacer(minLength: 0)
                Button { onDecide(approval, .deny) } label: { answer("Deny", hint: selected ? "⌘N" : nil) }
                    .buttonStyle(AnswerStyle(primary: false))
                if approval.allowable {
                    Button { onDecide(approval, .allow) } label: { answer("Allow", hint: selected ? "⌘Y" : nil) }
                        .buttonStyle(AnswerStyle(primary: true))
                } else {
                    // Too long to show whole, or has hidden characters: review it in Claude.
                    Button(action: onOpen) { answer("Review in Claude", hint: nil) }
                        .buttonStyle(AnswerStyle(primary: true))
                }
            }
        }
        .padding(.leading, 26)       // under the title, clear of the state icon
    }

    private func answer(_ title: String, hint: String?) -> some View {
        HStack(spacing: 5) {
            Text(title).font(.system(size: 11, weight: .semibold))
            if let hint {
                Text(hint).font(.system(size: 9.5, weight: .medium)).opacity(0.5)
            }
        }
    }

    @ViewBuilder private var icon: some View {
        switch session.state {
        case .working: WorkingIndicator(color: session.isLooping ? loopPurple : .white.opacity(0.9), size: 14)
        case .waiting: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(waitAmber)
        case .idle:
            if session.isLooping {
                // Between two turns of its loop: the same grid, still, in the loop colour.
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(loopPurple)
            } else if finished {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(doneGreen)
            } else {
                Circle().stroke(Color.white.opacity(0.25), lineWidth: 1.5).frame(width: 9, height: 9)
            }
        }
    }

    private var label: String {
        if session.isLooping, let loop = session.loop {
            if session.state == .working { return "loop · running" }
            guard let next = loop.nextAt else { return "loop · scheduled" }
            let s = Int(next.timeIntervalSinceNow)
            return s <= 0 ? "loop · due" : "loop · next in \(s >= 3600 ? "\(s / 3600)h" : "\(max(1, s / 60))m")"
        }
        switch session.state {
        case .working: return "working"
        case .waiting: return session.detail ?? "needs you"
        case .idle: return finished ? "done · \(shortAge(session.changedAt))" : shortAge(session.changedAt)
        }
    }

    private var labelColor: Color {
        if session.isLooping { return loopPurple }
        switch session.state {
        case .working: return .white.opacity(0.55)
        case .waiting: return waitAmber
        case .idle: return finished ? doneGreen : .white.opacity(0.3)
        }
    }
}

/// Allow / Deny: the panel's capsule, white when it is the main answer. Brightens under
/// the pointer and dips when pressed.
private struct AnswerStyle: ButtonStyle {
    let primary: Bool

    func makeBody(configuration: Configuration) -> some View {
        AnswerFace(configuration: configuration, primary: primary)
    }

    private struct AnswerFace: View {
        let configuration: Configuration
        let primary: Bool
        @State private var hover = false

        var body: some View {
            configuration.label
                .foregroundStyle(primary ? Color.black : Color.white.opacity(hover ? 0.95 : 0.75))
                .padding(.horizontal, 14)
                .frame(height: 24)
                .background(Capsule().fill(primary ? Color.white.opacity(hover ? 1 : 0.9)
                                                   : Color.white.opacity(hover ? 0.18 : 0.1)))
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .animation(.easeOut(duration: 0.12), value: hover)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
                .contentShape(Capsule())
                .onHover { hover = $0 }
        }
    }
}

private struct UsageFooter: View {
    @ObservedObject var usage: UsageStore

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Divider().overlay(Color.white.opacity(0.08))
            if usage.claudeEnabled || !usage.claude.isEmpty {
                row("Claude", usage.claude, note: usage.claudeNote ?? (usage.claude.isEmpty ? "loading" : nil))
                    .contextMenu { Button("Turn off Claude usage") { usage.claudeEnabled = false } }
            } else {
                Button { usage.claudeEnabled = true } label: {
                    row("Claude", [], note: "usage off · click to turn on")
                }
                .buttonStyle(.plain)
                .help("Reads Claude Code's sign-in from your keychain; macOS will ask for your password")
            }
            row("Codex", usage.codex, note: nil)
        }
        .padding(.horizontal, 6)
    }

    @ViewBuilder private func row(_ name: String, _ meters: [Meter], note: String?) -> some View {
        if !meters.isEmpty || note != nil {
            HStack(spacing: 12) {
                Text(name)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.45))
                    .frame(width: 42, alignment: .leading)
                if meters.isEmpty, let note {
                    Text(note).font(.system(size: 10)).foregroundStyle(.white.opacity(0.3))
                }
                ForEach(meters, id: \.self) { MeterView(meter: $0) }
                Spacer()
            }
        }
    }
}

private struct MeterView: View {
    let meter: Meter

    var body: some View {
        let p = min(max(meter.percent, 0), 100)
        let color: Color = p >= 85 ? denyRed : p >= 60 ? waitAmber : doneGreen
        HStack(spacing: 5) {
            Text(meter.label).foregroundStyle(.white.opacity(0.4))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.1))
                Capsule().fill(color).frame(width: 40 * p / 100)
            }
            .frame(width: 40, height: 4)
            Text("\(Int(p.rounded()))%").foregroundStyle(.white.opacity(0.7))
            if let r = meter.resetsAt {
                Text(untilReset(r)).foregroundStyle(.white.opacity(0.3))
            }
        }
        .font(.system(size: 10).monospacedDigit())
        .help(meter.resetsAt.map { "Resets \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "")
    }
}

/// "Working" indicator: a grid of rounded squares with a bright wave running across,
/// white over grey. Each square is a CALayer with a repeating opacity animation, offset
/// by its place on the diagonal plus a little fixed jitter, so the window server plays
/// it and the app does no work per frame.
struct Spinner: NSViewRepresentable {
    var color: Color = .white
    var size: CGFloat = 13
    var grid: Int = 5

    static let duration: CFTimeInterval = 1.5
    /// Brightness of a square over one cycle, which starts at its phase.
    static let values: [Float] = [0.16, 0.16, 1.0, 0.55, 0.16]
    static let keyTimes: [NSNumber] = [0, 0.18, 0.42, 0.62, 1]

    /// Opacity at point `t` (0...1) of one cycle — the keyframes, linearly interpolated.
    static func opacity(at t: Double) -> Double {
        let keys = keyTimes.map(\.doubleValue)
        for i in 1..<keys.count where t <= keys[i] {
            let f = (t - keys[i - 1]) / (keys[i] - keys[i - 1])
            return Double(values[i - 1]) + Double(values[i] - values[i - 1]) * f
        }
        return Double(values.last!)
    }

    /// 0...1 delay of the square at (row, col): diagonal position + fixed jitter.
    static func phase(row: Int, col: Int, grid: Int) -> Double {
        let diagonal = Double(row + col) / Double(2 * (grid - 1))
        let jitter = Double((row * 7 + col * 13) % 5) / 5 * 0.14
        return (diagonal * 0.62 + jitter).truncatingRemainder(dividingBy: 1)
    }

    func makeNSView(context: Context) -> NSView {
        let v = FlippedView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        v.wantsLayer = true
        let cell = size / CGFloat(grid)
        let dot = cell * 0.76
        for row in 0..<grid {
            for col in 0..<grid {
                let l = CALayer()
                l.frame = CGRect(x: CGFloat(col) * cell + (cell - dot) / 2,
                                 y: CGFloat(row) * cell + (cell - dot) / 2,
                                 width: dot, height: dot)
                l.cornerRadius = dot * 0.3
                l.backgroundColor = NSColor(color).cgColor
                l.opacity = Self.values[0]
                let a = CAKeyframeAnimation(keyPath: "opacity")
                a.values = Self.values
                a.keyTimes = Self.keyTimes
                a.duration = Self.duration
                a.repeatCount = .infinity
                a.isRemovedOnCompletion = false
                // Start each square part-way through the cycle: the wave is already running.
                a.timeOffset = (1 - Self.phase(row: row, col: col, grid: grid)) * Self.duration
                l.add(a, forKey: "pulse")
                v.layer?.addSublayer(l)
            }
        }
        return v
    }

    func updateNSView(_ v: NSView, context: Context) {
        let c = NSColor(color).cgColor
        v.layer?.sublayers?.forEach { $0.backgroundColor = c }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        CGSize(width: size, height: size)
    }

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }   // row 0 at the top, like the picture
    }
}

/// The loader in the UI; in image renders (which cannot draw layer animations) one
/// frame of the same wave, drawn in SwiftUI.
struct WorkingIndicator: View {
    static var staticFrame: Double?   // set by the demo renderer
    var color: Color
    var size: CGFloat
    var grid = 5

    var body: some View {
        if let t = Self.staticFrame {
            let cell = size / CGFloat(grid)
            let dot = cell * 0.76
            VStack(spacing: cell - dot) {
                ForEach(0..<grid, id: \.self) { row in
                    HStack(spacing: cell - dot) {
                        ForEach(0..<grid, id: \.self) { col in
                            let local = (t + 1 - Spinner.phase(row: row, col: col, grid: grid)).truncatingRemainder(dividingBy: 1)
                            RoundedRectangle(cornerRadius: dot * 0.3)
                                .fill(color.opacity(Spinner.opacity(at: local)))
                                .frame(width: dot, height: dot)
                        }
                    }
                }
            }
            .frame(width: size, height: size)
        } else {
            Spinner(color: color, size: size, grid: grid)
        }
    }
}

/// Flat top flush with the screen edge, rounded bottom corners — reads as the notch growing.
struct NotchShape: Shape {
    var radius: CGFloat
    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }
    func path(in r: CGRect) -> Path {
        let rad = min(radius, r.height / 2, r.width / 2)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - rad))
        p.addQuadCurve(to: CGPoint(x: r.maxX - rad, y: r.maxY), control: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + rad, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY - rad), control: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

// MARK: Parallel view

/// True in image and film renders, which cannot draw AppKit views or system controls.
var isStill: Bool { WorkingIndicator.staticFrame != nil }

/// The system's HUD material, always dark, blurring what is behind the panel.
private struct Glass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        v.appearance = NSAppearance(named: .vibrantDark)
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

private struct WidgetCard<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if isStill {
                    RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.black.opacity(0.94))
                } else {
                    // Black glass: the notch's own black, with just a hint of what is
                    // behind showing through, blurred. A lighter tint turned the widgets
                    // grey over a bright window, next to a notch that is pure black.
                    Glass().overlay(Color.black.opacity(0.86))
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5))
            .shadow(color: .black.opacity(isStill ? 0 : 0.28), radius: 14, y: 6)
    }
}

private func widgetTitle(_ text: String, tint: Color) -> some View {
    Text(text.uppercased()).font(.system(size: 10, weight: .semibold)).foregroundStyle(tint)
}

private func smallButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Label(title, systemImage: icon)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Capsule().fill(Color.white.opacity(0.1)))
    }
    .buttonStyle(.plain)
}

/// Left of the notch: the whole last answer of the session you point at, so you can
/// read the result without opening the chat.
private struct AnswerWidget: View {
    let session: AgentSession?
    @ObservedObject var ui: NotchUI
    let onOpen: (AgentSession) -> Void

    /// What is on screen. It changes only when the next answer has been read, so pointing
    /// at another row never shows an empty widget in between.
    struct Shown: Equatable {
        let session: AgentSession
        let text: String?
    }
    @State private var shown: Shown?
    @State private var height: CGFloat = 60      // of the answer as laid out; it scrolls past 430

    private var key: String { (session?.id ?? "") + "|" + (session?.preview ?? "") }

    var body: some View {
        WidgetCard {
            widgetTitle("Answer", tint: .white.opacity(0.6))
            if let shown {
                content(shown)
                    .id(shown.session.id)
                    .transition(.opacity)
            } else {
                Text("No sessions running").font(.system(size: 11)).foregroundStyle(.white.opacity(0.35))
            }
        }
        .onAppear {
            height = ui.answerHeight
            if let s = session, let cached = ui.answers[key] { shown = Shown(session: s, text: cached) }
            else if let demo = ui.demoAnswer, let s = session { shown = Shown(session: s, text: demo) }
        }
        .task(id: key) {
            guard ui.demoAnswer == nil else { return }
            guard let s = session else { shown = nil; return }
            let k = key
            let text: String?
            if let cached = ui.answers[k] {
                text = cached
            } else if let path = s.transcript {
                let format: PreviewReader.Format = s.provider == .claude ? .claude : .codex
                text = await Task.detached(priority: .userInitiated) { PreviewReader.fullAnswer(path: path, format: format) }.value
                if ui.answers.count > 40 { ui.answers.removeAll() }
                ui.answers[k] = .some(text)
            } else {
                text = nil
            }
            guard !Task.isCancelled else { return }
            let next = Shown(session: s, text: text)
            if shown == nil { shown = next }                                   // first time: no fade
            else if shown != next { withAnimation(.easeInOut(duration: 0.16)) { shown = next } }
        }
    }

    @ViewBuilder private func content(_ shown: Shown) -> some View {
        let s = shown.session
        VStack(alignment: .leading, spacing: 8) {
            Text(s.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
            if let text = shown.text {
                if ui.demoAnswer != nil {
                    MarkdownView(text)          // image renders cannot draw a scroll view
                } else {
                    ScrollView(.vertical, showsIndicators: true) {
                        MarkdownView(text)
                            .padding(.trailing, 6)
                            .background(GeometryReader { g in
                                Color.clear
                                    .onAppear { height = g.size.height; ui.answerHeight = g.size.height }
                                    .onChange(of: g.size.height) { _, h in height = h; ui.answerHeight = h }
                            })
                    }
                    .frame(height: min(max(height, 20), 430))
                }
            } else {
                Text(s.state == .working ? "Still working — nothing said yet." : "No answer to show.")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.35))
            }
            HStack(spacing: 6) {
                smallButton("Open", "arrow.up.forward") { onOpen(s) }
                smallButton("Note", "note.text") { ui.compose = Compose(session: s, todo: false) }
                if let text = shown.text {
                    smallButton("Copy", "doc.on.doc") { NoteMover.toClipboard(text); ui.say("Answer copied") }
                }
            }
        }
    }
}

/// Right of the notch: your own notes and todos, and where to move them.
private struct NotesWidget: View {
    @ObservedObject var notes: NotesStore
    @ObservedObject var ui: NotchUI
    @ObservedObject var store: SessionStore
    @FocusState private var typing: Bool
    private let cap = 9

    var body: some View {
        WidgetCard {
            HStack(spacing: 6) {
                widgetTitle(notes.open > 0 ? "Notes · \(notes.open)" : "Notes", tint: waitAmber)
                Spacer()
                smallButton("Note", "plus") { ui.compose = Compose(session: nil, todo: false) }
                smallButton("Todo", "plus") { ui.compose = Compose(session: nil, todo: true) }
            }
            if let c = ui.compose { composer(c) }
            let list = notes.ordered
            if list.isEmpty && ui.compose == nil {
                Text("Right-click a session to add a note or a todo.")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.35))
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(list.prefix(cap)) { n in row(n) }
            if list.count > cap {
                Text("+ \(list.count - cap) more").font(.system(size: 10)).foregroundStyle(.white.opacity(0.35))
            }
            if !list.isEmpty {
                Divider().overlay(Color.white.opacity(0.08))
                HStack(spacing: 6) {
                    smallButton("All to Notes", "square.and.arrow.up") {
                        let open = list.filter { !$0.done }
                        ui.say(sendToNotes(NoteMover.plain(open)) ? "Sent to Notes" : "Notes did not take it")
                        if !open.isEmpty { open.forEach { notes.markSent($0.id, to: "Notes") } }
                    }
                    smallButton("All to Claude", "bubble.left") {
                        ui.say(newChat(NoteMover.plain(list.filter { !$0.done }))
                               ? "Opened a new chat with your notes" : "Could not open Claude")
                    }
                    Spacer()
                }
            }
            if let f = ui.flash {
                Text(f).font(.system(size: 10)).foregroundStyle(doneGreen)
            }
        }
    }

    private func composer(_ c: Compose) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text((c.goal ? "Goal" : c.todo ? "Todo" : "Note") + (c.session.map { " · \($0.title)" } ?? ""))
                .font(.system(size: 10)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
            TextField(c.goal ? "What must be true when it is done" : c.todo ? "What to do" : "What to remember",
                      text: $ui.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(.white)
                .lineLimit(1...5)
                .focused($typing)
                .onSubmit {
                    let text = ui.draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    if c.goal, let s = c.session {
                        guard !text.isEmpty else { return }
                        // A running chat cannot be typed into from outside: the message goes
                        // to the clipboard, the chat opens, and the notch says to paste.
                        ui.draft = ""
                        NoteMover.toClipboard("/goal " + text)
                        store.open(s)
                        ui.showToast("Goal copied — paste into the chat with ⌘V, then Return")
                    } else {
                        notes.add(text, todo: c.todo, session: c.session)
                        ui.draft = ""
                        ui.compose = nil
                    }
                }
                .padding(7)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.1)))
            Text(c.goal ? "↩ copy and open the chat · esc cancel" : "↩ save · esc cancel").font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.3))
        }
        .onAppear { typing = true }
    }

    private func row(_ n: Note) -> some View {
        let live = store.sessions.first { $0.id == n.sessionID }
        return HStack(alignment: .top, spacing: 7) {
            Button { if n.todo { notes.toggleDone(n.id) } } label: {
                Image(systemName: n.todo ? (n.done ? "checkmark.square.fill" : "square") : "circle.fill")
                    .font(.system(size: n.todo ? 12 : 5))
                    .foregroundStyle(n.done ? doneGreen : waitAmber)
                    .frame(width: 14, height: 15)
            }
            .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 1) {
                Text(n.text)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(n.done ? 0.35 : 0.92))
                    .strikethrough(n.done)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if let title = n.sessionTitle {
                    Button { reopen(n, live) } label: {
                        Text(title + (n.sentTo.map { " · moved to \($0)" } ?? ""))
                            .font(.system(size: 10)).foregroundStyle(.white.opacity(0.4)).lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .help("Open this session")
                } else if let sent = n.sentTo {
                    Text("moved to \(sent)").font(.system(size: 10)).foregroundStyle(.white.opacity(0.4))
                }
            }
            Spacer(minLength: 4)
            HStack(spacing: 7) {
                icon("square.and.arrow.up", "Move to Notes") {
                    if sendToNotes(NoteMover.plain(n)) { notes.markSent(n.id, to: "Notes"); ui.say("Sent to Notes") }
                    else { ui.say("Notes did not take it") }
                }
                icon("bubble.left", live != nil ? "Copy and open its chat (paste with ⌘V)" : "New Claude chat with this text") {
                    toClaude(n, live)
                }
                icon("trash", "Delete") { notes.remove(n.id) }
            }
            .padding(.top, 1)
        }
        .contextMenu {
            Button("Move to Notes") { if sendToNotes(NoteMover.plain(n)) { notes.markSent(n.id, to: "Notes") } }
            if let live {
                Button("Copy and open its chat") { toClaude(n, live) }
            }
            Button("New Claude chat with this text") { toClaude(n, nil) }
            Button("Copy") { NoteMover.toClipboard(n.text); ui.say("Copied") }
            Divider()
            Button("Delete") { notes.remove(n.id) }
        }
    }

    // Both take the user to another app, so the panel closes behind them.
    private func sendToNotes(_ text: String) -> Bool {
        let ok = NoteMover.toNotes(text)
        if ok { ui.dismiss?() }
        return ok
    }

    private func newChat(_ text: String) -> Bool {
        let ok = NoteMover.toNewClaudeChat(text)
        if ok { ui.dismiss?() }
        return ok
    }

    private func icon(_ name: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.4))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    /// Into the chat the note belongs to when it is still there (clipboard + open, since a
    /// running chat cannot be typed into from outside), otherwise into a new chat.
    private func toClaude(_ n: Note, _ live: AgentSession?) {
        if let live {
            NoteMover.toClipboard(n.text)
            store.open(live)
            ui.showToast("Note copied — paste into the chat with ⌘V")
        } else if newChat(n.text) {
            ui.say("Opened a new chat with the text")
        } else {
            ui.say("Could not open Claude")
        }
        notes.markSent(n.id, to: "Claude")
    }

    private func reopen(_ n: Note, _ live: AgentSession?) {
        if let live { store.open(live) }
        else if let link = n.link, let url = URL(string: link), let app = n.appBundleID {
            Opener.open(.url(url, appBundleID: app))
        }
    }
}

/// Under the notes: your open pull requests and the ones waiting for your review.
private struct PullRequestWidget: View {
    @ObservedObject var prs: PullRequestStore
    @ObservedObject var ui: NotchUI
    private let cap = 6

    var body: some View {
        WidgetCard {
            if !prs.isOn {
                Button { prs.enabled = true } label: {
                    HStack(spacing: 6) {
                        widgetTitle("Pull requests", tint: .white.opacity(0.6))
                        Text("off · click to turn on").font(.system(size: 10)).foregroundStyle(.white.opacity(0.3))
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Asks GitHub for your open pull requests through the gh command line tool")
            } else {
                HStack {
                    widgetTitle(prs.items.isEmpty ? "Pull requests" : "Pull requests · \(prs.items.count)", tint: .white.opacity(0.6))
                    Spacer()
                }
                .contentShape(Rectangle())
                .contextMenu { Button("Turn off pull requests") { prs.enabled = false } }
                if let note = prs.note {
                    Text(note).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.35))
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(prs.items.prefix(cap)) { pr in row(pr) }
                if prs.items.count > cap {
                    Text("+ \(prs.items.count - cap) more").font(.system(size: 10)).foregroundStyle(.white.opacity(0.35))
                }
            }
        }
    }

    private func row(_ pr: PullRequest) -> some View {
        Button { PullRequestStore.open(pr); ui.dismiss?() } label: {
            HStack(alignment: .top, spacing: 8) {
                Circle().fill(color(pr)).frame(width: 6, height: 6).padding(.top, 5)
                VStack(alignment: .leading, spacing: 1) {
                    Text(pr.title)
                        .font(.system(size: 11.5, weight: pr.mine ? .regular : .semibold))
                        .foregroundStyle(.white.opacity(0.92)).lineLimit(1)
                    HStack(spacing: 4) {
                        Text("\(pr.repo.split(separator: "/").last.map(String.init) ?? pr.repo) #\(pr.number)")
                            .foregroundStyle(.white.opacity(0.38))
                        Text("·").foregroundStyle(.white.opacity(0.25))
                        Text(pr.status).foregroundStyle(color(pr).opacity(0.95))
                    }
                    .font(.system(size: 10)).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(pr.repo) #\(pr.number) — open on GitHub")
    }

    private func color(_ pr: PullRequest) -> Color {
        if !pr.mine { return waitAmber }
        if pr.isDraft { return .white.opacity(0.4) }
        switch pr.checks {
        case "FAILURE", "ERROR": return denyRed
        case "PENDING", "EXPECTED": return .white.opacity(0.6)
        default: break
        }
        switch pr.review {
        case "CHANGES_REQUESTED": return denyRed
        case "APPROVED": return doneGreen
        default: return pr.checks == "SUCCESS" ? doneGreen : .white.opacity(0.6)
        }
    }
}

private extension View {
    /// Reports where this view is drawn, so the pointer tracking knows its exact shape.
    func zone(_ name: String, _ ui: NotchUI) -> some View {
        background(GeometryReader { g in
            Color.clear
                .onAppear { ui.zones[name] = g.frame(in: .global) }
                .onChange(of: g.frame(in: .global)) { _, f in ui.zones[name] = f }
                .onDisappear { ui.zones[name] = nil }
        })
    }
}

import SwiftUI

private let doneGreen = Color(red: 0.36, green: 0.84, blue: 0.52)
private let waitAmber = Color(red: 1.0, green: 0.74, blue: 0.3)
private let denyRed = Color(red: 1.0, green: 0.42, blue: 0.4)

struct NotchView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var ui: NotchUI
    @ObservedObject var usage: UsageStore

    private let wing: CGFloat = 62
    private let expandedWidth: CGFloat = 460
    private let peekWidth: CGFloat = 380

    var body: some View {
        notch
            // The hover zone follows this measured size. (A preference key never fired
            // inside the NSHostingView here, so the size is pushed straight from the reader.)
            .background(GeometryReader { g in
                Color.clear
                    .onAppear { ui.contentSize = g.size }
                    .onChange(of: g.size) { _, size in ui.contentSize = size }
            })
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .environment(\.colorScheme, .dark)
    }

    private var width: CGFloat {
        if ui.expanded { return expandedWidth }
        if ui.peek != nil { return max(peekWidth, ui.notchSize.width + wing * 2) }
        return ui.notchSize.width + wing * 2
    }

    private var notch: some View {
        let radius: CGFloat = ui.expanded ? 20 : (ui.peek != nil ? 16 : 10)
        return VStack(spacing: 0) {
            bar
            if ui.expanded {
                panel.transition(.opacity.combined(with: .move(edge: .top)))
            } else if let peek = ui.peek {
                PeekView(peek: peek) { store.open(peek.session); ui.peek = nil }
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .frame(width: width)
        .background(NotchShape(radius: radius).fill(Color.black))
        .clipShape(NotchShape(radius: radius))
        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: ui.expanded)
        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: ui.peek)
    }

    // Beside the camera: working on the left; needs-you (amber) and finished (green) on the right.
    private var bar: some View {
        HStack(spacing: 0) {
            HStack(spacing: 5) {
                if store.working > 0 {
                    Spinner(color: .white)
                } else {
                    Circle().fill(Color.white.opacity(0.25)).frame(width: 6, height: 6)
                }
                Text("\(store.working)")
                    .foregroundStyle(store.working > 0 ? .white : .white.opacity(0.35))
            }
            .frame(minWidth: wing, alignment: .center)

            Spacer(minLength: ui.notchSize.width)

            HStack(spacing: 8) {
                if store.waiting > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "exclamationmark.circle.fill")
                        Text("\(store.waiting)")
                    }
                    .foregroundStyle(waitAmber)
                }
                HStack(spacing: 3) {
                    Image(systemName: store.finished.isEmpty ? "checkmark" : "checkmark.circle.fill")
                    Text("\(store.finished.count)")
                }
                .foregroundStyle(store.finished.isEmpty ? .white.opacity(0.35) : doneGreen)
            }
            .frame(minWidth: wing, alignment: .center)
        }
        .font(.system(size: 12, weight: .semibold).monospacedDigit())
        .padding(.horizontal, store.waiting > 0 ? 6 : 0)
        .frame(height: ui.notchSize.height)
    }

    private var panel: some View {
        let needs = store.sessions.filter { $0.state == .waiting }
        let active = store.sessions.filter { $0.state == .working }
        let done = store.sessions.filter { $0.state == .idle && store.finished.contains($0.id) }
        let idle = store.sessions.filter { $0.state == .idle && !store.finished.contains($0.id) }
        let shown = needs.count + active.count + done.count + (ui.showIdle ? idle.count : 0)

        return VStack(alignment: .leading, spacing: 10) {
            let list = VStack(alignment: .leading, spacing: 12) {
                if shown == 0 && idle.isEmpty {
                    Text("No sessions running")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.35))
                        .padding(.horizontal, 8)
                }
                StateGroup(title: "Needs you", tint: waitAmber, items: needs, store: store, ui: ui)
                StateGroup(title: "Active", tint: .white.opacity(0.6), items: active, store: store, ui: ui)
                StateGroup(title: "Finished", tint: doneGreen, items: done, store: store, ui: ui)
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
                        StateGroup(title: nil, tint: .clear, items: idle, store: store, ui: ui)
                            .padding(.top, -8)
                    }
                }
            }
            // A plain stack sizes the notch to its rows; scroll only when it would get too tall.
            if shown <= 8 {
                list
            } else {
                ScrollView(.vertical, showsIndicators: false) { list }
                    .frame(height: 440)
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

/// One state group; draws nothing when empty.
private struct StateGroup: View {
    let title: String?
    let tint: Color
    let items: [AgentSession]
    @ObservedObject var store: SessionStore
    @ObservedObject var ui: NotchUI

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
                               onOpen: { store.open(s) },
                               onDecide: { p, d in store.decide(p, d) })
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
    let onOpen: () -> Void
    let onDecide: (PendingApproval, Decision) -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 10) {
            icon.frame(width: 16, height: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(session.title)
                    .font(.system(size: 12.5, weight: finished || session.state != .idle ? .semibold : .regular))
                    .foregroundStyle(.white.opacity(session.state == .idle && !finished ? 0.7 : 1))
                    .lineLimit(1)
                subtitle
                    .font(.system(size: 10.5))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let approval {
                HStack(spacing: 6) {
                    if queued > 1 {
                        Text("1/\(queued)").font(.system(size: 10).monospacedDigit()).foregroundStyle(.white.opacity(0.4))
                    }
                    if approval.allowable {
                        pill("Allow", fill: doneGreen.opacity(0.9), text: .black) { onDecide(approval, .allow) }
                    } else {
                        // Too long to show whole, or has hidden characters: review it in Claude.
                        pill("Review", fill: waitAmber.opacity(0.9), text: .black, action: onOpen)
                    }
                    pill("Deny", fill: .white.opacity(0.12), text: denyRed) { onDecide(approval, .deny) }
                }
            } else {
                Text(label)
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(labelColor)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 9)
                .fill(Color.white.opacity(selected ? 0.14 : hover ? 0.10 : (finished || approval != nil ? 0.045 : 0)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(Color.white.opacity(selected ? 0.25 : 0), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(perform: onOpen)
        .help(approval.map { "\($0.tool)\n\n\($0.exact)" } ?? session.preview ?? "")
    }

    private var subtitle: some View {
        HStack(spacing: 4) {
            Text(session.project).foregroundStyle(.white.opacity(0.38))
            if session.helpers > 0 {
                Text("+\(session.helpers) agent\(session.helpers == 1 ? "" : "s")").foregroundStyle(.white.opacity(0.38))
            }
            if let approval {
                // The exact input, monospaced, so what you allow is what you read.
                Text("·").foregroundStyle(.white.opacity(0.25))
                Text(approval.display).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.white.opacity(0.9))
            } else if let p = session.preview {
                Text("·").foregroundStyle(.white.opacity(0.25))
                Text(p).foregroundStyle(.white.opacity(0.55))
            }
        }
    }

    private func pill(_ title: String, fill: Color, text: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(text)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Capsule().fill(fill))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var icon: some View {
        switch session.state {
        case .working: Spinner(color: .white.opacity(0.8))
        case .waiting: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(waitAmber)
        case .idle:
            if finished {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(doneGreen)
            } else {
                Circle().stroke(Color.white.opacity(0.25), lineWidth: 1.5).frame(width: 9, height: 9)
            }
        }
    }

    private var label: String {
        switch session.state {
        case .working: return "working"
        case .waiting: return session.detail ?? "needs you"
        case .idle: return finished ? "done · \(shortAge(session.changedAt))" : shortAge(session.changedAt)
        }
    }

    private var labelColor: Color {
        switch session.state {
        case .working: return .white.opacity(0.55)
        case .waiting: return waitAmber
        case .idle: return finished ? doneGreen : .white.opacity(0.3)
        }
    }
}

/// A short banner under the collapsed notch when something finishes or needs you.
private struct PeekView: View {
    let peek: Peek
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: peek.needsYou ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(peek.needsYou ? waitAmber : doneGreen)
            VStack(alignment: .leading, spacing: 1) {
                Text(peek.session.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let p = peek.session.preview {
                    Text(p)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Text(peek.needsYou ? (peek.session.detail ?? "needs you") : "done")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(peek.needsYou ? waitAmber : doneGreen)
        }
        .padding(.horizontal, 14)
        .padding(.top, 2)
        .padding(.bottom, 10)
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
    }
}

private struct UsageFooter: View {
    @ObservedObject var usage: UsageStore

    var body: some View {
        if !usage.claude.isEmpty || !usage.codex.isEmpty || usage.claudeNote != nil {
            VStack(alignment: .leading, spacing: 5) {
                Divider().overlay(Color.white.opacity(0.08))
                row("Claude", usage.claude, note: usage.claudeNote)
                row("Codex", usage.codex, note: nil)
            }
            .padding(.horizontal, 6)
        }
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

    private func untilReset(_ d: Date) -> String {
        let s = max(0, Int(d.timeIntervalSinceNow))
        if s >= 86400 { return "\(s / 86400)d" }
        if s >= 3600 { return "\(s / 3600)h" }
        return "\(max(1, s / 60))m"
    }
}

/// Spinner drawn by a CAShapeLayer whose rotation runs in the window server,
/// so it costs the app nothing per frame (a SwiftUI TimelineView redraws at 120 Hz).
struct Spinner: NSViewRepresentable {
    var color: Color

    func makeNSView(context: Context) -> NSView {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 11, height: 11))
        v.wantsLayer = true
        let arc = CAShapeLayer()
        arc.frame = v.bounds
        arc.path = CGPath(ellipseIn: v.bounds.insetBy(dx: 1, dy: 1), transform: nil)
        arc.fillColor = nil
        arc.lineWidth = 1.8
        arc.lineCap = .round
        arc.strokeEnd = 0.68
        arc.strokeColor = NSColor(color).cgColor
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = -2 * Double.pi
        spin.duration = 1
        spin.repeatCount = .infinity
        spin.isRemovedOnCompletion = false
        arc.add(spin, forKey: "spin")
        v.layer?.addSublayer(arc)
        return v
    }

    func updateNSView(_ v: NSView, context: Context) {
        (v.layer?.sublayers?.first as? CAShapeLayer)?.strokeColor = NSColor(color).cgColor
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        CGSize(width: 11, height: 11)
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

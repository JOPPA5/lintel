import AppKit
import SwiftUI

// The closed notch. The camera sits in the middle, so everything lives in the two narrow
// wings beside it: on the left what is happening (the working grid, or at rest the limit
// closest to running out), on the right how many sessions need you and have finished.
// Anything with words or buttons goes in the banner that drops below the notch.

/// How close the tightest plan limit is; it colours the ring and the glow under the notch.
enum LimitLevel {
    case fine, near, critical, out

    init(_ percent: Double?) {
        switch percent ?? 0 {
        case 100...: self = .out
        case 95...: self = .critical
        case 80...: self = .near
        default: self = .fine
        }
    }

    var color: Color {
        switch self {
        case .fine: return .white
        case .near: return waitAmber
        case .critical, .out: return denyRed
        }
    }
}

extension UsageStore {
    /// Of all the limits (Claude 5 h and week, Codex), the one closest to running out:
    /// the only one worth the wing's few points.
    var tightest: Meter? { (claude + codex).max { $0.percent < $1.percent } }
}

func untilReset(_ d: Date) -> String {
    let s = max(0, Int(d.timeIntervalSinceNow))
    if s >= 86400 { return "\(s / 86400)d" }
    if s >= 3600 { return "\(s / 3600)h" }
    return "\(max(1, s / 60))m"
}

/// Left of the camera: the grid and how many sessions work, else the tightest limit as a ring.
/// The ring is grey and silent while there is plenty left; from 80 % it takes a colour
/// and a number, and a limit that ran out shows the time until it resets instead.
struct LeftWing: View {
    let working: Int
    let allLoops: Bool
    let limit: Meter?

    var body: some View {
        let level = LimitLevel(limit?.percent)
        let shows = working > 0 && level != .out ? 0 : limit != nil ? 1 : 2
        ZStack { content(level) }
            .animation(.spring(response: 0.45, dampingFraction: 0.85), value: shows)
            .animation(.easeInOut(duration: 0.5), value: limit?.percent)
    }

    @ViewBuilder private func content(_ level: LimitLevel) -> some View {
        if working > 0 && level != .out {
            HStack(spacing: 5) {
                WorkingIndicator(color: allLoops ? loopPurple : .white, size: 13)
                Text("\(working)").foregroundStyle(allLoops ? loopPurple : .white)
                    .contentTransition(.numericText())
            }
            .fixedSize()
            .transition(Self.swap)
        } else if let limit {
            HStack(spacing: 4) {
                LimitRing(percent: limit.percent, color: level == .fine ? .white.opacity(0.5) : level.color)
                if level == .out, let reset = limit.resetsAt {
                    Text(untilReset(reset)).foregroundStyle(level.color)
                } else if level != .fine {
                    Text("\(Int(limit.percent.rounded()))%").foregroundStyle(level.color)
                }
            }
            .fixedSize()
            .transition(Self.swap)
        } else {
            Circle().fill(Color.white.opacity(0.25)).frame(width: 6, height: 6).transition(Self.swap)
        }
    }

    static let swap = AnyTransition.opacity.combined(with: .scale(scale: 0.7))
}

private struct LimitRing: View {
    let percent: Double
    let color: Color

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.16), lineWidth: 2.5)
            Circle().trim(from: 0, to: min(max(percent, 0), 100) / 100)
                .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 11, height: 11)
    }
}

/// Right of the camera: how many sessions need you (amber, pulsing), run in a loop
/// (purple) and have finished (green). With none of them, a dim zero: the wing is never blank.
struct StateCounts: View {
    let waiting: Int
    let done: Int
    let loops: Int

    var body: some View {
        HStack(spacing: 5) {
            if waiting > 0 {
                count(waiting, waitAmber) {
                    let mark = Image(systemName: "exclamationmark.circle.fill").foregroundStyle(waitAmber)
                    if isStill { mark } else { Breathing(low: 0.35, period: 1.2) { mark.font(.system(size: 10.5, weight: .semibold)) }.fixedSize() }
                }
            }
            // The wing holds two counts: loops give way while something needs you.
            if loops > 0 && waiting == 0 {
                count(loops, loopPurple) { Image(systemName: "arrow.triangle.2.circlepath") }
            }
            // The dim zero only fills an otherwise empty wing.
            if done > 0 || (waiting == 0 && loops == 0) {
                count(done, done > 0 ? doneGreen : .white.opacity(0.35)) {
                    Image(systemName: done > 0 ? "checkmark.circle.fill" : "checkmark")
                }
            }
        }
        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
        .fixedSize()
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: [waiting, done, loops])
    }

    private func count<Mark: View>(_ n: Int, _ color: Color, @ViewBuilder mark: () -> Mark) -> some View {
        HStack(spacing: 2) {
            mark()
            Text("\(n)").contentTransition(.numericText())
        }
        .foregroundStyle(color)
        .transition(LeftWing.swap)
    }
}

/// The check that draws itself in the right wing when a session finishes.
struct DrawnCheck: View {
    @State private var drawn: CGFloat = isStill ? 1 : 0

    var body: some View {
        Path { p in
            p.move(to: CGPoint(x: 3, y: 8.5))
            p.addLine(to: CGPoint(x: 6.5, y: 12))
            p.addLine(to: CGPoint(x: 13, y: 4.5))
        }
        .trim(from: 0, to: drawn)
        .stroke(doneGreen, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        .frame(width: 16, height: 16)
        .onAppear { withAnimation(.easeOut(duration: 0.45).delay(0.2)) { drawn = 1 } }
    }
}

/// A soft glow under the notch's bottom edge while something works. Its colour is the
/// limit's: silver with plenty left, amber from 80 %, red from 95 %.
struct Aura: View {
    let level: LimitLevel
    let width: CGFloat

    static let height: CGFloat = 26

    var body: some View {
        Group {
            if isStill { glow.opacity(0.8) } else { Breathing(low: 0.45, period: 3.2) { glow }.id(level) }
        }
        .frame(width: width, height: Self.height)
        .allowsHitTesting(false)
    }

    /// Its upper half hides behind the notch; only the lower half shows.
    private var glow: some View {
        Ellipse()
            .fill(level.color.opacity(level == .fine ? 0.34 : 0.5))
            .frame(width: width - 34, height: 7)
            .blur(radius: 6)
            .frame(width: width, height: Self.height)
    }
}

/// Fades its content between full and `low` opacity for ever. The content is drawn once
/// into a layer and the animation belongs to the layer, so the window server plays it and
/// the app does no work per frame (a repeating SwiftUI animation would redraw at 60 Hz).
struct Breathing<Content: View>: NSViewRepresentable {
    var low: Float
    var period: CFTimeInterval
    @ViewBuilder var content: () -> Content

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        v.wantsLayer = true
        let l = CALayer()
        l.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        l.contentsGravity = .resize
        let r = ImageRenderer(content: content())
        r.scale = NSScreen.main?.backingScaleFactor ?? 2
        l.contents = r.cgImage
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 1
        a.toValue = low
        a.duration = period / 2
        a.autoreverses = true
        a.repeatCount = .infinity
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        a.isRemovedOnCompletion = false
        l.add(a, forKey: "breath")
        v.layer?.addSublayer(l)
        l.frame = v.bounds
        return v
    }

    func updateNSView(_ v: NSView, context: Context) {}
}

/// The banner under the closed notch when something finishes or needs you. A command
/// that waits for approval is shown whole here with its answer buttons: never in the
/// bar, where the camera would cut it in two.
struct PeekBanner: View {
    let peek: Peek
    let approval: PendingApproval?
    let onOpen: () -> Void
    let onDecide: (PendingApproval, Decision) -> Void
    /// The banner appears unasked, possibly under a click already on its way. Allow takes
    /// no click until the command has been on screen long enough to be seen.
    @State private var armed = isStill

    var body: some View {
        let tint = peek.needsYou ? waitAmber : doneGreen
        HStack(spacing: 10) {
            // As wide as the grid above it, so the dot sits on the grid's centre line.
            Circle().fill(tint).frame(width: 7, height: 7).frame(width: 13)
            VStack(alignment: .leading, spacing: 3) {
                Text(peek.session.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let approval {
                    Text(approval.shown)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(approval.allowable ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let p = peek.session.preview {
                    Text(p)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if let approval {
                Button("Deny") { onDecide(approval, .deny) }.buttonStyle(Pill(primary: false))
                if approval.allowable {
                    Button("Allow") { if armed { onDecide(approval, .allow) } }.buttonStyle(Pill(primary: true))
                        .opacity(armed ? 1 : 0.4)
                        .allowsHitTesting(armed)
                } else {
                    // Too long to show whole, or has hidden characters: review it in Claude.
                    Text("review").font(.system(size: 10.5, weight: .medium)).foregroundStyle(tint)
                }
            } else {
                Text(peek.needsYou ? (peek.session.detail ?? "needs you") : "done")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(tint)
            }
        }
        .padding(.horizontal, PeekBanner.inset)
        .padding(.top, 2)
        .padding(.bottom, 14)
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .task(id: approval?.id) {
            guard !isStill else { return }
            armed = false
            try? await Task.sleep(nanoseconds: 900_000_000)
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.15)) { armed = true } }
        }
    }

    /// Side margin of the banner, and of the wings while a banner is out.
    static let inset: CGFloat = 18

    private struct Pill: ButtonStyle {
        let primary: Bool
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(primary ? Color.black : .white)
                .padding(.horizontal, 10).padding(.vertical, 3)
                .background(Capsule().fill(primary ? Color.white : Color.white.opacity(0.16)))
                .opacity(configuration.isPressed ? 0.6 : 1)
        }
    }
}

/// The notch's two sides and bottom as one open line, for the light that runs along it.
struct NotchEdge: Shape {
    var radius: CGFloat
    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }
    func path(in r: CGRect) -> Path {
        let rad = min(radius, r.height / 2, r.width / 2)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY - rad))
        p.addQuadCurve(to: CGPoint(x: r.minX + rad, y: r.maxY), control: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - rad, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY - rad), control: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        return p
    }
}

/// Turning Lintel on, a light runs once around the notch's edge, from the top left corner
/// down, along the bottom and up to the top right, lighting all of it; then the edge dims.
/// Turning off, the lit edge is taken back the same way to nothing.
struct PowerTrace: View {
    let on: Bool
    let radius: CGFloat
    static var still: CGFloat?      // image renders: this much of the edge, drawn
    static let run = 0.34           // seconds the light takes around the edge

    fileprivate struct Frame {
        var from: CGFloat = 0
        var drawn: CGFloat = 0
        var light: Double = 0
    }

    var body: some View {
        if let part = Self.still {
            EdgeLight(radius: radius, frame: Frame(drawn: part, light: 1))
        } else {
            // Every run starts from an exact value (a MoveKeyframe) and ends dark, so
            // nothing is left on the edge whichever way it was going.
            let radius = radius
            Color.clear.keyframeAnimator(initialValue: Frame(), trigger: on) { _, frame in
                EdgeLight(radius: radius, frame: frame)
            } keyframes: { _ in
                KeyframeTrack(\.drawn) {
                    MoveKeyframe(on ? 0 : 1)
                    CubicKeyframe(on ? 1 : 0, duration: Self.run)
                }
                KeyframeTrack(\.light) {
                    MoveKeyframe(1)
                    LinearKeyframe(1, duration: Self.run)
                    LinearKeyframe(0, duration: on ? 0.28 : 0.04)
                }
            }
        }
    }
}

/// A soft halo with a fine bright line at its root. Everything inside the notch's own
/// outline is masked away: the light only ever falls outward, onto the screen, and the
/// notch stays pure black.
private struct EdgeLight: View {
    let radius: CGFloat
    let frame: PowerTrace.Frame
    private let reach: CGFloat = 24     // how far outside the notch the halo may be drawn

    var body: some View {
        let line = NotchEdge(radius: radius).trim(from: frame.from, to: frame.drawn)
        ZStack {
            line.stroke(Color.white.opacity(0.6), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                .blur(radius: 5)
            // Centred on the edge, so half of its width is what shows outside.
            line.stroke(Color.white.opacity(0.9), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .blur(radius: 0.3)
        }
        .padding(reach)
        .mask(OutsideNotch(radius: radius, reach: reach).fill(style: FillStyle(eoFill: true)))
        .padding(-reach)
        .opacity(frame.light)
        .allowsHitTesting(false)
    }
}

/// Everything within `reach` of the notch except the notch itself (even-odd filled).
private struct OutsideNotch: Shape {
    var radius: CGFloat
    var reach: CGFloat
    func path(in r: CGRect) -> Path {
        var p = Path(r)
        p.addPath(NotchShape(radius: radius).path(in: r.insetBy(dx: reach, dy: reach)))
        return p
    }
}

/// The whole edge lit softly while the pointer is close to the closed notch: an answer in
/// the moment before the panel opens, where otherwise nothing would happen.
struct EdgeGlow: View {
    let radius: CGFloat
    let lit: Bool

    var body: some View {
        EdgeLight(radius: radius, frame: .init(drawn: 1, light: lit ? 0.6 : 0))
            .animation(.easeOut(duration: lit ? 0.16 : 0.3), value: lit)
    }
}

/// When a session finishes, a short stretch of light runs once around the edge and off
/// it. It waits for the banner to drop first, so it runs along a shape that has settled.
struct FinishSweep: View {
    let pulse: Int
    let radius: CGFloat
    static var still: CGFloat?      // image renders: where the head of the light is

    private static let wait = 0.5, run = 0.55, length = 0.3

    var body: some View {
        if let head = Self.still {
            EdgeLight(radius: radius, frame: .init(from: max(0, head - Self.length), drawn: head, light: 1))
        } else {
            let radius = radius
            Color.clear.keyframeAnimator(initialValue: PowerTrace.Frame(), trigger: pulse) { _, frame in
                EdgeLight(radius: radius, frame: frame)
            } keyframes: { _ in
                KeyframeTrack(\.drawn) {
                    MoveKeyframe(0)
                    LinearKeyframe(0, duration: Self.wait)
                    CubicKeyframe(1, duration: Self.run)
                }
                // The tail sets off a little after the head and arrives a little after it.
                KeyframeTrack(\.from) {
                    MoveKeyframe(0)
                    LinearKeyframe(0, duration: Self.wait + Self.run * Self.length)
                    CubicKeyframe(1, duration: Self.run)
                }
                KeyframeTrack(\.light) {
                    MoveKeyframe(1)
                    LinearKeyframe(1, duration: Self.wait + Self.run * (1 + Self.length))
                    MoveKeyframe(0)
                }
            }
        }
    }
}

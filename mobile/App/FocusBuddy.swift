import SwiftUI

/// How 团子, the cat on the timer, talks, picked in Settings.
enum BuddyTone: String, CaseIterable, Identifiable {
    case gentle, tease, quiet
    var id: String { rawValue }
    static let key = "parcel.buddy.tone"

    var label: String {
        switch self {
        case .gentle: "温柔"
        case .tease: "激将"
        case .quiet: "安静（不说话）"
        }
    }

    func line(elapsed: TimeInterval, left: TimeInterval) -> String? {
        let pick: [String]
        switch self {
        case .quiet: return nil
        case .gentle:
            if elapsed < 90 { pick = ["你已经开始了，这是最难的一步", "深呼吸，慢慢来", "先做五分钟就好"] }
            else if left < 300 { pick = ["最后几分钟啦，我陪你", "快到了，慢慢收个尾"] }
            else { pick = ["深呼吸，慢慢来，不要怕", "做得烂也比不做强", "我在这陪你", "喝口水吧", "卡住了就先写下一句", "一点一点来"] }
        case .tease:
            if elapsed < 90 { pick = ["前五分钟都坐不住吗？", "开始了？我看你能撑多久", "别想了，先写一行"] }
            else if left < 300 { pick = ["就剩几分钟了，别在这时候放弃", "我赌你能撑到最后"] }
            else { pick = ["手机放下，我看见了", "做出垃圾也比空着强", "就这？再坚持一下", "发呆被我抓到了", "写一句会死吗？"] }
        }
        return pick.randomElement()
    }
}

/// 团子, a round black cat with a white headset, living along the bottom of the focus screen.
/// It breathes, blinks, glances about, hops now and then with a springy squash and stretch, and now
/// and then says something. Tap it to squish it; tap beside it and it hops over.
/// Shape and motion follow the 黑猫团子 prototype (q.html).
struct FocusBuddy: View {
    let session: FocusSession
    /// Something it can stand on, in global coordinates: the note bar while it is open.
    var perch: CGRect? = nil
    /// A tap beside it while it is up on the perch (puts the note bar away).
    var onBlank: (() -> Void)? = nil
    /// Snow is falling: it piles up a little along the bottom and on its head.
    var snowy = false
    @AppStorage(BuddyTone.key) private var tone = BuddyTone.gentle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sim = CatSim()
    @State private var pokes = 0
    @State private var saying: String?
    @State private var bubbleX: CGFloat = 0

    /// Its floor is the bottom edge of the screen, or the snow lying there.
    static let groundInset: CGFloat = 8

    /// The snow gets deeper as the session goes on.
    private func snowDepth(at date: Date) -> CGFloat {
        guard snowy else { return 0 }
        return 12 + 14 * CGFloat(min(1, session.elapsed(at: date) / max(1, Double(session.total))))
    }
    private static let tapStrip: CGFloat = 70
    private static let space = "buddy"

    var body: some View {
        GeometryReader { geometry in
            let frame = geometry.frame(in: .global)
            let local = perch.map { $0.offsetBy(dx: -frame.minX, dy: -frame.minY) }
            let ground = geometry.size.height - Self.groundInset - snowDepth(at: .now)
            let up = local.map { $0.minY < ground - 4 } ?? false
            let surface = up ? local!.minY : ground
            ZStack(alignment: .topLeading) {
                TimelineView(.animation(minimumInterval: 1 / 60, paused: reduceMotion)) { context in
                    Canvas { canvas, size in
                        let floor = size.height - Self.groundInset - snowDepth(at: context.date)
                        sim.step(to: context.date, size: size, ground: floor, perch: local, still: reduceMotion, snowy: snowy)
                        sim.draw(in: &canvas)
                    }
                }
                .allowsHitTesting(false)
                // Only a strip just above where it stands takes taps, so it never covers the buttons.
                Color.clear
                    .frame(width: geometry.size.width, height: Self.tapStrip)
                    .contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .named(Self.space)) { point in
                        switch sim.tap(at: point, blankTaps: up && onBlank != nil) {
                        case .poke: pokes += 1; say(force: true)
                        case .blank: onBlank?()
                        case .hop: break
                        }
                    }
                    .position(x: geometry.size.width / 2, y: surface + 10 - Self.tapStrip / 2)
                    .accessibilityElement()
                    .accessibilityLabel("团子")
                    .accessibilityHint("点一下，它会说句话")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { pokes += 1; sim.poke(); say(force: true) }
                if let saying {
                    Text(saying)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Orbital.ink)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Color.white.opacity(0.88), in: RoundedRectangle(cornerRadius: 14))
                        .fixedSize()
                        // Beside its head, on whichever side has room, clear of the buttons above.
                        .frame(width: 1, alignment: bubbleX < geometry.size.width / 2 ? .leading : .trailing)
                        .position(x: bubbleX + (bubbleX < geometry.size.width / 2 ? 44 : -44), y: surface - 30)
                        .transition(.scale(scale: 0.6, anchor: bubbleX < geometry.size.width / 2 ? .leading : .trailing).combined(with: .opacity))
                        .allowsHitTesting(false)
                }
            }
            // Its words stay where they were said; when it changes level, they go.
            .onChange(of: up) { withAnimation(.easeOut(duration: 0.2)) { saying = nil } }
        }
        .coordinateSpace(.named(Self.space))
        .sensoryFeedback(.impact(weight: .light), trigger: pokes)
        .task(id: session.id) { await chat() }
    }

    private func say(force: Bool = false) {
        let elapsed = session.elapsed(at: .now)
        let left = Double(session.total) - elapsed
        guard let line = tone.line(elapsed: elapsed, left: left) ?? (force ? "喵" : nil) else { return }
        bubbleX = sim.x
        sim.hold(for: 5)
        withAnimation(.spring(duration: 0.35)) { saying = line }
        let shown = line
        Task {
            try? await Task.sleep(for: .seconds(5))
            if saying == shown { withAnimation(.easeOut(duration: 0.3)) { saying = nil } }
        }
    }

    /// First words shortly after the start, then every few minutes.
    private func chat() async {
        try? await Task.sleep(for: .seconds(8))
        while !Task.isCancelled {
            say()
            try? await Task.sleep(for: .seconds(Double.random(in: 180...300)))
        }
    }
}

/// The cat's body, face and motion. Drawn in the prototype's 120×108 box, scaled down; physics in points.
final class CatSim {
    // Size: the prototype's cat is 120 wide; this one is `k` of that.
    private let k: CGFloat = 0.56
    private var halfWidth: CGFloat { 54 * k }
    private var bodyHeight: CGFloat { 104 * k }

    private(set) var x: CGFloat = -1
    private var feet: CGFloat = -1      // where its feet are, in the view's own coordinates (down is +)
    private var vx: CGFloat = 0, vy: CGFloat = 0
    private var onGround = true         // standing on something: the ground, or the perch when `perched`
    private var perched = false
    private var size = CGSize(width: 300, height: 600)
    private var ground: CGFloat = 0
    private var perch: CGRect?
    enum Tap { case poke, hop, blank }

    /// Snow on its head, 0–1. It settles while it sits still; a hop shakes some off, a poke all of it.
    private var cap: CGFloat = 0
    private var snowy = false
    private struct Fleck { var x, y, vx, vy, size: CGFloat; var life: Double }
    private var flecks: [Fleck] = []

    private func scatter(_ count: Int, x: ClosedRange<CGFloat>, y: CGFloat, up: ClosedRange<CGFloat>) {
        guard snowy else { return }
        for _ in 0..<count {
            let at = CGFloat.random(in: x)
            flecks.append(Fleck(x: at, y: y, vx: (at - self.x) * .random(in: 1.5...4), vy: -.random(in: up),
                                size: .random(in: 2...4.5), life: .random(in: 0.5...0.9)))
        }
    }

    private func shake(keep: CGFloat) {
        let lost = cap * (1 - keep)
        if lost > 0.05 {
            scatter(4 + Int(lost * 16), x: (x - halfWidth * 0.7)...(x + halfWidth * 0.7), y: feet - bodyHeight * 0.9, up: 60...190)
        }
        cap *= keep
    }

    private var scaleX: CGFloat = 1, scaleY: CGFloat = 1
    private var vScaleX: CGFloat = 0, vScaleY: CGFloat = 0
    private var targetScaleX: CGFloat = 1, targetScaleY: CGFloat = 1
    private var skew: CGFloat = 0

    private var lookX: CGFloat = 0.25, lookY: CGFloat = 0
    private var targetLookX: CGFloat = 0.25, targetLookY: CGFloat = 0
    private var curiousLook: Double = 1.5

    enum Face { case normal, happy, wink, oof, surprised, sleepy }
    private var face = Face.normal
    private var faceTimer: Double = 0
    private var blinkTimer: Double = 2.8, blinkPhase: Double = 0, doubleBlink = false
    private var idle: Double = 0
    private var breath: Double = 0

    private var anticipating: Double = 0
    private var pending: (vx: CGFloat, vy: CGFloat, double: Bool)?
    private var doubleHop = false
    private var wander: Double = 3
    private var heldUntil = Date.distantPast
    private var last: Date?

    // The prototype's feel: Q弹度 78%, 软硬度 42%.
    private let jelly: CGFloat = 0.78
    private let stiffness: CGFloat = 150 + 0.42 * 260
    private let damping: CGFloat = 6.2 + 0.42 * 18
    private var gravity: CGFloat { 2150 * k }

    func hold(for seconds: Double) { heldUntil = .now.addingTimeInterval(seconds) }

    // MARK: Moves

    private func setFace(_ new: Face, for seconds: Double = 0) { face = new; faceTimer = seconds }

    private func squish(_ delta: CGFloat, kick: CGFloat = 0) {
        let j = 0.65 + jelly * 0.55
        scaleY = max(0.45, min(1.6, scaleY + delta * j))
        scaleX = max(0.55, min(1.65, 2 - scaleY))
        vScaleY += kick * j
        vScaleX -= kick * j
    }

    private func jump(vx: CGFloat, vy: CGFloat, wait: Double = 0.14, double: Bool = false) {
        anticipating = wait
        pending = (vx * k, vy * k, double)
        idle = 0
        if abs(vx) > 25 { targetLookX = max(-1, min(1, vx / 220)) }
        let squash = (0.22 + min(1, abs(vy) / 950) * 0.2) * (0.7 + jelly * 0.45)
        targetScaleY = 1 - squash
        targetScaleX = 1 + squash * 1.15
    }

    private func leap(_ j: (vx: CGFloat, vy: CGFloat, double: Bool)) {
        anticipating = 0
        shake(keep: 0.7)
        onGround = false
        perched = false
        vx = j.vx; vy = j.vy; doubleHop = j.double
        targetScaleX = 1; targetScaleY = 1
        let stretch = min(0.42, abs(j.vy / k) / 1400 * (0.7 + jelly * 0.5))
        scaleY = 1 + stretch
        scaleX = 1 - stretch * 0.72
        vScaleY = 2.8 * jelly
        vScaleX = -2.2 * jelly
    }

    private func hop() {
        guard onGround, anticipating <= 0 else { return }
        var dir: CGFloat = Bool.random() ? -1 : 1
        let (lo, hi) = bounds
        if x < lo + (hi - lo) * 0.22 { dir = 1 }
        if x > lo + (hi - lo) * 0.78 { dir = -1 }
        let roll = Double.random(in: 0..<1)
        if roll < 0.55 {
            jump(vx: dir * .random(in: 95...210), vy: -.random(in: 460...580), wait: 0.13)
        } else if roll < 0.85 {
            setFace(.happy, for: 0.9)
            jump(vx: dir * .random(in: 185...330), vy: -.random(in: 640...770), wait: 0.16)
        } else {
            jump(vx: dir * .random(in: 135...230), vy: -.random(in: 500...585), wait: 0.12, double: true)
        }
        wander = .random(in: 4...9)
    }

    /// Where it may walk: the screen, or the perch it stands on.
    private var bounds: (CGFloat, CGFloat) {
        if perched, let perch { return (perch.minX + halfWidth + 4, perch.maxX - halfWidth - 4) }
        return screen
    }

    /// Kept off the sides, where the screen's round corners would cut its feet.
    private var screen: (CGFloat, CGFloat) { (halfWidth + 18, size.width - halfWidth - 18) }

    /// The perch, if it is up above the ground and wide enough to stand on where it is.
    private var usablePerch: CGRect? {
        guard let perch, perch.minY < ground - 4 else { return nil }
        return perch
    }

    /// A jump that lands on a spot higher up (or lower down), arcing a little above it.
    private func jump(to target: CGPoint) {
        let rise = max(0, feet - target.y) + 30
        let up = sqrt(2 * gravity * rise)
        let down = sqrt(2 * 30 / gravity) + max(0, target.y - feet) / up
        let time = up / gravity + down
        anticipating = 0.16
        pending = ((target.x - x) / time, -up, false)
        idle = 0
        targetLookX = target.x >= x ? 0.8 : -0.8
        targetLookY = -0.6
        targetScaleY = 0.66; targetScaleX = 1.38
    }

    /// Poked: a squish, a happy face and a little pop up.
    func poke() {
        anticipating = 0
        pending = nil
        idle = 0
        shake(keep: 0)
        setFace(Bool.random() || Bool.random() ? .happy : .wink, for: 1.35)
        squish(-0.34, kick: -4.5)
        if onGround {
            leap((0, -560 * k, false))   // straight up, so its words stay beside it
        } else {
            vy = min(vy, -420 * k)
        }
        wander = 4
    }

    /// A tap on the cat pokes it; a tap beside it sends it hopping there, or is passed on when `blankTaps`.
    func tap(at point: CGPoint, blankTaps: Bool) -> Tap {
        let top = feet - bodyHeight * scaleY
        if abs(point.x - x) < halfWidth + 10, point.y > top - 10, point.y < feet + 10 {
            poke()
            return .poke
        }
        if blankTaps { return .blank }
        guard onGround, anticipating <= 0 else { return .hop }
        let (lo, hi) = bounds
        let target = max(lo, min(hi, point.x))
        let dx = (target - x) / k
        let vyUp = -(520 + min(350, abs(dx) * 0.72))
        let flight = -2 * vyUp / 2150
        jump(vx: dx / max(0.35, flight), vy: vyUp)
        targetLookX = dx >= 0 ? min(1, abs(dx) / 120) : -min(1, abs(dx) / 120)
        wander = 5
        return .hop
    }

    private func land(at surface: CGFloat, perch: Bool) {
        let impact = vy / k
        feet = surface
        // A puff of snow from under its feet.
        if !perch, impact > 200 {
            scatter(min(14, Int(impact / 60)), x: (x - halfWidth * 0.8)...(x + halfWidth * 0.8), y: surface, up: 40...120)
        }
        if impact > 680 {
            vy = -vy * (0.22 + jelly * 0.25)
            vx *= 0.72
            squish(-min(0.45, impact / 1500 * (0.7 + jelly * 0.5)), kick: -5.5 * jelly)
            setFace(.oof, for: 0.5)
        } else {
            vy = 0; vx *= 0.25
            onGround = true
            perched = perch
            targetScaleX = 1; targetScaleY = 1
            let squash = min(0.42, impact / 1200 * (0.65 + jelly * 0.55))
            if squash > 0.05 { squish(-squash, kick: -4.8 * jelly) }
            if doubleHop {
                doubleHop = false
                jump(vx: (vx >= 0 ? 1 : -1) * .random(in: 110...200), vy: -460, wait: 0.08)
            }
        }
    }

    // MARK: Time

    func step(to now: Date, size: CGSize, ground: CGFloat, perch: CGRect?, still: Bool, snowy: Bool = false) {
        self.size = size
        self.snowy = snowy
        self.ground = ground
        self.perch = perch
        if x < 0 { x = size.width * 0.3; feet = ground }
        let dt = CGFloat(min(0.032, max(0, now.timeIntervalSince(last ?? now))))
        last = now
        if still { feet = ground; return }

        cap = snowy ? min(1, cap + dt / 28) : 0
        for i in flecks.indices {
            flecks[i].vy += 420 * dt
            flecks[i].x += flecks[i].vx * dt
            flecks[i].y += flecks[i].vy * dt
            flecks[i].life -= Double(dt)
        }
        flecks.removeAll { $0.life <= 0 || $0.y > ground + 6 }
        // On the floor it goes up with the snow.
        if onGround, !perched { feet = ground }

        if anticipating > 0 {
            anticipating -= Double(dt)
            if anticipating <= 0, let j = pending { pending = nil; leap(j) }
        }

        if onGround {
            if perched {
                if let p = usablePerch, x > p.minX, x < p.maxX {
                    feet = p.minY                       // rides along as the bar moves
                } else if perch != nil, perch!.minY >= ground - 4 {
                    perched = false; feet = ground      // carried back down to the floor
                } else {
                    perched = false                     // the bar went away: hop off
                    if anticipating <= 0 { leap((x < size.width / 2 ? 40 : -40, -300 * k, false)) }
                    setFace(.surprised, for: 0.8)
                }
            } else if let p = usablePerch, x > p.minX + 10, x < p.maxX - 10, anticipating <= 0 {
                if p.maxY > ground {
                    // Coming up from below, right under it: lifted up with a squish.
                    perched = true; feet = p.minY
                    squish(-0.3, kick: -4); setFace(.surprised, for: 0.7)
                    idle = 0
                } else {
                    // Already up there: jump onto it.
                    let spot = max(p.minX + halfWidth + 12, min(p.maxX - halfWidth - 12, x))
                    jump(to: CGPoint(x: spot, y: p.minY))
                    setFace(.happy, for: 1.2)
                }
            }
        }

        if !onGround {
            let before = feet
            vy += gravity * dt
            x += vx * dt
            feet += vy * dt
            let air = min(0.22, abs(vy / k) * 0.00022 * jelly)
            targetScaleY = 1 + air
            targetScaleX = 1 - air * 0.7
            let targetSkew = max(-16, min(16, -vx / k * 0.018))
            skew += (targetSkew - skew) * min(1, dt * 12)
            if x < screen.0 || x > screen.1 {
                x = max(screen.0, min(screen.1, x))
                vx = (x == screen.0 ? 1 : -1) * abs(vx) * (0.45 + jelly * 0.3)
                squish(0.22, kick: 3.2)
                setFace(.oof, for: 0.55)
            }
            if feet - bodyHeight < 12 { feet = bodyHeight + 12; vy = abs(vy) * 0.4; squish(-0.22, kick: -2.5) }
            // The perch only catches it from above.
            if vy > 0, let p = usablePerch, x > p.minX, x < p.maxX, before <= p.minY + 2, feet >= p.minY {
                land(at: p.minY, perch: true)
            } else if feet >= ground {
                land(at: ground, perch: false)
            }
        } else {
            vx *= pow(0.001, dt)
            if abs(vx) < 2 { vx = 0 }
            let (lo, hi) = bounds
            x = max(lo, min(hi, x + vx * dt))
            skew += (0 - skew) * min(1, dt * 14)
            if anticipating <= 0 {
                breath += Double(dt) * 2.5
                let b = CGFloat(sin(breath)) * 0.024
                targetScaleY = 1 + b
                targetScaleX = 1 - b * 0.8
                idle += Double(dt)
                if idle > 9, face == .normal, faceTimer <= 0 { setFace(.sleepy, for: 4.5) }
                wander -= Double(dt)
                if wander <= 0, now >= heldUntil { hop() }
            }
        }

        // Where it looks.
        if !onGround && abs(vx) > 20 {
            targetLookX = max(-1, min(1, vx / k / 200))
            targetLookY = max(-0.8, min(0.8, vy / k / 700))
        } else {
            curiousLook -= Double(dt)
            if curiousLook <= 0 {
                targetLookX = .random(in: -0.85...0.85)
                targetLookY = .random(in: -0.2...0.2)
                curiousLook = .random(in: 2.2...4.7)
            }
        }
        let l = min(1, dt * 8.5)
        lookX += (targetLookX - lookX) * l
        lookY += (targetLookY - lookY) * l

        if faceTimer > 0 {
            faceTimer -= Double(dt)
            if faceTimer <= 0 { face = .normal }
        }
        if blinkPhase > 0 {
            blinkPhase += Double(dt) * 11.5
            if blinkPhase >= .pi {
                blinkPhase = 0
                if doubleBlink { doubleBlink = false; blinkTimer = 0.09 } else { blinkTimer = .random(in: 2.5...5.1) }
            }
        } else {
            blinkTimer -= Double(dt)
            if blinkTimer <= 0 { blinkPhase = 0.01; doubleBlink = Double.random(in: 0..<1) < 0.24 }
        }

        // The springs.
        vScaleY += ((targetScaleY - scaleY) * stiffness - vScaleY * damping) * dt
        scaleY += vScaleY * dt
        vScaleX += ((targetScaleX - scaleX) * stiffness - vScaleX * damping) * dt
        scaleX += vScaleX * dt
        scaleX = max(0.45, min(1.75, scaleX))
        scaleY = max(0.42, min(1.75, scaleY))
    }

    // MARK: Drawing

    static let body: Path = {
        var p = Path()
        p.move(to: CGPoint(x: 60, y: 22))
        p.addCurve(to: CGPoint(x: 84, y: 11), control1: CGPoint(x: 67, y: 22), control2: CGPoint(x: 74, y: 10))
        p.addCurve(to: CGPoint(x: 102, y: 36), control1: CGPoint(x: 94, y: 12), control2: CGPoint(x: 99, y: 24))
        p.addCurve(to: CGPoint(x: 112, y: 76), control1: CGPoint(x: 109, y: 47), control2: CGPoint(x: 114, y: 61))
        p.addCurve(to: CGPoint(x: 75, y: 103), control1: CGPoint(x: 110, y: 92), control2: CGPoint(x: 96, y: 102))
        p.addCurve(to: CGPoint(x: 45, y: 103), control1: CGPoint(x: 66, y: 103.5), control2: CGPoint(x: 54, y: 103.5))
        p.addCurve(to: CGPoint(x: 8, y: 76), control1: CGPoint(x: 24, y: 102), control2: CGPoint(x: 10, y: 92))
        p.addCurve(to: CGPoint(x: 18, y: 36), control1: CGPoint(x: 6, y: 61), control2: CGPoint(x: 11, y: 47))
        p.addCurve(to: CGPoint(x: 36, y: 11), control1: CGPoint(x: 21, y: 24), control2: CGPoint(x: 26, y: 12))
        p.addCurve(to: CGPoint(x: 60, y: 22), control1: CGPoint(x: 46, y: 10), control2: CGPoint(x: 53, y: 22))
        p.closeSubpath()
        return p
    }()

    static let ink = Color(red: 0.078, green: 0.078, blue: 0.086)

    private static func eye(_ face: Face, left: Bool) -> (Path, CGFloat) {
        var p = Path()
        func line(_ a: CGPoint, _ b: CGPoint) { p.move(to: a); p.addLine(to: b) }
        func arc(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint) { p.move(to: a); p.addQuadCurve(to: b, control: c) }
        switch face {
        case .normal:
            line(CGPoint(x: 0, y: -9.5), CGPoint(x: 0, y: 9.5)); return (p, 6.4)
        case .happy:
            arc(CGPoint(x: -6.5, y: 2), CGPoint(x: 0, y: -6.5), CGPoint(x: 6.5, y: 2)); return (p, 4.8)
        case .oof:
            let s: CGFloat = left ? 1 : -1
            p.move(to: CGPoint(x: -5.5 * s, y: -5.5))
            p.addLine(to: CGPoint(x: 4.5 * s, y: 0))
            p.addLine(to: CGPoint(x: -5.5 * s, y: 5.5))
            return (p, 4.6)
        case .surprised:
            line(CGPoint(x: 0, y: -11.5), CGPoint(x: 0, y: 11.5)); return (p, 7.6)
        case .sleepy:
            line(CGPoint(x: -5.8, y: 1.5), CGPoint(x: 5.8, y: 1.5)); return (p, 5)
        case .wink:
            if left { line(CGPoint(x: 0, y: -9.5), CGPoint(x: 0, y: 9.5)); return (p, 6.4) }
            arc(CGPoint(x: -6, y: 1.5), CGPoint(x: 0, y: -6), CGPoint(x: 6, y: 1.5)); return (p, 4.8)
        }
    }

    func draw(in canvas: inout GraphicsContext) {
        guard x >= 0 else { return }

        // Shadow on the floor, smaller and fainter the higher it is.
        var under = ground
        if let p = usablePerch, x > p.minX, x < p.maxX, feet <= p.minY + 1 { under = p.minY }
        let lift = max(0, under - feet)
        let shadowScale = max(0.32, 1 - lift / (520 * k)) * (0.65 + scaleX * 0.35)
        let sw = 100 * k * shadowScale, sh = 16 * k * shadowScale * 0.85
        canvas.fill(Path(ellipseIn: CGRect(x: x - sw / 2, y: under - sh / 2, width: sw, height: sh)),
                    with: .color(.black.opacity(0.16 * max(0.08, 1 - lift / (450 * k)))))

        var c = canvas
        c.translateBy(x: x, y: feet)
        c.concatenate(CGAffineTransform(a: 1, b: 0, c: tan(skew * .pi / 180), d: 1, tx: 0, ty: 0))
        c.scaleBy(x: scaleX * k, y: scaleY * k)
        c.translateBy(x: -60, y: -104)

        var blink: CGFloat = 1
        if blinkPhase > 0 { blink = max(0.08, 1 - CGFloat(sin(blinkPhase))) }
        if cap > 0.02 {
            // A white rim standing up over its ears and head...
            var rim = c
            rim.translateBy(x: 0, y: -4.5 * cap)
            rim.clip(to: Path(CGRect(x: 0, y: -10, width: 120, height: 48)))
            rim.fill(Self.body, with: .color(.white))
        }
        Self.figure(&c, lookX: lookX, lookY: lookY, blink: blink, face: face)
        if cap > 0.02 {
            // ... and a soft scalloped edge lying on its brow.
            var brow = c
            // A hair higher than the body, so no dark line shows between rim and brow.
            brow.clip(to: Self.body.applying(CGAffineTransform(translationX: 0, y: -1.5)))
            var snow = Path()
            snow.move(to: CGPoint(x: 0, y: -10))
            snow.addLine(to: CGPoint(x: 120, y: -10))
            let low = 10 + 17 * cap
            snow.addLine(to: CGPoint(x: 120, y: low))
            for i in 0..<6 {
                let from = 120 - CGFloat(i) * 20
                snow.addQuadCurve(to: CGPoint(x: from - 20, y: low), control: CGPoint(x: from - 10, y: low + (i % 2 == 0 ? 7 : 11) * cap))
            }
            snow.closeSubpath()
            brow.fill(snow, with: .color(.white))
        }

        if snowy { drawGround(in: canvas) }
        for fleck in flecks {
            var f = canvas
            f.opacity = min(1, fleck.life / 0.3)
            f.fill(Path(ellipseIn: CGRect(x: fleck.x, y: fleck.y, width: fleck.size, height: fleck.size)), with: .color(.white))
        }
    }

    /// The snow along the bottom edge, in front of its feet so they sink in a little.
    private func drawGround(in canvas: GraphicsContext) {
        func drift(_ lift: CGFloat, _ phase: CGFloat) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: 0, y: size.height))
            for x in stride(from: 0, through: size.width + 6, by: 6) {
                p.addLine(to: CGPoint(x: x, y: ground - lift + 2.2 * sin(x / 47 + phase) + 1.2 * sin(x / 19 + phase * 2)))
            }
            p.addLine(to: CGPoint(x: size.width + 6, y: size.height))
            p.closeSubpath()
            return p
        }
        canvas.fill(drift(2, 0.6), with: .color(.white.opacity(0.55)))
        canvas.fill(drift(-3, 2.4), with: .color(.white.opacity(0.95)))
    }

    /// The cat itself, in the prototype's 120×108 box: body, eyes and headset.
    /// Head turn, as in the prototype: eyes slide and the headset swings round, always drawn in front.
    static func figure(_ c: inout GraphicsContext, lookX: CGFloat, lookY: CGFloat, blink: CGFloat, face: Face) {
        let white = GraphicsContext.Shading.color(.white)
        let t = (lookX + 1) / 2
        let earX = 10.2 + t * 14.8
        let earY = 46.5 + lookY * 3.5 - abs(lookX) * 1.2
        let earRx = 4.2 + t * 3, earRy = 10.6 + t * 1.2
        let earRot = (18 - t * 10) * .pi / 180

        c.fill(body, with: .color(ink))

        let center = 62 + lookX * 14.5
        let half = 15.5 * (1 - abs(lookX) * 0.14)
        let eyeY = 58.5 + lookY * 6.5
        let blinksBoth = face == .normal || face == .surprised || face == .sleepy
        for left in [true, false] {
            var e = c
            e.translateBy(x: left ? center - half : center + half, y: eyeY)
            let sx = 1 - max(0, left ? -lookX : lookX) * 0.18
            let sy = (blinksBoth || (left && face == .wink)) ? blink : 1
            e.scaleBy(x: sx, y: sy)
            let (shape, width) = eye(face, left: left)
            e.stroke(shape, with: white, style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        }

        var ear = c
        ear.translateBy(x: earX, y: earY)
        ear.rotate(by: .radians(earRot))
        ear.fill(Path(ellipseIn: CGRect(x: -earRx, y: -earRy, width: earRx * 2, height: earRy * 2)), with: white)
        let startX = earX + (t > 0.3 ? 0.5 : 1.4), startY = earY + earRy * 0.72
        let micX = 24 + t * 36, micY = 82.5 + lookY * 3.2 + (1 - t) * 1.5
        var boom = Path()
        boom.move(to: CGPoint(x: startX, y: startY))
        boom.addQuadCurve(to: CGPoint(x: micX, y: micY), control: CGPoint(x: startX - 1.5 + t * 4.5, y: micY - 1.5))
        c.stroke(boom, with: white, style: StrokeStyle(lineWidth: 2.6 + t * 0.8, lineCap: .round))
        var mic = c
        let micScale = 0.72 + t * 0.34
        mic.translateBy(x: micX + 2.5 * micScale, y: micY + 0.4)
        mic.rotate(by: .degrees(Double(12 - t * 8)))
        mic.scaleBy(x: micScale, y: 1)
        mic.fill(Path(roundedRect: CGRect(x: -6.5, y: -3.4, width: 13, height: 6.8), cornerRadius: 3.4), with: white)
    }
}

/// 团子 as a round avatar, for the assistant's messages.
struct CatAvatar: View {
    var size: CGFloat = 36
    var face: CatSim.Face = .normal

    var body: some View {
        Canvas { canvas, area in
            var c = canvas
            let scale = area.width * 0.74 / 120
            c.translateBy(x: area.width / 2, y: area.height * 0.84)
            c.scaleBy(x: scale, y: scale)
            c.translateBy(x: -60, y: -104)
            CatSim.figure(&c, lookX: 0.25, lookY: 0, blink: 1, face: face)
        }
        .frame(width: size, height: size)
        .background(Orbital.mint, in: Circle())
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

/// Snow in winter (December to February) over the focus colour: slow, sparse and in the background.
struct SeasonalSky: View {
    static let key = "parcel.focus.season"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let flakes: [Flake] = (0..<110).map { Flake(seed: $0) }

    static var winter: Bool { [12, 1, 2].contains(Calendar.current.component(.month, from: .now)) }

    var body: some View {
        if Self.winter, !reduceMotion {
            TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                Canvas { canvas, size in
                    let t = context.date.timeIntervalSinceReferenceDate
                    for flake in flakes {
                        let fall = (t * flake.speed + flake.offset).truncatingRemainder(dividingBy: Double(size.height) + 40)
                        let y = fall - 20
                        let x = flake.x * Double(size.width) + sin(t * flake.sway + flake.offset) * 14
                        canvas.opacity = flake.alpha
                        canvas.fill(Path(ellipseIn: CGRect(x: x, y: y, width: flake.size, height: flake.size)), with: .color(.white))
                    }
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private struct Flake {
        let x, speed, offset, sway, size, alpha: Double
        init(seed: Int) {
            var g = SplitMix(seed: UInt64(seed) &* 2654435761 &+ 1)
            x = g.next()
            speed = 18 + g.next() * 26
            offset = g.next() * 2000
            sway = 0.3 + g.next() * 0.6
            size = 2.5 + g.next() * 4
            alpha = 0.45 + g.next() * 0.45
        }
    }

    private struct SplitMix {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> Double {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            z ^= z >> 31
            return Double(z >> 11) / Double(1 << 53)
        }
    }
}

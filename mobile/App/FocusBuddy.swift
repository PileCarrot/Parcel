import SwiftUI

/// How the bird on the timer talks, picked in Settings.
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

/// A small bird that walks along the bottom of the focus screen, now and then saying something.
/// Tapping it makes it hop and talk. The drawing is a stand-in until there is real art.
struct FocusBuddy: View {
    let session: FocusSession
    @AppStorage(BuddyTone.key) private var tone = BuddyTone.gentle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var x: CGFloat = 0.25
    @State private var facingRight = true
    @State private var hops = 0
    @State private var saying: String?

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width - 60
            VStack(spacing: 4) {
                if let saying {
                    Text(saying)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Orbital.ink)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Color.white.opacity(0.85), in: RoundedRectangle(cornerRadius: 14))
                        .fixedSize()
                        .transition(.scale(scale: 0.6, anchor: .bottom).combined(with: .opacity))
                }
                Image(systemName: "bird.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(Orbital.deep)
                    .scaleEffect(x: facingRight ? -1 : 1, y: 1)
                    .symbolEffect(.bounce, value: hops)
                    .frame(width: 60, height: 40)
                    .contentShape(Rectangle())
                    .onTapGesture { hops += 1; say(force: true) }
                    .accessibilityLabel("小鸟")
                    .accessibilityHint("点一下，它会说句话")
            }
            .frame(width: 60)
            .position(x: 30 + width * x, y: geometry.size.height - 30)
        }
        .frame(height: 110)
        .sensoryFeedback(.impact(weight: .light), trigger: hops)
        .task(id: session.id) { await live() }
    }

    private func say(force: Bool = false) {
        let elapsed = session.elapsed(at: .now)
        let left = Double(session.total) - elapsed
        guard let line = tone.line(elapsed: elapsed, left: left) ?? (force ? "啾" : nil) else { return }
        withAnimation(.spring(duration: 0.35)) { saying = line }
        let shown = line
        Task {
            try? await Task.sleep(for: .seconds(5))
            if saying == shown { withAnimation(.easeOut(duration: 0.3)) { saying = nil } }
        }
    }

    /// Walk a little, stop, now and then speak: first shortly after the start, then every few minutes.
    private func live() async {
        var nextWords = Date.now.addingTimeInterval(8)
        while !Task.isCancelled {
            if !reduceMotion {
                let target = CGFloat.random(in: 0...1)
                facingRight = target > x
                let distance = abs(target - x)
                withAnimation(.easeInOut(duration: 1.2 + 3 * distance)) { x = target }
                hops += 1
            }
            try? await Task.sleep(for: .seconds(Double.random(in: 6...12)))
            if Date.now >= nextWords {
                say()
                nextWords = .now.addingTimeInterval(Double.random(in: 180...300))
            }
        }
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

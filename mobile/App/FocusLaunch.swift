import SwiftUI
import AVFoundation

/// Getting started is the hard part: a short list to tick off before the timer runs, each tick
/// answered with a sound, a burst of confetti and a tap on the hand. Everything here can be skipped.
struct LaunchView: View {
    @EnvironmentObject private var store: ParcelStore
    let task: WorkTask
    let begin: () -> Void
    let cancel: () -> Void

    @AppStorage(FocusGoal.key) private var goal = ""
    @State private var done: Set<Int> = []
    @State private var bursts: [Burst] = []
    @FocusState private var typingGoal: Bool

    static let enabledKey = "parcel.launch.enabled"
    static let steps = ["清一下桌面，只留要用的东西", "倒一杯温水", "手机调成勿扰", "打开要用的文档或网页"]

    private var allDone: Bool { done.count == Self.steps.count }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("开始前，先准备一下").font(.title2.bold())
                Text(task.displayTitle).font(.subheadline).foregroundStyle(Orbital.ink.opacity(0.65))
                    .padding(.bottom, 8)
                ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                    row(index, step)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("这 \(store.data.settings.work) 分钟的小目标").font(.subheadline.weight(.semibold))
                    TextField("比如：写完第一段", text: $goal)
                        .focused($typingGoal)
                        .submitLabel(.go)
                        .onSubmit(start)
                        .padding(14)
                        .background(Color.white.opacity(0.55), in: RoundedRectangle(cornerRadius: 16))
                }
                .padding(.top, 8)
                .id("goal")
                Button(action: start) {
                    Text(allDone ? "都好了，开始！" : "开始").font(.headline).foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .background(Orbital.deep, in: RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain)
                .padding(.top, 12)
                .sensoryFeedback(.impact(weight: .medium), trigger: allDone)
                Button("跳过清单，直接开始", action: start)
                    .font(.footnote).foregroundStyle(Orbital.ink.opacity(0.55))
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                    .buttonStyle(.plain)
            }
            .padding(24)
            // The keyboard covers the bottom here: leave room so the goal can scroll above it.
            .padding(.bottom, typingGoal ? 340 : 0)
        }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: typingGoal) {
            guard typingGoal else { return }
            withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo("goal", anchor: .center) }
        }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            Button(action: cancel) {
                Label("先不做", systemImage: "chevron.down")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Orbital.ink.opacity(0.7))
            .padding(.leading, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Scheduler.pressure(store.data).cardColor)
        }
        .overlay { ForEach(bursts) { BurstView(burst: $0) } }
        .background(Scheduler.pressure(store.data).cardColor.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { goal = "" }
    }

    private func row(_ index: Int, _ step: String) -> some View {
        let checked = done.contains(index)
        return Button {
            if checked { done.remove(index); return }
            done.insert(index)
            LaunchSound.shared.tick(done.count)
        } label: {
            HStack(spacing: 14) {
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 26))
                    .foregroundStyle(checked ? Orbital.deep : Orbital.ink.opacity(0.35))
                    .contentTransition(.symbolEffect(.replace))
                Text(step).font(.body).strikethrough(checked, color: Orbital.ink.opacity(0.4))
                    .foregroundStyle(checked ? Orbital.ink.opacity(0.5) : Orbital.ink)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            .background(Color.white.opacity(checked ? 0.3 : 0.55), in: RoundedRectangle(cornerRadius: 16))
            .scaleEffect(checked ? 0.98 : 1)
            .animation(.spring(duration: 0.3, bounce: 0.5), value: checked)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(checked ? "做好了" : "没做")
        .sensoryFeedback(.success, trigger: checked) { _, now in now }
        .background {
            GeometryReader { geometry in
                Color.clear.onChange(of: checked) { _, now in
                    guard now else { return }
                    let frame = geometry.frame(in: .global)
                    let burst = Burst(at: CGPoint(x: frame.minX + 30, y: frame.midY))
                    bursts.append(burst)
                    Task {
                        try? await Task.sleep(for: .seconds(1.2))
                        bursts.removeAll { $0.id == burst.id }
                    }
                }
            }
        }
    }

    private func start() {
        typingGoal = false
        goal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        begin()
    }
}

/// The small aim written before a session, shown under the countdown while it runs.
enum FocusGoal {
    static let key = "parcel.focus.goal"
}

/// A rising little marimba note for each tick, higher each time.
@MainActor
final class LaunchSound {
    static let shared = LaunchSound()
    private var player: AVAudioPlayer?

    func tick(_ count: Int) {
        guard let url = Bundle.main.url(forResource: "tick", withExtension: "caf"),
              let next = try? AVAudioPlayer(contentsOf: url) else { return }
        try? AVAudioSession.sharedInstance().setCategory(.ambient, options: .mixWithOthers)
        try? AVAudioSession.sharedInstance().setActive(true)
        next.enableRate = true
        // A major scale up: do re mi so (and la for a fifth item).
        let steps: [Float] = [1, 1.122, 1.26, 1.498, 1.682]
        next.rate = steps[min(max(count - 1, 0), steps.count - 1)]
        player = next
        next.play()
    }
}

struct Burst: Identifiable {
    let id = UUID()
    let at: CGPoint
}

/// A small pop of confetti from one point, drawn once and gone in about a second.
private struct BurstView: View {
    let burst: Burst
    @State private var start = Date()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let colors: [Color] = [Orbital.orange, Orbital.mint, .pink, .yellow, .purple, Orbital.deep]

    var body: some View {
        if !reduceMotion {
            TimelineView(.animation) { context in
                Canvas { canvas, _ in
                    let t = context.date.timeIntervalSince(start)
                    guard t < 1.1 else { return }
                    for i in 0..<18 {
                        let angle = Double(i) / 18 * 2 * .pi + Double(i % 3) * 0.3
                        let speed = 110 + Double((i * 37) % 60)
                        let x = burst.at.x + cos(angle) * speed * t
                        let y = burst.at.y + sin(angle) * speed * t + 160 * t * t
                        let size = 5 + Double(i % 3) * 2
                        canvas.opacity = max(0, 1 - t / 1.1)
                        canvas.fill(Path(roundedRect: CGRect(x: x, y: y, width: size, height: size * 0.6), cornerRadius: 1),
                                    with: .color(Self.colors[i % Self.colors.count]))
                    }
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
    }
}

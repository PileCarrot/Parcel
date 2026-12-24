import SwiftUI
import AVFoundation
import AudioToolbox

/// Getting started is the hard part: before the timer runs, small steps come one at a time, each with
/// half a minute on the clock. Done is answered with a sound, confetti and a tap on the hand; a step still
/// open when the half minute is up rings like an alarm until it is done. Everything here can be skipped.
struct LaunchView: View {
    @EnvironmentObject private var store: ParcelStore
    let task: WorkTask
    let begin: () -> Void
    let cancel: () -> Void

    @AppStorage(FocusGoal.key) private var goal = ""
    /// The step on screen; `steps.count` is the last page, the small goal.
    @State private var step = 0
    @State private var checked = false
    @State private var shownAt = Date()
    @State private var bursts: [Burst] = []
    @State private var tickFrame = CGRect.zero
    /// Read once: the tone doesn't change while this is open.
    @State private var line = AssistantPreferences.load().launchLine
    @FocusState private var typingGoal: Bool

    static let enabledKey = "parcel.launch.enabled"
    static let steps = ["清一下桌面，只留要用的东西", "倒一杯温水", "手机调成勿扰", "打开要用的文档或网页"]
    /// Each step gets this long before the alarm.
    static let seconds = 30

    private var color: Color { Scheduler.pressure(store.data).cardColor }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 20)
            Group {
                if step < Self.steps.count { stepCard } else { goalCard }
            }
            .id(step)
            .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                    removal: .move(edge: .leading).combined(with: .opacity)))
            Spacer(minLength: 20)
            Button("跳过清单，直接开始", action: start)
                .font(.footnote).foregroundStyle(Orbital.ink.opacity(0.55))
                .padding(.vertical, 12)
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 24)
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
        }
        .overlay { ForEach(bursts) { BurstView(burst: $0) } }
        .background(color.ignoresSafeArea().onTapGesture { typingGoal = false })
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { goal = "" }
        .task(id: step) { await alarmIfStuck() }
        .onDisappear { LaunchSound.shared.stopAlarm() }
    }

    /// 「2 分钟启动」: the whole list as one card, a step at a time, with a line in the assistant's tone.
    private var stepCard: some View {
        VStack(spacing: 22) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(Self.steps.count * Self.seconds / 60) 分钟启动").font(.title2.bold())
                    Spacer()
                    Text("\(step + 1) / \(Self.steps.count)").font(.subheadline.monospacedDigit())
                        .foregroundStyle(Orbital.ink.opacity(0.5))
                }
                Text(line).font(.subheadline).foregroundStyle(Orbital.ink.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, -10)
                Divider()
                HStack(spacing: 14) {
                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 30))
                        .foregroundStyle(checked ? Orbital.deep : Orbital.ink.opacity(0.3))
                        .contentTransition(.symbolEffect(.replace))
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { tickFrame = $0 }
                    Text(Self.steps[step]).font(.title3.weight(.semibold))
                        .strikethrough(checked, color: Orbital.ink.opacity(0.4))
                        .foregroundStyle(checked ? Orbital.ink.opacity(0.5) : Orbital.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                TimelineView(.periodic(from: shownAt, by: 1)) { context in
                    let left = max(0, Self.seconds - Int(context.date.timeIntervalSince(shownAt)))
                    let late = left == 0 && !checked
                    Text(late ? "还在吗？做完点一下" : String(format: "0:%02d", left))
                        .font(.system(size: late ? 17 : 40, weight: .semibold, design: .monospaced))
                        .foregroundStyle(late ? Orbital.orange : Orbital.ink.opacity(checked ? 0.3 : 0.8))
                        .contentTransition(.numericText(countsDown: true))
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
            }
            .padding(22)
            .background(Color.white.opacity(checked ? 0.45 : 0.65), in: RoundedRectangle(cornerRadius: 26))
            .scaleEffect(checked ? 0.97 : 1)
            .animation(.spring(duration: 0.3, bounce: 0.5), value: checked)
            Text("接着做：\(task.displayTitle)").font(.footnote).foregroundStyle(Orbital.ink.opacity(0.5))
                .lineLimit(1)
            Button(action: complete) {
                Text("完成").font(.headline).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .background(Orbital.deep, in: RoundedRectangle(cornerRadius: 18))
            }
            .buttonStyle(.plain)
            .disabled(checked)
            .sensoryFeedback(.success, trigger: checked) { _, now in now }
            Button("这一步跳过") { next() }
                .font(.footnote).foregroundStyle(Orbital.ink.opacity(0.55))
                .buttonStyle(.plain)
                .disabled(checked)
        }
    }

    private var goalCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("准备好了").font(.title2.bold())
            Text("这 \(store.data.settings.work) 分钟的小目标（可不填）").font(.subheadline.weight(.semibold))
            TextField("比如：写完第一段", text: $goal)
                .focused($typingGoal)
                .submitLabel(.go)
                .onSubmit(start)
                .padding(16)
                .background(Color.white.opacity(0.6), in: RoundedRectangle(cornerRadius: 18))
            Button(action: start) {
                Text("开始！").font(.headline).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .background(Orbital.deep, in: RoundedRectangle(cornerRadius: 18))
            }
            .buttonStyle(.plain)
            .padding(.top, 6)
        }
    }

    private func complete() {
        guard !checked else { return }
        LaunchSound.shared.stopAlarm()
        checked = true
        LaunchSound.shared.tick(step + 1)
        let burst = Burst(at: CGPoint(x: tickFrame.midX, y: tickFrame.midY))
        bursts.append(burst)
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            bursts.removeAll { $0.id == burst.id }
        }
        Task {
            try? await Task.sleep(for: .seconds(0.75))
            next()
        }
    }

    private func next() {
        LaunchSound.shared.stopAlarm()
        withAnimation(.spring(duration: 0.45)) {
            step += 1
            checked = false
            shownAt = .now
        }
    }

    /// Half a minute on a step and still not done: ring and buzz every few seconds until it is.
    private func alarmIfStuck() async {
        guard step < Self.steps.count else { return }
        try? await Task.sleep(for: .seconds(Self.seconds))
        // Rings for at most two minutes, then waits quietly.
        for _ in 0..<40 {
            guard !Task.isCancelled, !checked else { return }
            LaunchSound.shared.alarm()
            try? await Task.sleep(for: .seconds(3))
        }
    }

    private func start() {
        LaunchSound.shared.stopAlarm()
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

    private var alarmPlayer: AVAudioPlayer?

    /// An alarm-clock ring with a buzz, for a step left hanging.
    func alarm() {
        AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        guard let url = Bundle.main.url(forResource: "alarm", withExtension: "caf"),
              let next = try? AVAudioPlayer(contentsOf: url) else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers)
        try? AVAudioSession.sharedInstance().setActive(true)
        alarmPlayer = next
        next.play()
    }

    func stopAlarm() {
        alarmPlayer?.stop()
        alarmPlayer = nil
    }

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

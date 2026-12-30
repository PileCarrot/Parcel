import SwiftUI

extension TaskScope {
    /// How the task page remembers what was open.
    var key: String {
        switch self {
        case .week: "week"
        case .month: "month"
        case .todo: "todo"
        case .list(let id): "list:" + id.uuidString
        case .category(let name): "category:" + name
        }
    }

    init?(_ key: String) {
        switch key {
        case "week", "today", "due": self = .week
        case "month": self = .month
        case "todo", "all": self = .todo
        case let key where key.hasPrefix("list:"):
            guard let id = UUID(uuidString: String(key.dropFirst(5))) else { return nil }
            self = .list(id)
        case let key where key.hasPrefix("category:"): self = .category(String(key.dropFirst(9)))
        default: return nil
        }
    }

    /// The name of an entry above the lists.
    var fixedName: String {
        switch self {
        case .week: "本周"
        case .month: "本月"
        case .todo: "待办"
        case .list, .category: ""
        }
    }
}

/// Lists and 大类. Always laid out at half-screen width and revealed by clipping, so text never jumps sideways.
struct TaskSidebar: View, Equatable {
    @EnvironmentObject private var store: ParcelStore
    /// Whether list categories and "新增" rows are folded out of the list. Always matches `moveSidebar(folded:)`.
    let folded: Bool
    /// `0` as the narrow strip, `1` when fully open.
    let progress: CGFloat
    let fullWidth: CGFloat
    let scope: TaskScope
    /// The entries above the lists that aren't hidden.
    let entries: [TaskScope]
    let select: (TaskScope) -> Void
    /// The open line was tapped again: slide out, or back in.
    let toggle: () -> Void
    @Binding var sheet: TaskSheet?
    /// The unfolded lines, once the lines below have made room for them.
    @State private var unfolded = false
    /// Two 大类 between two fingers, and how far they have been pushed together, 0 to 1.
    @State private var pinched: CategoryPair?
    @State private var squeeze: CGFloat = 0
    @State private var merging: CategoryPair?
    @State private var lines = SidebarLines()

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.folded == b.folded && a.progress == b.progress && a.fullWidth == b.fullWidth && a.scope == b.scope && a.entries == b.entries
    }

    /// What shows of the full width.
    private var currentWidth: CGFloat { TasksView.strip + (fullWidth - TasksView.strip) * progress }
    private var nameOpacity: Double { Double(min(1, max(0, (progress - 0.12) / 0.55))) }
    private var detailOpacity: Double { Double(min(1, max(0, (progress - 0.25) / 0.65))) }

    var body: some View {
        let data = store.data
        let rows = data.sidebarRows(folded: folded)
        List {
            ForEach(entries, id: \.self) { line($0, $0.fixedName, short: $0.fixedName) }
            if !entries.isEmpty { divider }
            ForEach(rows, id: \.self) { row in
                switch row {
                case .list(let id):
                    let name = data.lists?.first { $0.id == id }?.name ?? ""
                    line(.list(id), name, short: name.railLabel, bold: true)
                case .category(let name):
                    line(.category(name), name, short: name.railLabel,
                         inside: data.info(name).listID != nil, category: name)
                }
            }
            // Long-press and drag. A 大类 joins the list it lands under.
            .onMove { source, destination in
                guard let from = source.first else { return }
                store.change { $0.moveSidebar(folded: folded, from: from, to: destination) }
            }
            if !folded {
                addButton("新增大类") {
                    var list: UUID?
                    switch scope {
                    case .list(let id): list = id
                    case .category(let name): list = data.info(name).listID
                    default: break
                    }
                    sheet = .category(nil, list: list)
                }
                .modifier(Detail(opacity: detailOpacity, hides: true, shown: unfolded, progress: progress))
                addButton("新增列表") { sheet = .list(nil) }
                    .modifier(Detail(opacity: detailOpacity, hides: true, shown: unfolded, progress: progress))
            }
            divider
            Button { sheet = .done } label: { label("完成", short: "完成") }
                .buttonStyle(.plain)
                .accessibilityLabel("已完成")
                .modifier(SidebarLine())
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.hidden)
        .scrollDisabled(pinched != nil)
        // Two fingers pushing two 大类 together make them one.
        .gesture(SqueezePinch(began: { a, b in
            guard !folded, let pair = lines.pair(a, b, in: rows) else { return }
            squeeze = 0
            pinched = pair
        }, changed: { scale in
            lines.touched = .now
            if pinched != nil { squeeze = min(1, max(0, (1 - scale) / 0.4)) }
        }, ended: { done in
            lines.touched = .now
            if done, squeeze > 0.7 { merging = pinched }
            withAnimation(.snappy) { pinched = nil; squeeze = 0 }
        }))
        .sensoryFeedback(.impact, trigger: squeeze > 0.7) { _, close in close }
        .modifier(MergeAlert(pair: $merging) { pair, name in
            if case .category(let open) = scope, pair.has(open) { select(.category(name)) }
        })
        .environment(\.defaultMinListRowHeight, 10)
        .contentMargins(.top, 8, for: .scrollContent)
        .contentMargins(.bottom, 40, for: .scrollContent)
        .task(id: folded) {
            if !folded { try? await Task.sleep(for: .seconds(0.14)) }
            guard !Task.isCancelled else { return }
            withAnimation(folded ? nil : .easeOut(duration: 0.16)) { unfolded = !folded }
        }
    }

    /// Pinched lines follow the fingers towards each other.
    private func shift(_ name: String) -> CGFloat {
        guard let pinched, let first = lines.frames[pinched.first], let second = lines.frames[pinched.second] else { return 0 }
        let gap = min(24, (second.midY - first.midY) / 4) * squeeze
        return name == pinched.first ? gap : name == pinched.second ? -gap : 0
    }

    private var divider: some View {
        Rectangle().fill(Orbital.ink.opacity(0.12))
            .frame(width: max(28, currentWidth - 32), height: 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 12).padding(.vertical, 6).modifier(SidebarLine())
            .accessibilityHidden(true)
    }

    private func addButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: "plus").font(.subheadline).padding(.leading, 12)
                .frame(width: fullWidth - 8, alignment: .leading).frame(minHeight: 40).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(.secondary).modifier(SidebarLine())
    }

    private func line(_ target: TaskScope, _ name: String, short: String,
                      bold: Bool = false, inside: Bool = false, category: String? = nil) -> some View {
        let held = category.map { pinched?.has($0) == true } ?? false
        let selected = isSelected(target)
        return Button {
            // Lifting the fingers after a pinch isn't a tap.
            guard pinched == nil, Date.now.timeIntervalSince(lines.touched) > 0.4 else { return }
            if selected { toggle() } else { select(target) }
        } label: {
            label(name, short: short, counting: target, bold: bold, inside: inside, selected: selected)
        }
        .buttonStyle(.plain)
        .background(Orbital.mint.opacity(held ? 0.35 + 0.4 * squeeze : 0), in: RoundedRectangle(cornerRadius: 10))
        .modifier(Detail(opacity: inside ? detailOpacity : 1, hides: inside, shown: unfolded, progress: progress))
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .offset(y: category.map(shift) ?? 0)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            if let category { lines.frames[category] = frame }
        }
        .onDisappear { if let category { lines.frames[category] = nil } }
        // Outermost: a row's insets set any deeper are lost.
        .modifier(SidebarLine())
    }

    /// The strip hides the 大类 in lists, so there an open 大类 marks its list.
    private func isSelected(_ target: TaskScope) -> Bool {
        if folded, case .category(let name) = scope, let list = store.data.info(name).listID { return target == .list(list) }
        return scope == target
    }

    /// Plain words anchored at a fixed leading edge: the open one is bold and dark, the others gray.
    private func label(_ name: String, short: String, counting: TaskScope? = nil, bold: Bool = false, inside: Bool = false, selected: Bool = false) -> some View {
        let weight: Font.Weight = selected ? .bold : bold && !folded ? .semibold : .regular
        return HStack(spacing: 8) {
            ZStack(alignment: .leading) {
                if short == name {
                    Text(name)
                        .font(.subheadline.weight(weight))
                        .lineLimit(1)
                } else if name.hasPrefix(short) {
                    HStack(spacing: 0) {
                        Text(short)
                            .font(.subheadline.weight(weight))
                            .fixedSize(horizontal: true, vertical: false)
                        Text(String(name.dropFirst(short.count)))
                            .font(.subheadline.weight(weight))
                            .lineLimit(1)
                            .opacity(nameOpacity)
                    }
                } else {
                    Text(short)
                        .font(.subheadline.weight(selected ? .bold : .regular))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: TasksView.strip - 22, alignment: .leading)
                        .opacity(1 - nameOpacity)
                        .accessibilityHidden(true)
                    Text(name)
                        .font(.subheadline.weight(weight))
                        .lineLimit(1)
                        .opacity(nameOpacity)
                }
            }
            .foregroundStyle(selected ? Orbital.ink : .secondary)
            Spacer(minLength: 0)
            if let counting { OpenCount(scope: counting).opacity(detailOpacity) }
        }
        .padding(.leading, inside ? 28 : 12)
        .padding(.trailing, 12)
        .frame(width: fullWidth - 8, alignment: .leading)
        // The words keep their full-width layout, but only what shows can be tapped or read out.
        .frame(minHeight: 44)
        .frame(width: currentWidth - 8, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// Two 大类 about to become one, the upper one first.
struct CategoryPair: Equatable {
    let first: String
    let second: String
    func has(_ name: String) -> Bool { name == first || name == second }
}

/// Where the 大类 are on screen. Not observed: only read when two fingers come down.
@MainActor
private final class SidebarLines {
    var frames: [String: CGRect] = [:]
    /// The last moment of a pinch.
    var touched = Date.distantPast

    /// The 大类 under two fingers. Both on one line means it and the neighbour the fingers are closer to.
    func pair(_ a: CGPoint, _ b: CGPoint, in rows: [SidebarRow]) -> CategoryPair? {
        let names = rows.compactMap { row -> String? in
            if case .category(let name) = row, name != TaskCategory.unsorted, frames[name] != nil { name } else { nil }
        }
        func nearest(_ y: CGFloat, but other: String? = nil) -> String? {
            names.filter { $0 != other }.min { abs(frames[$0]!.midY - y) < abs(frames[$1]!.midY - y) }
                .flatMap { abs(frames[$0]!.midY - y) < 60 ? $0 : nil }
        }
        let top = min(a.y, b.y), bottom = max(a.y, b.y)
        guard var first = nearest(top), var second = nearest(bottom) else { return nil }
        if first == second {
            guard let other = nearest((top + bottom) / 2, but: first) else { return nil }
            second = other
        }
        if frames[first]!.midY > frames[second]!.midY { swap(&first, &second) }
        return CategoryPair(first: first, second: second)
    }
}

/// Asks what two 大类 are called together, then merges them.
struct MergeAlert: ViewModifier {
    @EnvironmentObject private var store: ParcelStore
    @Binding var pair: CategoryPair?
    let merged: (CategoryPair, String) -> Void
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: pair) { if let pair { name = pair.first } }
            .alert("合并「\(pair?.first ?? "")」和「\(pair?.second ?? "")」",
                   isPresented: Binding(get: { pair != nil }, set: { if !$0 { pair = nil } }), presenting: pair) { pair in
                TextField("名字", text: $name)
                Button("取消", role: .cancel) {}
                Button("合并") { merge(pair) }
            } message: { pair in
                Text("任务会放到一起，沿用「\(pair.first)」的设置。合并后不能撤销。")
            }
    }

    private func merge(_ pair: CategoryPair) {
        let new = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var done = false
        let saved = store.change { done = $0.mergeCategories(pair.first, pair.second, as: new) }
        if !done { store.error = new.isEmpty ? "合并后的大类要有名字" : "已经有叫「\(new)」的大类了" } else if saved { merged(pair, new) }
    }
}

/// Two fingers moving together, up and down. Lets the list keep its own gestures.
private struct SqueezePinch: UIGestureRecognizerRepresentable {
    let began: (CGPoint, CGPoint) -> Void
    let changed: (CGFloat) -> Void
    let ended: (Bool) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPinchGestureRecognizer {
        let pinch = UIPinchGestureRecognizer()
        pinch.delegate = context.coordinator
        return pinch
    }

    func handleUIGestureRecognizerAction(_ pinch: UIPinchGestureRecognizer, context: Context) {
        switch pinch.state {
        case .began:
            guard pinch.numberOfTouches == 2 else { return }
            began(pinch.location(ofTouch: 0, in: nil), pinch.location(ofTouch: 1, in: nil))
            changed(pinch.scale)
        case .changed: changed(pinch.scale)
        case .ended: ended(true)
        case .cancelled, .failed: ended(false)
        default: break
        }
    }
}

/// A line only the open sidebar has. It comes in after the lines below have made room, and is gone before they
/// close up, so words never slide across each other. While dragging it follows the finger.
private struct Detail: ViewModifier {
    let opacity: Double
    let hides: Bool
    let shown: Bool
    let progress: CGFloat

    func body(content: Content) -> some View {
        content
            .opacity(opacity)
            .animation(.easeOut(duration: TasksView.foldDelay), value: progress)
            .opacity(shown || !hides ? 1 : 0)
            .allowsHitTesting(!hides || opacity > 0.5)
    }
}

/// How many open tasks a scope has. A view of its own, so sliding the sidebar doesn't count again.
private struct OpenCount: View {
    @EnvironmentObject private var store: ParcelStore
    let scope: TaskScope

    var body: some View {
        let count = store.data.shown(scope).filter { !store.data.isDone($0) }.count
        if count > 0 { Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
    }
}

private struct SidebarLine: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 1, leading: 4, bottom: 1, trailing: 4))
    }
}

/// Slides the sidebar out (to the right) and back. Begins on any sideways pull that can move the sidebar from where
/// it currently sits, so scrolling and, while the sidebar is in, swiping a task left for 编辑 / 删除 work as usual.
struct SidePan: UIGestureRecognizerRepresentable {
    let liveProgress: @MainActor () -> CGFloat
    let began: () -> Void
    let changed: (CGFloat) -> Void
    let ended: (CGFloat) -> Void

    init(liveProgress: @escaping @MainActor () -> CGFloat,
         began: @escaping () -> Void,
         changed: @escaping (CGFloat) -> Void,
         ended: @escaping (CGFloat) -> Void) {
        self.liveProgress = liveProgress
        self.began = began
        self.changed = changed
        self.ended = ended
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var liveProgress: @MainActor () -> CGFloat = { 0 }
        var isTracking = false

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            guard abs(velocity.x) > abs(velocity.y) * 1.2 else { return false }
            let progress = liveProgress()
            if progress <= 0.01 { return velocity.x > 0 }
            if progress >= 0.99 { return velocity.x < 0 }
            return velocity.x != 0
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        context.coordinator.liveProgress = liveProgress
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.liveProgress = liveProgress
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began:
            context.coordinator.isTracking = true
            began()
            changed(recognizer.translation(in: recognizer.view).x)
        case .changed:
            guard context.coordinator.isTracking else { return }
            changed(recognizer.translation(in: recognizer.view).x)
        case .ended:
            guard context.coordinator.isTracking else { return }
            context.coordinator.isTracking = false
            ended(recognizer.velocity(in: recognizer.view).x)
        case .cancelled, .failed:
            guard context.coordinator.isTracking else { return }
            context.coordinator.isTracking = false
            ended(0)
        default: break
        }
    }
}

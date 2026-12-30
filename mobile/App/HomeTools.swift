import SwiftUI

/// The small tools on the home page. The user picks which ones show.
enum HomeTool: String, CaseIterable, Identifiable {
    case list, confession, manual, notes, task, event

    var id: String { rawValue }

    static let key = "parcel.tools", listKey = "parcel.tools.list"
    static let standard = "list,confession,manual"

    static func shown(_ saved: String) -> [HomeTool] {
        let keys = Set(saved.split(separator: ",").map(String.init))
        return allCases.filter { keys.contains($0.rawValue) }
    }

    /// 忏悔室 goes by the name and icon the user gave it.
    var name: String {
        switch self {
        case .list: "临时列表"
        case .confession: ConfessionRoom.name
        case .manual: "我的说明书"
        case .notes: "随手记"
        case .task: "新任务"
        case .event: "固定事件"
        }
    }

    var icon: String {
        switch self {
        case .list: "list.bullet"
        case .confession: ConfessionRoom.icon
        case .manual: "text.book.closed"
        case .notes: "tray"
        case .task: "square.and.pencil"
        case .event: "calendar.badge.plus"
        }
    }
}

/// A slot of round buttons; the last one picks what is in it.
struct ToolBar: View {
    @Binding var saved: String
    /// Open right now, on the home page itself.
    let active: HomeTool?
    let open: (HomeTool) -> Void

    var body: some View {
        HStack(spacing: 10) {
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(HomeTool.shown(saved), id: \.self) { tool in
                        Button { open(tool) } label: { circle(tool.icon, on: tool == active) }
                            .buttonStyle(.plain)
                            .accessibilityLabel(tool.name)
                            .accessibilityAddTraits(tool == active ? .isSelected : [])
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .clipShape(Capsule())
            Menu {
                ForEach(HomeTool.allCases, id: \.self) { tool in
                    Toggle(isOn: shows(tool)) { Label(tool.name, systemImage: tool.icon) }
                }
            } label: { circle("ellipsis", on: false) }
                .menuActionDismissBehavior(.disabled)
                .buttonStyle(.plain)
                .accessibilityLabel("选择小工具")
        }
        .padding(6)
        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
    }

    private func circle(_ icon: String, on: Bool) -> some View {
        Image(systemName: icon)
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(on ? .white : Orbital.ink)
            .frame(width: 44, height: 44)
            .background(on ? Orbital.deep : Color(.systemGroupedBackground), in: Circle())
            .contentShape(Circle())
    }

    private func shows(_ tool: HomeTool) -> Binding<Bool> {
        Binding(get: { HomeTool.shown(saved).contains(tool) }, set: { on in
            let now = HomeTool.shown(saved)
            saved = HomeTool.allCases.filter { $0 == tool ? on : now.contains($0) }.map(\.rawValue).joined(separator: ",")
        })
    }
}

/// A page from elsewhere in the app, opened by itself.
struct ToolSheet<Page: View>: View {
    @Environment(\.dismiss) private var dismiss
    @ViewBuilder let page: Page

    var body: some View {
        NavigationStack {
            page.toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
    }
}

/// 临时列表, in the place of the home card or filling the screen: tick things off, type or say more.
struct QuickListView: View {
    @EnvironmentObject private var store: ParcelStore
    @EnvironmentObject private var login: CloudLogin
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    /// Set on the home page: a tap beside the lines fills the screen.
    var expand: (() -> Void)?
    /// Called a moment after the last line is ticked off.
    let finish: () -> Void
    @State private var managing = false
    @AppStorage(FocusSound.key) private var sound = FocusSound.off
    @StateObject private var dictation = Dictation(longest: .seconds(60))
    @State private var draft = ""
    /// What was said, while the AI works out the things to do in it.
    @State private var sorting: String?
    @State private var editing: QuickItem?
    @State private var edited = ""
    @State private var ticks = 0
    /// Ticked on the home card just now.
    @State private var leaving: Set<UUID> = []
    /// How tall the lines are, which is how much of the receipt has come out of the printer.
    @State private var printed: CGFloat = 0
    /// Each tick's place on screen, where its confetti comes from.
    @State private var frames: [UUID: CGRect] = [:]
    @State private var typing = false
    /// The keyboard is up. It is this, not `typing`, that moves the receipt, so the two move together.
    @State private var lifted = false

    private var items: [QuickItem] { store.data.quickList ?? [] }
    /// The home card shows what is left, from the top. A line ticked there stays long enough to see it struck out,
    /// and to take it back.
    private var left: [QuickItem] { items.filter { !$0.done || leaving.contains($0.id) } }
    private var full: Bool { expand == nil }
    /// 常用列表 are out to pick from.
    private var picks: Bool { full && !items.contains { $0.routine == true } }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if full {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.down").font(.headline).frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("收起")
                }
                Spacer()
                if items.contains(where: \.done) {
                    Button("清掉做完的") {
                        withAnimation { _ = store.change { $0.quickList?.removeAll(where: \.done) } }
                    }
                    .font(.subheadline).foregroundStyle(Orbital.link)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                if picks {
                    Button("编辑") { managing = true }
                        .font(.subheadline).foregroundStyle(Orbital.link)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                        .accessibilityLabel("编辑常用列表")
                }
            }
            .buttonStyle(.plain)
            .padding(.leading, 8).padding(.trailing, full ? 22 : 18)
            // Always there, or the first tick would move the lines under the finger.
            .frame(height: 44)
            if picks { routines }
            desk
        }
        .background { if !full { Color.clear.contentShape(Rectangle()).onTapGesture(perform: tapBlank) } }
        .sensoryFeedback(.success, trigger: ticks)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            withAnimation(Self.keyboard) { lifted = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            withAnimation(Self.keyboard) { lifted = false }
        }
        .onChange(of: dictation.listening) { _, on in if !on { heard() } }
        .onChange(of: phase) { if phase != .active { dictation.stop() } }
        .onDisappear { dictation.stop() }
        .task(id: closes) {
            guard closes else { return }
            // Time for the confetti, and to untick a slip of the finger.
            try? await Task.sleep(for: .seconds(2.4))
            if !Task.isCancelled { finish() }
        }
        .sheet(isPresented: $managing) { RoutinesView() }
        .alert("语音输入", isPresented: Binding(get: { dictation.problem != nil }, set: { if !$0 { dictation.problem = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(dictation.problem ?? "") }
        .alert("改一下", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }), presenting: editing) { item in
            TextField("", text: $edited)
            Button("取消", role: .cancel) {}
            Button("保存") { store.change { $0.editQuick(item.id, text: edited) } }
        }
    }

    private func tapBlank() {
        if typing || KeyboardDismissal.justHappened { typing = false } else { expand?() }
    }

    /// Everything was ticked off here just now, and nothing more is being added.
    private var closes: Bool {
        ticks > 0 && !items.isEmpty && items.allSatisfy(\.done) && draft.isEmpty && !typing && sorting == nil && !dictation.listening
    }

    /// 常用列表: a tap puts its steps on the page, and this row folds away until they are done.
    private var routines: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(store.data.routines) { routine in
                    Button { start(routine) } label: { chip { Text(routine.name) } }
                }
            }
            .padding(.horizontal, 22)
        }
        .buttonStyle(.plain)
        .scrollIndicators(.hidden)
        .padding(.bottom, 8)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private func chip(@ViewBuilder _ label: () -> some View) -> some View {
        label().font(.subheadline.weight(.medium)).foregroundStyle(Orbital.ink)
            .padding(.horizontal, 16).frame(minHeight: 44)
            .background(Color.white.opacity(0.6), in: Capsule())
            .contentShape(Capsule())
    }

    private func start(_ routine: QuickRoutine) {
        var fits = false
        withAnimation(.snappy) { _ = store.change { fits = $0.startRoutine(routine) } }
        if !fits { store.error = Self.fullNotice }
    }

    /// How the system's keyboard moves.
    private static let keyboard = Animation.interpolatingSpring(mass: 3, stiffness: 1000, damping: 500, initialVelocity: 0)
    private static let fullNotice = "临时列表最多 \(ParcelData.quickLimit) 条，先清掉一些吧。"

    /// The receipt in its printer. While typing it is as long as its lines, so each new one pushes it up out of the slot.
    /// Otherwise it is pulled out all the way: the lines are at the top, with blank paper under them.
    private var desk: some View {
        GeometryReader { space in
            let head: CGFloat = full ? 62 : 16
            let room = max(0, space.size.height - Printer.deck + Printer.tuck - 6)
            let height = lifted ? min(room, max(full ? 190 : 120, head + printed + Printer.tuck + 14)) : room
            ZStack(alignment: .bottom) {
                PrinterBack().padding(.bottom, Printer.deck).allowsHitTesting(false)
                VStack(spacing: 0) {
                    Group { if full { ReceiptHead() } else { Color.clear } }
                        .frame(height: head)
                        .allowsHitTesting(false)
                    Group { if full { page } else { card } }
                        .padding(.bottom, Printer.tuck)
                }
                .frame(height: height)
                .background { ReceiptPaper().allowsHitTesting(false) }
                .overlay(alignment: .topTrailing) {
                    // Under the last line, or over it when there is no room.
                    if store.data.quickFinished {
                        ReceiptStamp().padding(.trailing, 18).padding(.top, max(0, min(head + printed + 10, height - Printer.tuck - 48)))
                    }
                }
                .padding(.horizontal, full ? 30 : 24)
                .padding(.bottom, Printer.deck - Printer.tuck)
                .animation(lifted ? .snappy(duration: 0.35) : nil, value: printed)
                entry
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }

    /// On the home page. Lines past the bottom scroll; with room to spare, a drag scrolls the page.
    private var card: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 0) { ForEach(left) { line($0).padding(.horizontal, 16).id($0.id) } }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .contentShape(Rectangle())
            .onTapGesture(perform: tapBlank)
            // Once the new line is laid out, and after that pass.
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { old, tall in
                printed = tall
                guard typing, old > 0, tall > old, let last = left.last else { return }
                Task { withAnimation { reader.scrollTo(last.id, anchor: .bottom) } }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                if typing, let last = left.last { withAnimation { reader.scrollTo(last.id, anchor: .bottom) } }
            }
            // Done adding: back to the first thing to do.
            .onChange(of: typing) { if !typing, let first = left.first { withAnimation { reader.scrollTo(first.id, anchor: .top) } } }
        }
    }

    private var page: some View {
        ScrollViewReader { reader in
            List {
                ForEach(items) { item in
                    line(item).id(item.id)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 0, leading: 18, bottom: 0, trailing: 18))
                        .swipeActions(allowsFullSwipe: true) {
                            Button("删除", systemImage: "trash", role: .destructive) {
                                store.change { $0.quickList?.removeAll { $0.id == item.id } }
                            }.tint(.red)
                            Button("编辑", systemImage: "pencil") { edited = item.text; editing = item }.tint(Orbital.orange)
                        }
                }
                .onMove { from, to in store.change { $0.quickList?.move(fromOffsets: from, toOffset: to) } }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, tall in printed = tall }
            .onChange(of: items.count) { old, new in
                if new > old, let last = items.last { withAnimation { reader.scrollTo(last.id, anchor: .bottom) } }
            }
            // Not before the keyboard is all the way up: until then there is nothing to scroll.
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                if let last = items.last { withAnimation { reader.scrollTo(last.id, anchor: .bottom) } }
            }
        }
    }

    private func line(_ item: QuickItem) -> some View {
        ReceiptLine(item: item, lines: full ? nil : 2, tick: { tick(item) }, circle: { frames[item.id] = $0 })
    }

    /// Set into the front of the printer.
    private var entry: some View {
        HStack(spacing: 8) {
            EntryField(text: $draft, typing: $typing, enter: enter)
                .opacity(dictation.listening || sorting != nil ? 0 : 1)
                .disabled(sorting != nil)
                .overlay(alignment: .leading) {
                    if dictation.listening {
                        Text(dictation.text.isEmpty ? "正在听…" : dictation.text).lineLimit(1).truncationMode(.head)
                            .foregroundStyle(Printer.text)
                    } else if let sorting {
                        Text(sorting).lineLimit(1).truncationMode(.tail).foregroundStyle(Printer.faint)
                    }
                }
                .padding(.leading, 18)
            Button { Task { await dictation.toggle() } } label: {
                Image(systemName: dictation.listening ? "stop.fill" : "mic.fill")
                    .foregroundStyle(dictation.listening ? .white : Printer.text)
                    .opacity(sorting == nil ? 1 : 0)
                    .overlay { if sorting != nil { ProgressView().tint(Printer.text) } }
                    .frame(width: 44, height: 44)
                    .background(dictation.listening ? Orbital.orange : .clear, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(sorting != nil)
            .accessibilityLabel(sorting != nil ? "正在整理" : dictation.listening ? "停止" : "语音输入")
        }
        .padding(.trailing, 2)
        .frame(height: 48)
        .background { PrinterTrough() }
        .padding(.horizontal, 14).padding(.bottom, 12)
        .frame(height: Printer.deck, alignment: .bottom)
        .background { PrinterFront(corner: full ? 0 : 26) }
    }

    private func enter() {
        let lines = QuickItem.split(draft, spoken: false)
        // Return on an empty line stops typing. What doesn't fit in the list stays in the box.
        if lines.isEmpty { typing = false } else if add(lines) { draft = "" }
    }

    @discardableResult
    private func add(_ lines: [String]) -> Bool {
        guard !lines.isEmpty else { return true }
        var fits = false
        // On the home card the scrolling moves the lines. A line that animates in can't be scrolled to until it has settled.
        let saved = withAnimation(full ? .default : nil) { store.change { fits = $0.addQuick(lines) } }
        if !fits { store.error = Self.fullNotice }
        return saved && fits
    }

    /// Done talking: each thing to do becomes a line. Whatever goes wrong, the words are never lost.
    private func heard() {
        // Listening takes the audio session; give the focus sound back afterwards.
        FocusAudio.shared.sync(store.data.active, sound: sound)
        Task {
            // The last words come in a moment after stopping.
            try? await Task.sleep(for: .seconds(0.4))
            guard !dictation.listening else { return }
            let words = dictation.text
            guard !words.isEmpty, sorting == nil else { return }
            sorting = words
            let lines = await sort(words)
            sorting = nil
            // Kept in the box when there was nothing to do in it, or the list is full.
            if lines.isEmpty || !add(lines) { draft = draft.isEmpty ? words : draft + " " + words }
        }
    }

    private func sort(_ words: String) async -> [String] {
        let pauses = QuickItem.split(words, spoken: true)
        guard login.signedIn, AIConsent.given else { return pauses }
        do {
            return try await GatewayAIService(accessToken: login.access()).list(words)
        } catch AIError.quota {
            dictation.problem = "今天的 AI 次数用完了，这次先按停顿拆成几条。"
        } catch AIError.login {
            dictation.problem = "登录过期了，这次先按停顿拆成几条。重新登录后就能用 AI 整理。"
        } catch {
            dictation.problem = "AI 这次没接上，先按停顿拆成几条。"
        }
        return pauses
    }

    private func tick(_ item: QuickItem) {
        // First, or the card would drop the line the moment it is done.
        if !full && !item.done { leaving.insert(item.id) }
        guard withAnimation(.snappy, { store.change { $0.toggleQuick(item.id) } }), !item.done else { return }
        ticks += 1
        let finished = items.allSatisfy(\.done)
        if !full {
            Task {
                try? await Task.sleep(for: .seconds(1.4))
                // Once everything is done the whole list goes, all together.
                if !items.allSatisfy(\.done) { withAnimation(.snappy) { _ = leaving.remove(item.id) } }
            }
        }
        if let frame = frames[item.id] { Sparks.shared.pop(at: CGPoint(x: frame.midX, y: frame.midY)) }
        if finished { Sparks.shared.rain() }
        // A sound would take the microphone's audio session.
        guard !dictation.listening else { return }
        if finished { FocusAudio.shared.chime() } else { LaunchSound.shared.tick(items.filter(\.done).count) }
    }
}

/// 常用列表, to add, change, reorder and delete.
struct RoutinesView: View {
    @EnvironmentObject private var store: ParcelStore
    @Environment(\.dismiss) private var dismiss
    @State private var editing: QuickRoutine?

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.data.routines) { routine in
                    Button { editing = routine } label: {
                        HStack {
                            Text(routine.name).foregroundStyle(Orbital.ink)
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color(.tertiaryLabel))
                        }
                        .contentShape(Rectangle())
                    }
                }
                .onDelete { gone in change { $0.remove(atOffsets: gone) } }
                .onMove { from, to in change { $0.move(fromOffsets: from, toOffset: to) } }
                if store.data.routines.count < QuickRoutine.limit {
                    Button("新列表", systemImage: "plus") { editing = QuickRoutine(name: "", steps: [""]) }
                }
            }
            .navigationTitle("常用列表").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .sheet(item: $editing) { RoutineEditor(routine: $0) }
        }
    }

    private func change(_ edit: (inout [QuickRoutine]) -> Void) {
        store.change { data in
            var all = data.routines
            edit(&all)
            data.quickRoutines = all
        }
    }
}

private struct RoutineEditor: View {
    private struct Step: Identifiable {
        let id = UUID()
        var text: String
    }
    @EnvironmentObject private var store: ParcelStore
    @Environment(\.dismiss) private var dismiss
    private let id: UUID
    @State private var name: String
    @State private var steps: [Step]
    @State private var deleting = false
    @FocusState private var focus: UUID?

    init(routine: QuickRoutine) {
        id = routine.id
        _name = State(initialValue: routine.name)
        _steps = State(initialValue: routine.steps.map { Step(text: $0) })
    }

    private var result: QuickRoutine? { QuickRoutine(id: id, name: name, steps: steps.map(\.text)).tidied }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名字", text: $name)
                        .onChange(of: name) {
                            if name.count > QuickRoutine.nameLimit { name = String(name.prefix(QuickRoutine.nameLimit)) }
                        }
                }
                Section {
                    ForEach($steps) { $step in
                        TextField("要做的一步", text: $step.text)
                            .focused($focus, equals: step.id)
                            .submitLabel(.next)
                            .onSubmit { if !step.text.isEmpty { add(after: step.id) } }
                    }
                    .onDelete { steps.remove(atOffsets: $0) }
                    .onMove { steps.move(fromOffsets: $0, toOffset: $1) }
                    if steps.count < QuickRoutine.limit { Button("加一步", systemImage: "plus") { add(after: steps.last?.id) } }
                }
                if store.data.routines.contains(where: { $0.id == id }) {
                    Section { Button("删除列表", role: .destructive) { deleting = true } }
                }
            }
            .navigationTitle(name.isEmpty ? "新列表" : name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        if let result, store.change({ $0.saveRoutine(result) }) { dismiss() }
                    }
                    .disabled(result == nil)
                }
            }
            .confirmationDialog("删除「\(name)」？", isPresented: $deleting, titleVisibility: .visible) {
                Button("删除列表", role: .destructive) {
                    if store.change({ data in data.quickRoutines = data.routines.filter { $0.id != id } }) { dismiss() }
                }
            }
        }
    }

    private func add(after last: UUID?) {
        guard steps.count < QuickRoutine.limit else { return }
        let step = Step(text: "")
        let index = steps.firstIndex { $0.id == last }.map { $0 + 1 } ?? steps.endIndex
        steps.insert(step, at: index)
        focus = step.id
    }
}

/// Confetti over the whole screen, from wherever something was ticked off.
@MainActor
final class Sparks: ObservableObject {
    static let shared = Sparks()
    @Published fileprivate var bursts: [Burst] = []
    @Published fileprivate var shower: UUID?

    func pop(at point: CGPoint) {
        let burst = Burst(at: point)
        bursts.append(burst)
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            bursts.removeAll { $0.id == burst.id }
        }
    }

    func rain() {
        let id = UUID()
        shower = id
        Task {
            try? await Task.sleep(for: .seconds(2.8))
            if shower == id { shower = nil }
        }
    }
}

struct SparksOverlay: View {
    @ObservedObject private var sparks = Sparks.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            ForEach(sparks.bursts) { BurstView(burst: $0) }
            if !reduceMotion, let shower = sparks.shower { Confetti().id(shower) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The receipt printer 临时列表 comes out of.
private enum Printer {
    /// The front, up to the slot.
    static let deck: CGFloat = 80
    /// How far the receipt goes down behind the front.
    static let tuck: CGFloat = 10
    static let text = Color(red: 0.93, green: 0.91, blue: 0.87)
    static let faint = Color(red: 0.66, green: 0.65, blue: 0.62)
}

private enum Receipt {
    static let ink = Color(red: 0.15, green: 0.13, blue: 0.11)
    static let pen = Color(red: 0.72, green: 0.23, blue: 0.16)
    static let dash = Color(red: 0.56, green: 0.52, blue: 0.47)
    static let paper = LinearGradient(stops: [
        .init(color: Color(red: 0.95, green: 0.93, blue: 0.88), location: 0),
        .init(color: Color(red: 0.98, green: 0.965, blue: 0.93), location: 0.06),
        .init(color: Color(red: 0.99, green: 0.975, blue: 0.95), location: 0.5),
        .init(color: Color(red: 0.98, green: 0.965, blue: 0.93), location: 0.94),
        .init(color: Color(red: 0.94, green: 0.91, blue: 0.86), location: 1),
    ], startPoint: .leading, endPoint: .trailing)
}

/// Torn along the teeth of the printer at the top.
private struct TornPaper: Shape {
    func path(in rect: CGRect) -> Path {
        let teeth = max(1, (rect.width / 11).rounded()), width = rect.width / teeth, depth: CGFloat = 7
        return Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + depth))
            for tooth in 0..<Int(teeth) {
                let x = rect.minX + CGFloat(tooth) * width
                path.addLine(to: CGPoint(x: x + width / 2, y: rect.minY))
                path.addLine(to: CGPoint(x: x + width, y: rect.minY + depth))
            }
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}

private struct ReceiptPaper: View {
    var body: some View {
        TornPaper().fill(Receipt.paper)
            // Darker where it goes into the slot.
            .overlay(alignment: .bottom) {
                LinearGradient(colors: [.clear, .black.opacity(0.28)], startPoint: .top, endPoint: .bottom).frame(height: 26)
            }
            .compositingGroup()
            .shadow(color: .black.opacity(0.1), radius: 2, y: 1)
            .shadow(color: .black.opacity(0.14), radius: 12, y: 6)
    }
}

private struct DashedLine: View {
    var body: some View {
        Line().stroke(Receipt.dash, style: StrokeStyle(lineWidth: 1, dash: [3, 3])).frame(height: 1)
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            Path { $0.move(to: CGPoint(x: 0, y: rect.midY)); $0.addLine(to: CGPoint(x: rect.maxX, y: rect.midY)) }
        }
    }
}

private struct ReceiptHead: View {
    var body: some View {
        VStack(spacing: 10) {
            Text(Date.now, format: .verbatim("\(year: .defaultDigits).\(month: .twoDigits).\(day: .twoDigits)",
                                             timeZone: .current, calendar: .current))
                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                .foregroundStyle(Receipt.ink)
            VStack(spacing: 3) { DashedLine(); DashedLine() }.padding(.horizontal, 18)
        }
        .padding(.top, 10)
        .accessibilityHidden(true)
    }
}

/// Pressed onto the receipt when every line is done.
private struct ReceiptStamp: View {
    var body: some View {
        Text("已完成")
            .font(.system(size: 17, weight: .heavy, design: .monospaced))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(lineWidth: 2) }
            .foregroundStyle(Receipt.pen.opacity(0.8))
            .rotationEffect(.degrees(-7))
            .transition(.scale(scale: 1.6).combined(with: .opacity))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// One line on the receipt: a tap ticks it, or a finger drawn across it to the right crosses it out.
private struct ReceiptLine: View {
    @Environment(\.accessibilityReduceMotion) private var still
    let item: QuickItem
    let lines: Int?
    let tick: () -> Void
    /// Where the circle is on screen.
    let circle: (CGRect) -> Void
    /// How much is crossed out while the finger is still drawing.
    @State private var drawn: Double?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: item.done ? "checkmark.circle" : "circle")
                .font(.title3)
                .foregroundStyle(item.done ? Receipt.pen : Receipt.dash)
                .contentTransition(.symbolEffect(.replace))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { circle($0) }
            Text(item.text)
                .foregroundStyle(Receipt.ink.opacity(item.done ? 0.5 : 1))
                .multilineTextAlignment(.leading)
                .lineLimit(lines)
                .textRenderer(PenStrike(progress: drawn ?? (item.done ? 1 : 0)))
                .animation(still || drawn != nil ? nil : .easeOut(duration: 0.25), value: drawn ?? (item.done ? 1 : 0))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 12)
        .frame(minHeight: 44)
        .overlay(alignment: .bottom) { DashedLine().opacity(0.5) }
        .contentShape(Rectangle())
        .onTapGesture(perform: tick)
        .gesture(PenDrag(enabled: !item.done) { drawn = $0 } ended: { crossed in
            drawn = nil
            if crossed { tick() }
        })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.text)
        .accessibilityValue(item.done ? "已完成" : "")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, tick)
    }
}

/// Crosses the words out in pen, line after line.
private struct PenStrike: TextRenderer {
    var progress: Double
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout { context.draw(line) }
        var left = layout.reduce(0) { $0 + $1.typographicBounds.rect.width } * progress
        for (index, line) in layout.enumerated() where left > 0 {
            let rect = line.typographicBounds.rect, width = min(left, rect.width), lean: CGFloat = index.isMultiple(of: 2) ? 1 : -1
            left -= width
            var stroke = Path()
            stroke.move(to: CGPoint(x: rect.minX, y: rect.midY + lean))
            stroke.addQuadCurve(to: CGPoint(x: rect.minX + width, y: rect.midY + lean),
                                control: CGPoint(x: rect.minX + width / 2, y: rect.midY - 2 * lean))
            context.stroke(stroke, with: .color(Receipt.pen), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
        }
    }
}

/// A drag to the right only: up and down still scroll, and left still opens 编辑 and 删除.
private struct PenDrag: UIGestureRecognizerRepresentable {
    let enabled: Bool
    let moved: (Double) -> Void
    /// True when enough was crossed out to count.
    let ended: (Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        pan.maximumNumberOfTouches = 1
        pan.isEnabled = enabled
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) { pan.isEnabled = enabled }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let part = min(1, max(0, pan.translation(in: pan.view).x / 180))
        switch pan.state {
        case .began, .changed: moved(part)
        case .ended: ended(part > 0.3)
        case .cancelled, .failed: ended(false)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            // After a hitch the speed can read as nothing; how far the finger went still tells the way.
            let speed = pan.velocity(in: pan.view), way = speed == .zero ? pan.translation(in: pan.view) : speed
            return way.x > abs(way.y) * 1.2
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer
        }
    }
}

/// Behind the receipt: the back of the printer, with the slot it comes out of.
private struct PrinterBack: View {
    var body: some View {
        LinearGradient(colors: [Color(white: 0.27), Color(white: 0.19)], startPoint: .top, endPoint: .bottom)
            .frame(height: 24)
            .overlay(alignment: .top) { Color.white.opacity(0.18).frame(height: 1) }
            .overlay(alignment: .bottom) {
                Capsule().fill(Color(white: 0.04)).frame(height: 12).padding(.horizontal, 16).offset(y: 4)
            }
            // A shadow would show past the sides of the home card.
            .overlay(alignment: .top) {
                LinearGradient(colors: [.clear, .black.opacity(0.12)], startPoint: .top, endPoint: .bottom).frame(height: 10).offset(y: -10)
            }
    }
}

/// In front of the receipt, and down past the bottom of the screen when it fills it.
private struct PrinterFront: View {
    let corner: CGFloat

    var body: some View {
        let shape = UnevenRoundedRectangle(bottomLeadingRadius: corner, bottomTrailingRadius: corner)
        let fill = LinearGradient(colors: [Color(white: 0.21), Color(white: 0.13)], startPoint: .top, endPoint: .bottom)
        Group {
            if corner == 0 { Rectangle().fill(fill).ignoresSafeArea(edges: .bottom) } else { shape.fill(fill) }
        }
        .overlay(alignment: .top) { Color.white.opacity(0.14).frame(height: 1) }
    }
}

/// Where the text goes in, sunk into the front.
private struct PrinterTrough: View {
    var body: some View {
        Capsule()
            .fill(Color(white: 0.11).shadow(.inner(color: .black.opacity(0.8), radius: 4, y: 3)))
            .overlay { Capsule().strokeBorder(.black.opacity(0.5)) }
            .background { Capsule().fill(.white.opacity(0.12)).offset(y: 1.5) }
    }
}

/// The box on the printer. SwiftUI's own closes the keyboard on return and has to open it again,
/// which shakes the printer; here return only adds the line.
private struct EntryField: UIViewRepresentable {
    @Binding var text: String
    @Binding var typing: Bool
    let enter: () -> Void

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed), for: .editingChanged)
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.textColor = UIColor(Printer.text)
        field.tintColor = UIColor(Printer.text)
        field.attributedPlaceholder = NSAttributedString(string: "想到什么写什么", attributes: [.foregroundColor: UIColor(Printer.faint)])
        field.accessibilityLabel = "想到什么写什么"
        field.returnKeyType = .next
        field.keyboardAppearance = .light
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.box = self
        field.isEnabled = context.environment.isEnabled
        // During an update the bindings can hold an older value, while an animation is still being applied,
        // and that would wipe what was typed since. Afterwards they hold the latest.
        DispatchQueue.main.async { [coordinator = context.coordinator] in coordinator.match(field) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var box: EntryField

        init(_ box: EntryField) { self.box = box }

        /// Gives the field what was set from outside it.
        func match(_ field: UITextField) {
            if field.text != box.text { field.text = box.text }
            if !box.typing, field.isFirstResponder { field.resignFirstResponder() }
        }

        @objc func changed(_ field: UITextField) { box.text = field.text ?? "" }
        func textFieldDidBeginEditing(_ field: UITextField) { box.typing = true }
        func textFieldDidEndEditing(_ field: UITextField) { box.typing = false }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            box.enter()
            match(field)
            return false
        }
    }
}

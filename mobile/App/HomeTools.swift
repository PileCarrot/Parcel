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
    /// Each tick's place on screen, where its confetti comes from.
    @State private var frames: [UUID: CGRect] = [:]
    @FocusState private var typing: Bool

    private var items: [QuickItem] { store.data.quickList ?? [] }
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
            if full { page } else { card }
            entry
        }
        .background { if !full { Color.clear.contentShape(Rectangle()).onTapGesture(perform: tapBlank) } }
        .sensoryFeedback(.success, trigger: ticks)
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

    private static let fullNotice = "临时列表最多 \(ParcelData.quickLimit) 条，先清掉一些吧。"

    /// On the home page. Lines past the bottom scroll; with room to spare, a drag scrolls the page.
    private var card: some View {
        GeometryReader { space in
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 0) { ForEach(items) { line($0).id($0.id) } }
                        .padding(.horizontal, 18)
                        .frame(maxWidth: .infinity, minHeight: space.size.height, alignment: .top)
                        .background { Color.clear.contentShape(Rectangle()).onTapGesture(perform: tapBlank) }
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: items.count) { old, new in
                    if new > old, let last = items.last { withAnimation { reader.scrollTo(last.id, anchor: .bottom) } }
                }
            }
        }
    }

    private var page: some View {
        ScrollViewReader { reader in
            List {
                ForEach(items) { item in
                    line(item).id(item.id)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 0, leading: 22, bottom: 0, trailing: 22))
                        .swipeActions(allowsFullSwipe: true) {
                            Button("删除", systemImage: "trash", role: .destructive) {
                                store.change { $0.quickList?.removeAll { $0.id == item.id } }
                            }
                            Button("编辑", systemImage: "pencil") { edited = item.text; editing = item }.tint(Orbital.orange)
                        }
                }
                .onMove { from, to in store.change { $0.quickList?.move(fromOffsets: from, toOffset: to) } }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: items.count) { old, new in
                if new > old, let last = items.last { withAnimation { reader.scrollTo(last.id, anchor: .bottom) } }
            }
        }
    }

    private func line(_ item: QuickItem) -> some View {
        Button { tick(item) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(item.done ? Orbital.deep : Orbital.ink.opacity(0.4))
                    .contentTransition(.symbolEffect(.replace))
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames[item.id] = $0 }
                Text(item.text)
                    .strikethrough(item.done)
                    .foregroundStyle(Orbital.ink.opacity(item.done ? 0.45 : 1))
                    .multilineTextAlignment(.leading)
                    .lineLimit(full ? nil : 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.text)
        .accessibilityValue(item.done ? "已完成" : "")
    }

    private var entry: some View {
        HStack(spacing: 8) {
            TextField("想到什么写什么", text: $draft)
                .focused($typing)
                .submitLabel(.next)
                .onSubmit {
                    let lines = QuickItem.split(draft, spoken: false)
                    // Return on an empty line stops typing.
                    if !lines.isEmpty, add(lines) { draft = ""; typing = true }
                }
                .opacity(dictation.listening || sorting != nil ? 0 : 1)
                .disabled(sorting != nil)
                .overlay(alignment: .leading) {
                    if dictation.listening {
                        Text(dictation.text.isEmpty ? "正在听…" : dictation.text).lineLimit(1).truncationMode(.head)
                    } else if let sorting {
                        Text(sorting).lineLimit(1).truncationMode(.tail).foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, 16)
            Button { Task { await dictation.toggle() } } label: {
                Image(systemName: dictation.listening ? "stop.fill" : "mic.fill")
                    .foregroundStyle(dictation.listening ? .white : Orbital.ink)
                    .opacity(sorting == nil ? 1 : 0)
                    .overlay { if sorting != nil { ProgressView().tint(Orbital.ink) } }
                    .frame(width: 44, height: 44)
                    .background(dictation.listening ? Orbital.orange : .clear, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(sorting != nil)
            .accessibilityLabel(sorting != nil ? "正在整理" : dictation.listening ? "停止" : "语音输入")
        }
        .frame(height: 48)
        .background(Color.white.opacity(0.6), in: Capsule())
        .padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 14)
    }

    @discardableResult
    private func add(_ lines: [String]) -> Bool {
        guard !lines.isEmpty else { return true }
        var fits = false
        let saved = withAnimation { store.change { fits = $0.addQuick(lines) } }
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
        guard withAnimation(.snappy, { store.change { $0.toggleQuick(item.id) } }), !item.done else { return }
        ticks += 1
        let finished = items.allSatisfy(\.done)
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

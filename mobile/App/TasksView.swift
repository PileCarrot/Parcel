import SwiftUI

/// Tracks the interpolated sidebar progress across animation frames so mid-flight drags catch the live position.
@MainActor
private final class SidebarMotion {
    var progress: CGFloat = 0
    var dragStart: CGFloat = 0
}

/// Observes each animation frame's interpolated `progress` without re-evaluating `TasksView`.
private struct SidebarProgressTracker: ViewModifier, Animatable {
    var progress: CGFloat
    let motion: SidebarMotion

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        motion.progress = progress
        return content
    }
}

/// The sidebar's visible width. A spring caught in flight may swing past its end; the sidebar must not.
private struct SidebarWidth: ViewModifier, Animatable {
    var width: CGFloat
    let least: CGFloat
    let most: CGFloat

    nonisolated var animatableData: CGFloat {
        get { width }
        set { width = newValue }
    }

    func body(content: Content) -> some View {
        content.frame(width: min(most, max(least, width)), alignment: .leading)
    }
}

/// The task page: a narrow strip of lists on the left that slides out to half the screen, and the tasks.
struct TasksView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var store: ParcelStore
    @AppStorage("parcel.tasks.scope") private var saved = ""
    /// Keys of the entries above the lists that the user took out.
    @AppStorage("parcel.tasks.hidden") private var hidden = ""
    @State private var open = false
    @State private var folded = true
    /// `0` when collapsed to the narrow strip, `1` when expanded to half the screen.
    @State private var progress: CGFloat = 0
    @State private var isDragging = false
    /// Locks the task list to its full width while dragging open from rest, so `List` never reflows mid-drag.
    @State private var lockFullListWidth = false
    /// Closing: titles stay on one line until the tasks have their full width back, or a card would grow and shrink.
    @State private var settling = false
    /// The cards' narrow style. Closing, it lasts until there is room for the wide one.
    @State private var compact = false
    /// The sidebar is only as wide as the strip while at rest, or VoiceOver finds its lines under the tasks.
    /// Never changed in an animation: the lines would slide sideways.
    @State private var narrow = true
    @State private var listOpacity: Double = 1
    @State private var live = SidebarMotion()
    @State private var sheet: TaskSheet?
    /// A step just added, for the list to open its project.
    @State private var newStep: UUID?
    @State private var showingBranch = false
    /// Show only tasks with this tag, e.g. 通勤可做 on the way to school.
    @State private var filter: TaskTag?
    let start: (WorkTask) -> Void

    static let strip: CGFloat = 60
    /// Closing: the 大类 fade for this long, then their lines fold away.
    static let foldDelay = 0.09
    private static let sidebarSpring = Spring(duration: 0.30, bounce: 0)

    private var entries: [TaskScope] {
        let hidden = Set(hidden.split(separator: ",").map(String.init))
        return TaskScope.fixed.filter { !hidden.contains($0.key) }
    }

    private func shows(_ entry: TaskScope) -> Binding<Bool> {
        Binding(get: { entries.contains(entry) }, set: { on in
            hidden = TaskScope.fixed.filter { $0 == entry ? !on : !entries.contains($0) }.map(\.key).joined(separator: ",")
        })
    }

    /// What was open last, else the first list.
    private var scope: TaskScope {
        let data = store.data
        if let scope = TaskScope(saved) {
            switch scope {
            case .week, .month, .todo: if entries.contains(scope) { return scope }
            case .list(let id) where data.lists?.contains { $0.id == id } != true: break
            case .category(let name) where data.categories?.contains { $0.name == name } != true: break
            default: return scope
            }
        }
        return data.lists?.first.map { .list($0.id) } ?? .todo
    }

    private var title: String {
        switch scope {
        case .week, .month, .todo: scope.fixedName
        case .list(let id): store.data.lists?.first { $0.id == id }?.name ?? ""
        case .category(let name): name
        }
    }

    var body: some View {
        Group {
            if showingBranch { BranchView() } else { page }
        }
        .navigationTitle(showingBranch ? "分支图" : title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !showingBranch {
                ToolbarItem(placement: .topBarLeading) {
                    Button(open ? "收起列表" : "展开列表", systemImage: "sidebar.left") { setSidebarOpen(!open) }
                        .tint(Orbital.ink)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button(showingBranch ? "清单" : "分支图",
                           systemImage: showingBranch ? "list.bullet" : "point.3.connected.trianglepath.dotted") {
                        showingBranch.toggle()
                    }
                    if !showingBranch {
                        Picker("按标签筛选", selection: $filter) {
                            Text("全部任务").tag(TaskTag?.none)
                            ForEach(TaskTag.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
                        }
                        .pickerStyle(.menu)
                        Menu("左侧显示", systemImage: "sidebar.left") {
                            ForEach(TaskScope.fixed, id: \.self) { Toggle($0.fixedName, isOn: shows($0)) }
                        }
                        .menuActionDismissBehavior(.disabled)
                        if case .category(let name) = scope {
                            Button("大类设置", systemImage: "slider.horizontal.3") { sheet = .category(name, list: nil) }
                        }
                        if case .list(let id) = scope {
                            Button("列表设置", systemImage: "slider.horizontal.3") { sheet = .list(id) }
                        }
                    }
                } label: {
                    Label("更多", systemImage: filter == nil ? "ellipsis.circle" : "tag.fill")
                }
                .tint(Orbital.ink)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("添加", systemImage: "plus") {
                    Button("任务", action: add)
                    Button("行程单", action: addTrip)
                    Button("固定事件") { sheet = .event(FixedEvent()) }
                    Button("导入", systemImage: "square.and.arrow.down") { sheet = .importing }
                }
                .tint(Orbital.ink)
            }
        }
        .onChange(of: store.data.needsFiling, initial: true) { _, needed in
            if needed { store.change(source: .system) { $0.fileCategories() } }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .task(let task):
                if task.trip != nil { TripView(task: task) } else { TaskEditor(task: task, list: openList, added: added) }
            case .category(let name, let list): CategoryEditor(name: name, list: list)
            case .list(let id): ListEditor(id: id)
            case .done: DoneTasksView()
            case .event(let event): EventEditor(event: event)
            case .importing: ImportView()
            }
        }
    }

    private var page: some View {
        GeometryReader { geometry in
            let half = (geometry.size.width / 2).rounded()
            let travel = max(1, half - Self.strip)
            let visualProgress = min(1, max(0, progress))
            let layoutProgress = reduceMotion && !isDragging ? (open ? 1 : 0) : visualProgress
            let width = Self.strip + travel * layoutProgress
            let listWidth = lockFullListWidth ? geometry.size.width - Self.strip : geometry.size.width - width
            HStack(spacing: 0) {
                TaskSidebar(folded: folded, progress: visualProgress, fullWidth: half, scope: scope, entries: entries,
                            select: { saved = $0.key }, toggle: { setSidebarOpen(!open) }, sheet: $sheet)
                    .equatable()
                    .frame(width: narrow ? Self.strip : half, alignment: .leading)
                    .modifier(SidebarWidth(width: width, least: Self.strip, most: half))
                    .clipped()
                    .overlay(alignment: .trailing) { Divider().ignoresSafeArea(edges: .bottom) }
                TaskListView(scope: scope, compact: compact && geometry.size.width - half < 270, oneLine: open || settling, filter: filter, newStep: newStep, clearFilter: { filter = nil },
                             sheet: $sheet, start: start)
                    .equatable()
                    .frame(width: listWidth)
                    .opacity(listOpacity)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .leading)
            .clipped()
            .modifier(SidebarProgressTracker(progress: visualProgress, motion: live))
            .gesture(SidePan(liveProgress: { live.progress }, began: {
                let start = min(1, max(0, live.progress))
                live.dragStart = start
                var snap = Transaction()
                snap.disablesAnimations = true
                withTransaction(snap) {
                    isDragging = true
                    narrow = false
                    lockFullListWidth = !open && start < 0.02
                    progress = start
                    listOpacity = 1
                }
            }, changed: { distance in
                let next = min(1, max(0, live.dragStart + distance / travel))
                var snap = Transaction()
                snap.disablesAnimations = true
                withTransaction(snap) {
                    progress = next
                }
                live.progress = next
                // Unfold or refold nested rows smoothly with hysteresis so holding mid-drag never oscillates.
                if folded && next > 0.42 {
                    withAnimation(reduceMotion ? .easeInOut(duration: 0.18) : .spring(Self.sidebarSpring)) {
                        folded = false
                    }
                } else if !folded && next < 0.28 {
                    withAnimation(reduceMotion ? .easeInOut(duration: 0.18) : .spring(Self.sidebarSpring)) {
                        folded = true
                    }
                }
            }, ended: { velocity in
                let currentWidth = Self.strip + travel * live.progress
                let projected = currentWidth + velocity * 0.18
                let wide = projected > (Self.strip + half) / 2
                setSidebarOpen(wide, velocity: velocity, travel: travel)
            }))
        }
        .background(Color(.systemGroupedBackground))
    }

    /// Opens or closes the sidebar, carrying finger velocity on drag release or fading when Reduce Motion is on.
    private func setSidebarOpen(_ target: Bool, velocity: CGFloat = 0, travel: CGFloat = 1) {
        let changing = open != target || folded != !target
        if reduceMotion {
            var snap = Transaction()
            snap.disablesAnimations = true
            withTransaction(snap) {
                isDragging = false
                lockFullListWidth = false
                open = target
                compact = target
                narrow = !target
                settling = false
                folded = !target
                if changing { listOpacity = 0.25 }
            }
            live.progress = target ? 1 : 0
            withAnimation(.easeInOut(duration: 0.2)) {
                progress = target ? 1 : 0
                listOpacity = 1
            }
            return
        }

        let remaining = (target ? 1 : 0) - live.progress
        let animation: Animation
        if velocity != 0, abs(remaining) > 0.01, travel > 1 {
            // Convert pt/s into unit progress/s over the remaining distance; clamp below critical-damping overshoot.
            let unitVelocity = min(14, max(-6, (velocity / travel) / remaining))
            animation = .interpolatingSpring(Self.sidebarSpring, initialVelocity: Double(unitVelocity))
        } else {
            animation = .spring(Self.sidebarSpring)
        }
        var snap = Transaction()
        snap.disablesAnimations = true
        withTransaction(snap) { narrow = false }
        withAnimation(animation) {
            isDragging = false
            lockFullListWidth = false
            open = target
            settling = !target
            if target {
                folded = false
                compact = true
            }
            progress = target ? 1 : 0
        }
        guard !target else { return }
        // Each step checks that nothing opened or caught the sidebar meanwhile; whoever did takes over.
        Task {
            try? await Task.sleep(for: .seconds(Self.foldDelay))
            guard !open, !isDragging else { return }
            withTransaction(snap) { compact = false }
            if !folded { withAnimation(.spring(Self.sidebarSpring)) { folded = true } }
            try? await Task.sleep(for: .seconds(0.4))
            guard !open, !isDragging, live.progress < 0.01 else { return }
            withTransaction(snap) { narrow = true }
            withAnimation(.easeOut(duration: 0.15)) { settling = false }
        }
    }

    /// The open list, for a 大类 made while adding.
    private var openList: UUID? {
        if !showingBranch, case .list(let id) = scope { id } else { nil }
    }

    /// Adds to the open 大类, or to a list's only one. Otherwise the editor asks: often the name comes first.
    private func add() {
        var name: String?
        if !showingBranch, case .category(let open) = scope { name = open }
        if let openList {
            let inside = (store.data.categories ?? []).filter { $0.listID == openList }
            if inside.count == 1 { name = inside[0].name }
        }
        sheet = .task(store.data.draft(in: name))
    }

    /// In the open 大类, or the first of the open list, so it shows where it was added. Its menu changes that.
    private func addTrip() {
        var trip = WorkTask(category: TaskCategory.unsorted, trip: Trip())
        if case .category(let name) = scope, !showingBranch { trip.category = name }
        else if let first = store.data.categories?.first(where: { $0.listID != nil && $0.listID == openList }) { trip.category = first.name }
        trip.isOptional = store.data.isInWishList(trip.category) ? true : nil
        sheet = .task(trip)
    }

    /// Shows a new step inside its project, and says where a task went that isn't on this page.
    private func added(_ task: WorkTask) {
        let root = task.parentTaskID ?? task.id
        let seen = !showingBranch && store.data.shown(scope).contains { item in
            item.id == root && filter.map { store.data.matches(item, tag: $0) } ?? true
        }
        if !seen { store.notice = "已添加到 " + store.data.place(of: task) }
        else if task.parentTaskID != nil { newStep = task.id }
    }
}

enum TaskSheet: Identifiable {
    case task(WorkTask), category(String?, list: UUID?), list(UUID?), done, event(FixedEvent), importing

    var id: String {
        switch self {
        case .task(let task): task.id.uuidString
        case .category(let name, _): "category-" + (name ?? "")
        case .list(let id): "list-" + (id?.uuidString ?? "")
        case .done: "done"
        case .event(let event): "event-" + event.id.uuidString
        case .importing: "import"
        }
    }
}

/// The tasks of a scope. `Equatable`, so sliding the sidebar only lays it out again.
struct TaskListView: View, Equatable {
    @EnvironmentObject private var store: ParcelStore
    let scope: TaskScope
    /// Next to the open sidebar: one line of title, and a round start button.
    let compact: Bool
    /// No second line of a title and no tags: next to the open sidebar, and while it closes.
    let oneLine: Bool
    let filter: TaskTag?
    let newStep: UUID?
    let clearFilter: () -> Void
    @Binding var sheet: TaskSheet?
    let start: (WorkTask) -> Void
    @State private var expanded: Set<UUID> = []
    @State private var deleting: WorkTask?
    @State private var finishing: WorkTask?

    nonisolated static func == (a: Self, b: Self) -> Bool { a.scope == b.scope && a.compact == b.compact && a.oneLine == b.oneLine && a.filter == b.filter && a.newStep == b.newStep }

    /// Tasks and the steps of open ones, as separate lines, so a task never changes height.
    private struct Line: Identifiable {
        let task: WorkTask
        var project: WorkTask?
        var id: UUID { task.id }
    }

    private var isList: Bool {
        switch scope { case .list, .category: true; default: false }
    }

    private var isWishes: Bool { store.data.wishList.map { scope == .list($0.id) } ?? false }

    private func lines(_ tasks: [WorkTask]) -> [Line] {
        tasks.flatMap { task in
            [Line(task: task)] + (expanded.contains(task.id) ? store.data.steps(of: task).map { Line(task: $0, project: task) } : [])
        }
    }

    var body: some View {
        let tasks = store.data.shown(scope).filter { task in filter.map { store.data.matches(task, tag: $0) } ?? true }
        let lines = lines(tasks)
        List {
            if let filter {
                HStack {
                    Label(compact ? filter.label : "只看「\(filter.label)」", systemImage: "tag.fill").lineLimit(1)
                    Spacer()
                    Button("看全部", action: clearFilter)
                }
                .font(.subheadline)
                .modifier(PlainRow())
            }
            ForEach(lines) { line in
                Group {
                    if let project = line.project { stepLine(line.task, of: project) } else { taskLine(line.task) }
                }
                .moveDisabled(line.project == nil && !isList)
            }
            // Long-press and drag: a task on its page, a step inside its project.
            .onMove { source, destination in move(lines, from: source, to: destination) }
            if tasks.isEmpty { empty.modifier(PlainRow()) }
            if isWishes, !tasks.isEmpty, let wishFooter {
                Text(wishFooter).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 6).modifier(PlainRow())
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 10)
        .contentMargins(.top, 8, for: .scrollContent)
        .contentMargins(.bottom, 40, for: .scrollContent)
        .onChange(of: newStep) { _, id in
            guard let project = store.data.tasks.first(where: { $0.id == id })?.parentTaskID else { return }
            withAnimation { _ = expanded.insert(project) }
        }
        .confirmationDialog(deleting.map { "删除「\($0.title)」？" } ?? "", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { task in
            if store.data.subtasks(of: task).isEmpty {
                Button("删除", role: .destructive) { store.change { $0.removeTask(task.id) } }
            } else {
                Button("连同步骤一起删除", role: .destructive) { store.change { $0.removeTask(task.id, withSubtasks: true) } }
                Button("只删项目，步骤留下", role: .destructive) { store.change { $0.removeTask(task.id) } }
            }
        } message: { task in
            if !store.data.subtasks(of: task).isEmpty { Text("留下的步骤会变成单独的任务。") }
        }
        .confirmationDialog(finishing.map { "「\($0.title)」还有没做完的步骤" } ?? "", isPresented: Binding(
            get: { finishing != nil }, set: { if !$0 { finishing = nil } }), titleVisibility: .visible, presenting: finishing) { task in
            Button("全部算完成") { withAnimation { _ = store.change { $0.setDone(task.id, true) } } }
        }
    }

    @ViewBuilder private var empty: some View {
        if let filter {
            ContentUnavailableView("没有「\(filter.label)」的任务", systemImage: "tag",
                                   description: Text("在任务详情的「更多设置」里可以加标签。"))
        } else {
            switch scope {
            case .list(let id) where store.data.categories?.contains { $0.listID == id } != true: ContentUnavailableView("这个列表还没有大类", systemImage: "tray", description: Text("往右滑出列表，长按一个大类拖到它下面，或者新增一个。"))
            case .week, .month: ContentUnavailableView("\(scope.fixedName)没有安排", systemImage: "sun.max")
            default: ContentUnavailableView("暂无任务", systemImage: "checklist")
            }
        }
    }

    /// Only what the user must know: some of these get deleted.
    private var wishFooter: String? {
        switch store.data.settings.wishExpiryDays {
        case -1: nil
        case 0: "有截止日期的，逾期当天结束时自动删除。"
        case 1: "有截止日期的，逾期第二天结束时自动删除。"
        case 90: "有截止日期的，逾期三个月后自动删除。"
        case let days: "有截止日期的，逾期 \(days) 天后自动删除。"
        }
    }

    private func move(_ lines: [Line], from source: IndexSet, to destination: Int) {
        guard let from = source.first, lines.indices.contains(from) else { return }
        let line = lines[from]
        if let project = line.project {
            guard let first = lines.firstIndex(where: { $0.project?.id == project.id }) else { return }
            let count = lines.filter { $0.project?.id == project.id }.count
            var kept = true
            store.change { kept = $0.moveSteps(of: project, from: [from - first], to: min(count, max(0, destination - first))) }
            if !kept { store.notice = "有前置步骤，只能排在它后面" }
        } else {
            let ids = lines.filter { $0.project == nil }.map(\.id)
            let place = lines[..<destination].filter { $0.project == nil }.count
            store.change { $0.moveTask(line.id, in: ids, to: place) }
        }
    }

    private func colour(of task: WorkTask) -> CategoryColor {
        store.data.settings.color(for: store.data.category(of: task))
    }

    // MARK: Lines

    private func taskLine(_ task: WorkTask) -> some View {
        let done = store.data.isDone(task)
        let type = store.data.type(of: task)
        return Group {
            if task.trip != nil { TripCard(task: task, compact: compact).onTapGesture { edit(task) } } else {
            switch type {
            case .pomodoro: pomodoroRow(task, done: done)
            case .checkIn: checkInRow(task)
            case .count: countRow(task)
            case .saved: savedRow(task)
            }
            }
        }
        .padding(.vertical, 12).padding(.horizontal, compact ? 10 : 14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
        .modifier(Finished(done: done))
        .modifier(PlainRow())
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            editButtons(task)
            if type == .count, task.checks?.isEmpty == false {
                Button("撤回一次", systemImage: "arrow.uturn.backward") { store.change { $0.removeLastCheck(task.id) } }.tint(.gray)
            }
        }
    }

    private func stepLine(_ step: WorkTask, of project: WorkTask) -> some View {
        let done = step.status == .done
        return stepRow(step, done: done)
            .padding(.vertical, 6).padding(.leading, 14).padding(.trailing, compact ? 8 : 12)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
            .overlay(alignment: .leading) {
                Capsule().fill(colour(of: project).accent).frame(width: 3).padding(.vertical, 8).padding(.leading, 5)
            }
            .padding(.leading, compact ? 8 : 20)
            .modifier(Finished(done: done))
            .modifier(PlainRow())
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                editButtons(step)
                Button(done ? "未完成" : "完成", systemImage: done ? "arrow.uturn.backward" : "checkmark") {
                    store.change { $0.setDone(step.id, !done) }
                }
                .tint(done ? .gray : Orbital.mint)
            }
    }

    @ViewBuilder private func editButtons(_ task: WorkTask) -> some View {
        let timing = store.data.active.map { $0.taskID == task.id || store.data.projectID(of: $0.taskID) == task.id } ?? false
        Button("删除", systemImage: "trash") {
            if timing { store.error = "正在计时，先结束再删除" } else { deleting = task }
        }
        .tint(.red)
        Button("编辑", systemImage: "pencil") { edit(task) }.tint(Orbital.orange)
    }

    private func edit(_ task: WorkTask) { sheet = .task(task) }

    /// A step was tapped: straight to its timer.
    private func tapped(_ step: WorkTask, done: Bool) {
        if done { store.notice = "这一步已经做完了" }
        else if store.isBlocked(step) { store.notice = "先做完它前面的步骤" }
        else if store.data.remaining(step) == 0 { store.notice = "预计的番茄用完了，左滑「编辑」可以加" }
        else { start(step) }
    }

    private func circle(_ task: WorkTask, filled: Bool, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: filled ? "checkmark.circle.fill" : "circle")
                .font(.title3).foregroundStyle(colour(of: task).accent)
                .frame(width: 30, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(filled ? .isSelected : [])
    }

    /// Title and a line under it; tapping opens the task.
    private func words<Detail: View>(_ task: WorkTask, @ViewBuilder detail: () -> Detail) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(task.title).font(compact ? .subheadline.weight(.semibold) : .headline).lineLimit(oneLine ? 1 : 2)
            detail()
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { edit(task) }
        .accessibilityAddTraits(.isButton)
    }

    /// Which 大类 a task is from, where the page mixes them.
    private func origin(_ task: WorkTask) -> String { isList ? "" : (task.category ?? TaskCategory.unsorted) + " · " }

    private func pomodoroRow(_ task: WorkTask, done: Bool) -> some View {
        let planned = store.data.plannedPomodoros(for: task)
        let steps = store.data.steps(of: task)
        let progress = store.data.progress(of: task)
        let canStart = !steps.isEmpty ? store.data.currentStep(of: task) != nil
            : store.data.remaining(task) > 0 && !store.isBlocked(task)
        let isOpen = expanded.contains(task.id)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: compact ? 4 : 8) {
                circle(task, filled: done, label: done ? "标成未完成" : "完成") {
                    if !done && steps.contains(where: { $0.status != .done }) { finishing = task }
                    else { withAnimation { _ = store.change { $0.setDone(task.id, !done) } } }
                }
                words(task) {
                    if !oneLine { TagChips(tags: task.sortedTags).transition(.opacity) }
                    if let due = store.data.nextDue(of: task) {
                        // Pieces of their own: the date slides over instead of blending into a longer text.
                        HStack(spacing: 0) {
                            if task.repeats != nil { Image(systemName: "repeat").font(.caption2).padding(.trailing, 3) }
                            if !compact { Text("截止 ").fixedSize().transition(.wideOnly) }
                            Text(due.formatted(.dateTime.month().day().weekday().locale(Locale(identifier: "zh_CN")))).layoutPriority(1)
                            if !compact && !isList { Text(" · " + (task.category ?? TaskCategory.unsorted)).transition(.wideOnly) }
                        }
                        .font(.caption).foregroundStyle(DueUrgency(due: due).color).lineLimit(1)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("截止 " + due.formatted(.dateTime.month().day().weekday().locale(Locale(identifier: "zh_CN")))
                                            + (task.repeats.map { "，" + $0.label(due: task.due ?? due) } ?? ""))
                    } else if !isList {
                        Text(task.category ?? TaskCategory.unsorted).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                if !done {
                    Button { start(task) } label: {
                        ZStack {
                            if !compact {
                                Text("开始").font(.subheadline.weight(.semibold)).padding(.horizontal, 14)
                                    .fixedSize().transition(.wideOnly)
                            }
                            Image(systemName: "play.fill").font(.footnote)
                                .opacity(compact ? 1 : 0).animation(.easeOut(duration: 0.1), value: compact)
                        }
                        .frame(minWidth: 34, minHeight: compact ? 34 : 36)
                        .frame(width: compact ? 34 : nil, height: compact ? 34 : 36)
                        .background(Orbital.orange)
                        .clipShape(RoundedRectangle(cornerRadius: compact ? 17 : 8))
                    }
                    .buttonStyle(.plain).foregroundStyle(.white)
                    .opacity(canStart ? 1 : 0.35).disabled(!canStart)
                    .accessibilityLabel("开始")
                }
            }
            HStack(spacing: 8) {
                Capsule().fill(Orbital.ink.opacity(0.13)).frame(height: 8)
                    .overlay(alignment: .leading) {
                        GeometryReader { Capsule().fill(colour(of: task).accent).frame(width: $0.size.width * progress) }
                    }
                HStack(spacing: 0) {
                    Text("\(store.data.pomodoroCount(for: task)) / \(planned)")
                    if !compact { Text(" 个番茄").transition(.wideOnly) }
                }
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                // Never wraps on the way, or the card would grow and shrink again.
                .lineLimit(1).fixedSize()
            }
            .padding(.leading, compact ? 34 : 38)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("番茄进度")
            .accessibilityValue(progress.formatted(.percent.precision(.fractionLength(0))))
            if !steps.isEmpty {
                Button {
                    // Toggle without animation: rows appear and disappear in place.
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        if isOpen { expanded.remove(task.id) } else { expanded.insert(task.id) }
                    }
                } label: {
                    HStack {
                        Text("步骤 · \(steps.filter { $0.status == .done }.count)/\(steps.count)")
                        Spacer()
                        Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                            .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                    .frame(minHeight: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.leading, compact ? 34 : 38)
                .accessibilityValue(isOpen ? "已展开" : "已收起")
            }
        }
    }

    /// 打卡: tap the circle once a day. No bar, and nothing about days missed.
    private func checkInRow(_ task: WorkTask) -> some View {
        let today = task.isChecked(on: Meals.day(of: .now, calendar: .current))
        return HStack(spacing: compact ? 4 : 8) {
            circle(task, filled: today, label: today ? "取消今天的打卡" : "今天打卡") {
                withAnimation { _ = store.change { $0.toggleCheck(task.id) } }
            }
            .sensoryFeedback(.success, trigger: today) { _, new in new }
            words(task) {
                Text(origin(task) + "这周 \(task.checkCount(in: .weekOfYear)) 次").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private func countRow(_ task: WorkTask) -> some View {
        let last = task.checks?.last.map { date in
            let day = Meals.day(of: date, calendar: .current), today = Meals.day(of: .now, calendar: .current)
            return day == today ? "上次今天" : "上次 " + day.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN")))
        }
        return HStack(spacing: compact ? 4 : 8) {
            words(task) {
                Text(origin(task) + "这个月 \(task.checkCount(in: .month)) 次" + (compact ? "" : last.map { " · " + $0 } ?? ""))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.leading, 6)
            Button { withAnimation { _ = store.change { $0.addCheck(task.id) } } } label: {
                ZStack {
                    if !compact {
                        Text("记一次").font(.subheadline.weight(.semibold)).padding(.horizontal, 14)
                            .fixedSize().transition(.wideOnly)
                    }
                    Image(systemName: "plus").font(.footnote.weight(.bold))
                        .opacity(compact ? 1 : 0).animation(.easeOut(duration: 0.1), value: compact)
                }
                .frame(minWidth: 34, minHeight: compact ? 34 : 36)
                .frame(width: compact ? 34 : nil, height: compact ? 34 : 36)
                .background(Orbital.mint)
                .clipShape(RoundedRectangle(cornerRadius: compact ? 17 : 8))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("记一次")
            .sensoryFeedback(.success, trigger: task.checks?.count ?? 0) { $1 > $0 }
        }
    }

    /// 收藏: opens its description, nothing to time.
    private func savedRow(_ task: WorkTask) -> some View {
        let note = task.notes.split(whereSeparator: \.isNewline).first.map(String.init) ?? "还没写描述"
        return HStack(spacing: 6) {
            words(task) {
                Text(origin(task) + (task.pinned == true ? "要去 · " : "") + note)
                    .font(.caption).foregroundStyle(task.pinned == true ? Orbital.orange : .secondary).lineLimit(1)
            }
            .padding(.leading, 6)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
        }
    }

    /// A step: its title and a progress ring. Tap starts it, swipe left edits or deletes, long-press drags.
    private func stepRow(_ step: WorkTask, done: Bool) -> some View {
        let planned = step.plannedPomodoros(work: store.data.settings.work)
        let progress = store.data.progress(of: step)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(step.title).font(compact ? .subheadline : .body).lineLimit(oneLine ? 1 : 3)
                if !oneLine { TagChips(tags: step.sortedTags).transition(.opacity) }
                if !done && store.isBlocked(step) {
                    Text("等前置步骤").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 3) {
                ZStack {
                    Circle().stroke(Orbital.ink.opacity(0.12), lineWidth: 4)
                    Circle().trim(from: 0, to: progress)
                        .stroke(colour(of: step).accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    if done { Image(systemName: "checkmark").font(.caption2.weight(.bold)) }
                }
                .frame(width: 26, height: 26)
                Text("\(store.data.pomodoroCount(for: step))/\(planned)")
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("番茄进度")
            .accessibilityValue("\(store.data.pomodoroCount(for: step)) / \(planned)")
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture { tapped(step, done: done) }
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("开始这一步的番茄钟")
        .accessibilityAction(named: Text("编辑任务")) { edit(step) }
    }
}

private extension DueUrgency {
    /// Dark enough to read as small text on white.
    var color: Color {
        switch self {
        case .far: Color(red: 0.16, green: 0.55, blue: 0.34)
        case .week: Color(red: 0.72, green: 0.52, blue: 0.0)
        case .soon: Color(red: 0.88, green: 0.20, blue: 0.18)
        case .overdue: Color(red: 0.50, green: 0.08, blue: 0.10)
        }
    }
}

private extension AnyTransition {
    /// Words only the wide card has: gone at once, never on top of what replaces them.
    static var wideOnly: AnyTransition { .asymmetric(insertion: .identity, removal: .opacity.animation(.easeOut(duration: 0.05))) }
}

/// A list row that draws its own card.
private struct PlainRow: ViewModifier {
    func body(content: Content) -> some View {
        content
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 5, leading: 12, bottom: 5, trailing: 12))
    }
}

/// A task's tags as small capsules; nothing when it has none.
private struct TagChips: View {
    let tags: [TaskTag]
    var body: some View {
        if !tags.isEmpty {
            HStack(spacing: 6) {
                ForEach(tags, id: \.self) { tag in
                    Text(tag.label)
                        .font(.caption2)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Orbital.mint.opacity(0.18), in: Capsule())
                        .foregroundStyle(Orbital.ink)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("标签：" + tags.map(\.label).joined(separator: "、"))
        }
    }
}

/// Finished rows are grayed out.
private struct Finished: ViewModifier {
    let done: Bool
    func body(content: Content) -> some View {
        content.grayscale(done ? 1 : 0).opacity(done ? 0.5 : 1)
    }
}

/// Every finished first-level task, newest first, including those gone from the list.
struct DoneTasksView: View {
    @EnvironmentObject private var store: ParcelStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let finished = store.data.tasks.filter { $0.parentTaskID == nil }
            .compactMap { task in store.data.doneAt(task).map { (task, $0) } }
            .sorted { $0.1 > $1.1 }
        NavigationStack {
            List {
                ForEach(finished, id: \.0.id) { task, date in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(task.displayTitle).font(.headline)
                        Text("完成于 \(date.formatted(.dateTime.month().day().hour().minute().locale(Locale(identifier: "zh_CN"))))")
                            .font(.caption).foregroundStyle(.secondary)
                        let steps = store.data.subtasks(of: task)
                        if !steps.isEmpty {
                            Text(steps.map(\.title).joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    .swipeActions {
                        Button("恢复", systemImage: "arrow.uturn.backward") {
                            store.change { $0.setDone(task.id, false) }
                        }
                    }
                }
                if finished.isEmpty {
                    ContentUnavailableView("还没有完成的任务", systemImage: "checkmark.circle")
                }
            }
            .navigationTitle("已完成").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}

/// Opens and closes 更多设置, without animation: the lines appear in place.
struct MoreSettingsButton: View {
    @Binding var open: Bool

    var body: some View {
        Button {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { open.toggle() }
        } label: {
            HStack {
                Text("更多设置").foregroundStyle(Orbital.ink)
                Spacer()
                Image(systemName: open ? "chevron.down" : "chevron.right")
                    .font(.footnote.weight(.semibold)).foregroundStyle(Color.secondary)
            }
            .contentShape(Rectangle())
        }
        .accessibilityValue(open ? "已展开" : "已收起")
    }
}

/// 番茄钟 tasks: estimates, deadline, steps. Opened through `TaskEditor`.
struct FullTaskEditor: View {
    @EnvironmentObject private var store: ParcelStore
    @Environment(\.dismiss) private var dismiss
    @Binding var task: WorkTask
    /// Adding asks where a task goes; opening one shows its notes and keeps that under 更多设置.
    let isNew: Bool
    let addCategory: () -> Void
    let saved: () -> Void
    @State private var delete = false
    @State private var more = false

    private var bufferText: String {
        if task.kind == .chore { return "按预估" }
        let factor = store.data.estimateFactor(for: task).formatted(.number.precision(.fractionLength(0...1)))
        return store.data.isUnfamiliar(task) ? "第一次做 · 预估 × \(factor)" : "预估 × \(factor)"
    }

    private var locked: String? { store.data.lockedCategory(project: task.parentTaskID) }

    private var incomplete: Bool {
        (locked ?? task.category) == nil || task.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("标题", text: $task.title)
                    // Reading and writing notes is what an existing task gets opened for.
                    TextField("备注", text: $task.notes, axis: .vertical).lineLimit(isNew ? 2... : 10...)
                }
                Section {
                    if isNew { placePickers }
                    if store.data.subtasks(of: task).isEmpty {
                        Stepper("预计 \(task.plannedPomodoros(work: store.data.settings.work)) 个番茄", value: Binding(
                            get: { task.plannedPomodoros(work: store.data.settings.work) },
                            set: { task.estimate = $0 * store.data.settings.work }
                        ), in: 1...404)
                    } else {
                        LabeledContent("预计番茄", value: "\(store.data.plannedPomodoros(for: task)) 个（各步骤合计）")
                    }
                    // Steps work to their project's deadline unless given one of their own.
                    OptionalDateField(title: task.parentTaskID == nil ? "截止日期" : "单独的截止日期", date: $task.due,
                                      initial: { WorkTask.endOfDay() })
                    if task.parentTaskID == nil { RepeatPicker(task: $task) }
                } footer: {
                    if isNew { placeNote }
                }
                Section {
                    MoreSettingsButton(open: $more)
                    if more && !isNew { placePickers }
                } footer: {
                    if more && !isNew { placeNote }
                }
                if more {
                    Section {
                        MenuPicker("类型", selection: $task.kind) { ForEach(TaskKind.allCases, id: \.self) { Text($0.rawValue) } }
                        MenuPicker("精力需求", selection: $task.energy) { ForEach(Energy.allCases, id: \.self) { Text($0.rawValue) } }
                        Stepper("优先级 \(task.priority)", value: $task.priority, in: 1...3)
                        OptionalDateField(title: "最早开始", date: $task.earliest)
                        LabeledContent("留时间", value: bufferText)
                        if task.unfamiliar == true {
                            Button("不是第一次做") { task.unfamiliar = nil }
                        }
                    } footer: {
                        Text("留时间：同一大类里有相近的已完成任务时按经验算，没有就按第一次做多留一些。生活类（买菜、做饭）不算专注时间，一次排完。")
                    }
                    Section {
                        ForEach(TaskTag.special, id: \.self) { tag in
                            Toggle(tag.label, isOn: Binding(get: { task.has(tag) }, set: { task.setTag(tag, $0) }))
                        }
                        MenuPicker("地点", selection: Binding(
                            get: { TaskTag.places.first(where: task.has) },
                            set: { place in
                                for other in TaskTag.places { task.setTag(other, false) }
                                if let place { task.setTag(place, true) }
                            })) {
                            Text("不限").tag(TaskTag?.none)
                            ForEach(TaskTag.places, id: \.self) { Text($0.label).tag(Optional($0)) }
                        }
                    } header: {
                        Text("标签（可选）")
                    } footer: {
                        Text("标签只用来在任务页筛选，比如通勤路上只看「通勤可做」，不会改变排程。")
                    }
                }
                if !isNew {
                    Section {
                        // Everything in the 想做 list is optional; to change that, change its 大类.
                        if task.parentTaskID == nil, !store.data.isInWishList(task.category) {
                            Button(task.isOptional == true ? "移到必须做" : "移到想做",
                                   systemImage: task.isOptional == true ? "checklist" : "sparkles") {
                                task.isOptional = task.isOptional == true ? nil : true
                                save()
                            }
                            .disabled(incomplete)
                        }
                        Button("删除任务", role: .destructive) { delete = true }.disabled(store.data.active?.taskID == task.id)
                    }
                }
            }
            .navigationTitle(isNew ? "新建任务" : "任务详情").navigationBarTitleDisplayMode(.inline)
            .onAppear {
                // It can't be saved without a 大类, so don't hide where to pick one.
                if !isNew && (locked ?? task.category) == nil { more = true }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save)
                        .disabled(incomplete)
                }
            }
            .onChange(of: task.due) { old, new in
                if let old, let new { task.repeats?.follow(from: old, to: new) } else if new == nil { task.repeats = nil }
            }
            .confirmationDialog("删除任务？", isPresented: $delete, titleVisibility: .visible) {
                if let due = task.due, let next = task.repeats?.upcoming(after: due, now: .now, calendar: .current)?.due {
                    Button("跳过这次，下次 " + next.formatted(.dateTime.month().day().weekday().locale(Locale(identifier: "zh_CN")))) {
                        if store.change({ $0.skipRepeat(task.id) }) { dismiss() }
                    }
                    Button("删除，以后也不重复", role: .destructive, action: remove)
                } else {
                    Button("删除任务", role: .destructive, action: remove)
                }
            }
        }
    }

    @ViewBuilder private var placePickers: some View {
        if store.data.subtasks(of: task).isEmpty {
            MenuPicker("项目", selection: $task.parentTaskID) {
                Text("无").tag(UUID?.none)
                // A finished project has left the page; a step added to it would be lost there.
                ForEach(store.data.tasks.filter {
                    $0.id == task.parentTaskID || $0.id != task.id && $0.parentTaskID == nil && $0.trip == nil && !store.data.isDone($0)
                }) {
                    Text($0.displayTitle).tag(Optional($0.id))
                }
            }
        }
        // Inside a project the 大类 is the project's; there is nothing to pick.
        if let locked {
            LabeledContent("大类", value: locked)
        } else {
            CategoryPicker(selection: $task.category, add: addCategory)
        }
    }

    @ViewBuilder private var placeNote: some View {
        if store.data.subtasks(of: task).isEmpty {
            Text("选了项目，这件事就是那个项目里的一步，大类跟着项目走。")
        }
    }

    private func save() {
        if let locked { task.category = locked }
        guard task.category != nil else { return }
        if let due = task.due, let rule = task.repeats { task.due = rule.fitted(due) }
        store.data.settle(&task, was: store.data.tasks.first { $0.id == task.id })
        task.estimate = task.plannedPomodoros(work: store.data.settings.work) * store.data.settings.work
        task.completedAt = task.status == .done ? task.completedAt ?? .now : nil
        if let parentID = task.parentTaskID, store.data.active?.taskID == parentID {
            store.error = "请先结束这个项目的计时"
            return
        }
        if store.change({ data in
            if let parentID = task.parentTaskID {
                data.plan.removeAll { $0.taskID == parentID && $0.start >= Date.now }
                data.previousPlan = nil
            }
            let old = data.tasks.first(where: { $0.id == task.id })
            if let index = data.tasks.firstIndex(where: { $0.id == task.id }) { data.tasks[index] = task }
            else { data.tasks.append(task) }
            // Steps follow their project between 必须做 and 想做, and in its 大类.
            for index in data.tasks.indices where data.tasks[index].parentTaskID == task.id {
                data.tasks[index].isOptional = task.isOptional
                data.tasks[index].category = task.category
            }
            let parentNode = task.parentTaskID.flatMap { id in data.nodes.first { $0.taskID == id }?.id }
            if let index = data.nodes.firstIndex(where: { $0.taskID == task.id }) {
                data.nodes[index].title = task.title
                if old?.parentTaskID != task.parentTaskID { data.nodes[index].parentID = parentNode }
            } else {
                let index = data.nodes.count
                data.nodes.append(BranchNode(title: task.title, parentID: parentNode, taskID: task.id,
                                             x: 100 + Double(index % 3) * 170, y: 60 + Double(index / 3) * 100))
            }
        }) { saved(); dismiss() }
    }

    private func remove() {
        if store.change({ $0.removeTask(task.id) }) { dismiss() }
    }
}

import SwiftUI

/// The task page: a narrow strip of lists on the left that slides out to half the screen, and the tasks.
struct TasksView: View {
    @EnvironmentObject private var store: ParcelStore
    @AppStorage("parcel.tasks.scope") private var saved = ""
    @State private var open = false
    /// The sidebar's width under the finger.
    @State private var dragged: CGFloat?
    @State private var sheet: TaskSheet?
    @State private var showingBranch = false
    /// Show only tasks with this tag, e.g. 通勤可做 on the way to school.
    @State private var filter: TaskTag?
    let start: (WorkTask) -> Void

    static let strip: CGFloat = 60

    /// What was open last, else the first list.
    private var scope: TaskScope {
        let data = store.data
        if let scope = TaskScope(saved) {
            switch scope {
            case .list(let id) where data.lists?.contains { $0.id == id } != true: break
            case .category(let name) where data.categories?.contains { $0.name == name } != true: break
            default: return scope
            }
        }
        return data.lists?.first.map { .list($0.id) } ?? .all
    }

    private var title: String {
        switch scope {
        case .today: "今天"
        case .due: "有截止的"
        case .all: "全部"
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
                    Button(open ? "收起列表" : "展开列表", systemImage: "sidebar.left") { withAnimation(.snappy) { open.toggle() } }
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
                        if case .list(let id) = scope {
                            Button("列表设置", systemImage: "slider.horizontal.3") { sheet = .list(id) }
                        }
                    }
                } label: {
                    Label("更多", systemImage: filter == nil ? "ellipsis.circle" : "tag.fill")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("新建任务", systemImage: "plus", action: add)
            }
        }
        .onChange(of: store.data.needsFiling, initial: true) { _, needed in
            if needed { store.change(source: .system) { $0.fileCategories() } }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .task(let task): TaskEditor(task: task)
            case .light(let task): LightTaskEditor(task: task)
            case .category(let name, let list): CategoryEditor(name: name, list: list)
            case .list(let id): ListEditor(id: id)
            case .done: DoneTasksView()
            }
        }
    }

    private var page: some View {
        GeometryReader { geometry in
            let half = (geometry.size.width / 2).rounded()
            let width = dragged ?? (open ? half : Self.strip)
            HStack(spacing: 0) {
                TaskSidebar(slim: width < 112, scope: scope, select: { saved = $0.key }, sheet: $sheet)
                    .equatable()
                    .frame(width: width < 112 ? Self.strip : half, alignment: .leading)
                    .frame(width: width, alignment: .leading)
                    .clipped()
                TaskListView(scope: scope, compact: geometry.size.width - width < 270, filter: filter, clearFilter: { filter = nil },
                             sheet: $sheet, start: start)
                    .equatable()
            }
            .gesture(SidePan(isOpen: open) { distance in
                dragged = min(half, max(Self.strip, (open ? half : Self.strip) + distance))
            } ended: { velocity in
                let wide = abs(velocity) > 200 ? velocity > 0 : width > (Self.strip + half) / 2
                withAnimation(.snappy) { open = wide; dragged = nil }
            })
        }
        .background(Orbital.paper)
    }

    /// Adds to the open 大类, or the first one of the open list.
    private func add() {
        var category: String?
        switch scope {
        case .category(let name): category = name
        case .list(let id): category = store.data.categories?.first { $0.listID == id }?.name
        default: break
        }
        sheet = store.data.newTask(in: category)
    }
}

enum TaskSheet: Identifiable {
    case task(WorkTask), light(WorkTask), category(String?, list: UUID?), list(UUID?), done

    var id: String {
        switch self {
        case .task(let task), .light(let task): task.id.uuidString
        case .category(let name, _): "category-" + (name ?? "")
        case .list(let id): "list-" + (id?.uuidString ?? "")
        case .done: "done"
        }
    }
}

extension ParcelData {
    /// The editor for a task: only 番茄钟 tasks need estimates and steps.
    func editor(for task: WorkTask) -> TaskSheet { type(of: task) == .pomodoro ? .task(task) : .light(task) }

    /// `optional`: added from the 想做 list, whatever the 大类.
    func newTask(in category: String?, optional: Bool = false) -> TaskSheet {
        let wish = optional || category.map(isInWishList) == true
        if let category, info(category).type != .pomodoro || wish && !isInWishList(category) {
            return .light(WorkTask(category: category, estimate: 2 * settings.work, isOptional: wish ? true : nil, kind: .chore))
        }
        // 想做 past its deadline gets deleted, so it starts without one.
        return .task(WorkTask(category: category, isOptional: wish ? true : nil, due: wish ? nil : WorkTask.endOfDay()))
    }
}

/// The tasks of a scope. `Equatable`, so sliding the sidebar only lays it out again.
struct TaskListView: View, Equatable {
    @EnvironmentObject private var store: ParcelStore
    let scope: TaskScope
    /// Next to the open sidebar: one line of title, and a round start button.
    let compact: Bool
    let filter: TaskTag?
    let clearFilter: () -> Void
    @Binding var sheet: TaskSheet?
    let start: (WorkTask) -> Void
    @State private var expanded: Set<UUID> = []
    @State private var deleting: WorkTask?
    @State private var finishing: WorkTask?

    nonisolated static func == (a: Self, b: Self) -> Bool { a.scope == b.scope && a.compact == b.compact && a.filter == b.filter }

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
        let sections = store.data.sections(scope).map { section in
            TaskSection(category: section.category, tasks: section.tasks.filter { task in filter.map { store.data.matches(task, tag: $0) } ?? true })
        }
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
            ForEach(sections, id: \.category) { section in
                if let category = section.category { header(category) }
                let lines = lines(section.tasks)
                ForEach(lines) { line in
                    Group {
                        if let project = line.project { stepLine(line.task, of: project) } else { taskLine(line.task) }
                    }
                    .moveDisabled(line.project == nil && !isList)
                }
                // Long-press and drag: a task inside its 大类, a step inside its project.
                .onMove { source, destination in move(lines, from: source, to: destination) }
                if section.category != nil && section.tasks.isEmpty {
                    Text("还是空的").font(.subheadline).foregroundStyle(.secondary).padding(.leading, 6).modifier(PlainRow())
                }
            }
            if sections.allSatisfy({ $0.category == nil && $0.tasks.isEmpty }) { empty.modifier(PlainRow()) }
            if isWishes {
                Text(wishFooter).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 6).modifier(PlainRow())
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 10)
        .contentMargins(.bottom, 40, for: .scrollContent)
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
            case .list: ContentUnavailableView("这个列表还没有大类", systemImage: "tray", description: Text("往右滑出列表，长按一个大类拖到它下面，或者新增一个。"))
            case .today: ContentUnavailableView("今天没有安排", systemImage: "sun.max")
            case .due: ContentUnavailableView("没有带截止日期的任务", systemImage: "calendar")
            default: ContentUnavailableView("暂无任务", systemImage: "checklist")
            }
        }
    }

    private func header(_ name: String) -> some View {
        let info = store.data.info(name)
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                if case .category = scope { Text(info.type.label).font(.headline) } else { Text(name).font(.headline) }
                Text(info.type.repeats ? info.type.label : info.planned ? "计入安排" : "不计入安排")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            Button { sheet = store.data.newTask(in: name, optional: isWishes) } label: {
                Image(systemName: "plus").frame(width: 36, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("在\(name)里新建")
            Button { sheet = .category(name, list: nil) } label: {
                Image(systemName: "ellipsis").frame(width: 36, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("\(name)的设置")
        }
        .buttonStyle(.plain)
        .padding(.leading, 6)
        .modifier(PlainRow())
    }

    private var wishFooter: String {
        let settings = store.data.settings
        let expiry = switch settings.wishExpiryDays {
        case -1: "有截止日期的，逾期后不会自动删除。"
        case 0: "有截止日期的，逾期当天结束时自动删除。"
        case 1: "有截止日期的，逾期第二天结束时自动删除。"
        default: "有截止日期的，逾期 \(settings.wishExpiryDays) 天后自动删除。"
        }
        return "计入安排的，每天 \(Self.clock(settings.wishFrom))–\(Self.clock(settings.wishUntil)) 排进日程；必须做的截止时间紧张时先让给必须做。" + expiry + "不计入安排的一直留着。"
    }

    static func clock(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60 % 24, minutes % 60) }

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
            switch type {
            case .pomodoro: pomodoroRow(task, done: done)
            case .checkIn: checkInRow(task)
            case .count: countRow(task)
            case .saved: savedRow(task)
            }
        }
        .padding(.vertical, 8).padding(.horizontal, compact ? 8 : 12)
        .background(.white, in: RoundedRectangle(cornerRadius: 18))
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
            .background(.white, in: RoundedRectangle(cornerRadius: 12))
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

    private func edit(_ task: WorkTask) { sheet = store.data.editor(for: task) }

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
            Text(task.title).font(compact ? .subheadline.weight(.semibold) : .headline).lineLimit(compact ? 1 : 2)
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
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: compact ? 4 : 8) {
                circle(task, filled: done, label: done ? "标成未完成" : "完成") {
                    if !done && steps.contains(where: { $0.status != .done }) { finishing = task }
                    else { withAnimation { _ = store.change { $0.setDone(task.id, !done) } } }
                }
                words(task) {
                    if !compact { TagChips(tags: task.sortedTags) }
                    if let due = store.data.nextDue(of: task) {
                        Text((compact ? "" : "截止 ") + due.formatted(.dateTime.month().day().weekday().locale(Locale(identifier: "zh_CN"))) + (compact || isList ? "" : " · " + (task.category ?? TaskCategory.unsorted)))
                            .font(.caption).foregroundStyle(DueUrgency(due: due).color).lineLimit(1)
                    } else if !isList {
                        Text(task.category ?? TaskCategory.unsorted).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                if !done {
                    Button { start(task) } label: {
                        if compact {
                            Image(systemName: "play.fill").font(.footnote).frame(width: 34, height: 34)
                                .background(Orbital.orange, in: Circle())
                        } else {
                            Text("开始").font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(height: 36)
                                .background(Orbital.orange, in: Capsule())
                        }
                    }
                    .buttonStyle(.plain).foregroundStyle(.white)
                    .opacity(canStart ? 1 : 0.35).disabled(!canStart)
                    .accessibilityLabel("开始")
                }
            }
            HStack(spacing: 8) {
                Capsule().fill(Orbital.ink.opacity(0.13)).frame(height: 6)
                    .overlay(alignment: .leading) {
                        GeometryReader { Capsule().fill(colour(of: task).accent).frame(width: $0.size.width * progress) }
                    }
                Text(compact ? "\(store.data.pomodoroCount(for: task))/\(planned)" : "\(store.data.pomodoroCount(for: task)) / \(planned) 个番茄")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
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
                if compact {
                    Image(systemName: "plus").font(.footnote.weight(.bold)).frame(width: 34, height: 34).background(Orbital.mint, in: Circle())
                } else {
                    Text("记一次").font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(height: 36)
                        .background(Orbital.mint, in: Capsule())
                }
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
                Text(step.title).font(compact ? .subheadline : .body).lineLimit(compact ? 1 : 3)
                if !compact { TagChips(tags: step.sortedTags) }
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

/// A list row that draws its own card.
private struct PlainRow: ViewModifier {
    func body(content: Content) -> some View {
        content
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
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

struct TaskEditor: View {
    @EnvironmentObject private var store: ParcelStore
    @Environment(\.dismiss) private var dismiss
    @State var task: WorkTask
    @State private var delete = false
    @State private var addingCategory = false
    @State private var newCategory = ""
    @State private var more = false
    /// The deadline a new task starts out with, taken off while it is a step: steps follow their project's.
    @State private var droppedDue: Date?

    private var bufferText: String {
        if task.kind == .chore { return "按预估" }
        let factor = store.data.estimateFactor(for: task).formatted(.number.precision(.fractionLength(0...1)))
        return store.data.isUnfamiliar(task) ? "第一次做 · 预估 × \(factor)" : "预估 × \(factor)"
    }

    private var locked: String? { store.data.lockedCategory(project: task.parentTaskID) }

    private var incomplete: Bool {
        (locked ?? task.category) == nil || task.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var categories: [String] {
        let custom = Set(store.data.tasks.compactMap(\.category) + (store.data.categories ?? []).map(\.name) + [task.category].compactMap { $0 })
            .subtracting(TaskCategory.defaults)
        return TaskCategory.defaults + custom.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("标题", text: $task.title)
                    if store.data.subtasks(of: task).isEmpty {
                        Picker("项目", selection: $task.parentTaskID) {
                            Text("无").tag(UUID?.none)
                            ForEach(store.data.tasks.filter { $0.id != task.id && $0.parentTaskID == nil }) {
                                Text($0.displayTitle).tag(Optional($0.id))
                            }
                        }
                    }
                    // Inside a project the 大类 is the project's; there is nothing to pick.
                    if let locked {
                        LabeledContent("大类", value: locked)
                    } else {
                        Picker("大类", selection: $task.category) {
                            Text("请选择").tag(String?.none)
                            ForEach(categories, id: \.self) { Text($0).tag(Optional($0)) }
                        }
                        Button("新增大类", systemImage: "plus") {
                            newCategory = ""
                            addingCategory = true
                        }
                    }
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
                } footer: {
                    if store.data.subtasks(of: task).isEmpty {
                        Text("选了项目，这件事就是那个项目里的一步，大类跟着项目走。")
                    }
                }
                Section {
                    Button {
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) { more.toggle() }
                    } label: {
                        HStack {
                            Text("更多设置").foregroundStyle(Orbital.ink)
                            Spacer()
                            Image(systemName: more ? "chevron.down" : "chevron.right")
                                .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    if more {
                        Picker("类型", selection: $task.kind) { ForEach(TaskKind.allCases, id: \.self) { Text($0.rawValue) } }
                        Picker("精力需求", selection: $task.energy) { ForEach(Energy.allCases, id: \.self) { Text($0.rawValue) } }
                        Stepper("优先级 \(task.priority)", value: $task.priority, in: 1...3)
                        OptionalDateField(title: "最早开始", date: $task.earliest)
                        LabeledContent("留时间", value: bufferText)
                        if task.unfamiliar == true {
                            Button("不是第一次做") { task.unfamiliar = nil }
                        }
                    }
                } footer: {
                    if more {
                        Text("留时间：同一大类里有相近的已完成任务时按经验算，没有就按第一次做多留一些。生活类（买菜、做饭）不算专注时间，一次排完。")
                    }
                }
                if more {
                    Section {
                        ForEach(TaskTag.special, id: \.self) { tag in
                            Toggle(tag.label, isOn: Binding(get: { task.has(tag) }, set: { task.setTag(tag, $0) }))
                        }
                        Picker("地点", selection: Binding(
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
                    Section("备注") {
                        TextField("备注", text: $task.notes, axis: .vertical)
                    }
                }
                if store.data.tasks.contains(where: { $0.id == task.id }) {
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
            .navigationTitle("任务详情").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save)
                        .disabled(incomplete)
                }
            }
            .onChange(of: task.parentTaskID) { _, project in
                guard !store.data.tasks.contains(where: { $0.id == task.id }) else { return }
                if project != nil, task.due == WorkTask.endOfDay(task.createdAt) { droppedDue = task.due; task.due = nil }
                else if project == nil, task.due == nil, let due = droppedDue { task.due = due; droppedDue = nil }
            }
            .alert("新增大类", isPresented: $addingCategory) {
                TextField("大类名称", text: $newCategory)
                Button("取消", role: .cancel) {}
                Button("添加") {
                    let name = newCategory.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty { task.category = name }
                }
            }
            .confirmationDialog("删除任务？", isPresented: $delete, titleVisibility: .visible) {
                Button("删除任务", role: .destructive, action: remove)
            }
        }
    }

    private func save() {
        if let locked { task.category = locked }
        guard task.category != nil else { return }
        task.isOptional = store.data.optional(for: task, was: store.data.tasks.first { $0.id == task.id })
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
        }) { dismiss() }
    }

    private func remove() {
        if store.change({ $0.removeTask(task.id) }) { dismiss() }
    }
}

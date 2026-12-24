import SwiftUI

struct TasksView: View {
    @EnvironmentObject private var store: ParcelStore
    @State private var draft: WorkTask?
    @State private var expanded: Set<UUID> = []
    @State private var mode = Mode.must
    /// 必须做 can also be seen as a branch map; 想做 is only a list.
    @State private var showingBranch = false
    @State private var showingDone = false
    /// Show only tasks with this tag, e.g. 通勤可做 on the way to school.
    @State private var filter: TaskTag?
    @State private var deleting: WorkTask?
    let start: (WorkTask) -> Void

    /// 必须做 and 想做 (optional tasks) are two lists of the same cards.
    private enum Mode: String, CaseIterable { case must = "必须做", wish = "想做" }

    private var branch: Bool { mode == .must && showingBranch }

    private var sortedTasks: [WorkTask] {
        let calendar = Calendar.current
        return store.data.tasks.sorted { a, b in
            let dayA = a.due.map { calendar.startOfDay(for: $0) } ?? .distantFuture
            let dayB = b.due.map { calendar.startOfDay(for: $0) } ?? .distantFuture
            if dayA != dayB { return dayA < dayB }
            return a.estimate > b.estimate
        }
    }

    var body: some View {
        Group {
            if branch { BranchView() } else { list(wishes: mode == .wish) }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !branch {
                ToolbarItem(placement: .topBarLeading) {
                    Button("已完成", systemImage: "clock.arrow.circlepath") { showingDone = true }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Picker("按标签筛选", selection: $filter) {
                            Text("全部任务").tag(TaskTag?.none)
                            ForEach(TaskTag.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
                        }
                    } label: {
                        Label("按标签筛选", systemImage: filter == nil ? "tag" : "tag.fill")
                    }
                }
            }
            ToolbarItem(placement: .principal) {
                Picker("视图", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .frame(width: 180)
            }
            if mode == .must {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(showingBranch ? "清单" : "分支图",
                           systemImage: showingBranch ? "list.bullet" : "point.3.connected.trianglepath.dotted") {
                        showingBranch.toggle()
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("新建任务", systemImage: "plus") {
                    // 想做 past its deadline gets deleted, so it starts without one.
                    draft = mode == .wish ? WorkTask(isOptional: true) : WorkTask(due: WorkTask.endOfDay())
                }
            }
        }
        .sheet(item: $draft) { TaskEditor(task: $0) }
        .sheet(isPresented: $showingDone) { DoneTasksView() }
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
    }

    private func list(wishes: Bool) -> some View {
        // Finished tasks sink to the bottom in gray and leave the list a day later (see 已完成).
        let now = Date()
        let roots = sortedTasks.filter { task in
            task.parentTaskID == nil && (task.isOptional == true) == wishes
                && filter.map { store.data.matches(task, tag: $0) } ?? true
        }
        let open = roots.filter { !store.data.isDone($0) }
        let finished = roots.compactMap { task in store.data.doneAt(task).map { (task, $0) } }
            .filter { now.timeIntervalSince($0.1) < 86400 }
            .sorted { $0.1 > $1.1 }.map(\.0)
        return List {
            if let filter {
                HStack {
                    Label("只看「\(filter.label)」", systemImage: "tag.fill").font(.subheadline)
                    Spacer()
                    Button("看全部") { self.filter = nil }.font(.subheadline)
                }
                .listRowBackground(Color.clear)
            }
            ForEach(open + finished) { task in
                let steps = store.data.steps(of: task)
                let isOpen = expanded.contains(task.id)
                let done = store.data.isDone(task)
                VStack(alignment: .leading, spacing: 12) {
                    taskRow(task, done: done)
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
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue(isOpen ? "已展开" : "已收起")
                    }
                }
                .padding(.vertical, 4)
                .modifier(Finished(done: done))
                .swipeActions(edge: .leading) { doneButton(task, done: done) }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) { editButtons(task) }
                // Subtasks are list rows of their own, so the parent row never changes height.
                if isOpen {
                    ForEach(steps) { step in
                        stepRow(step, done: step.status == .done)
                            .padding(.leading, 16)
                            .overlay(alignment: .leading) {
                                Rectangle().fill(colour(of: task).accent).frame(width: 3).padding(.vertical, 2)
                            }
                            .modifier(Finished(done: step.status == .done))
                            .swipeActions(edge: .leading) { doneButton(step, done: step.status == .done) }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) { editButtons(step) }
                    }
                    // Long-press a step and drag it to another place.
                    .onMove { source, destination in
                        var kept = true
                        store.change { kept = $0.moveSteps(of: task, from: source, to: destination) }
                        if !kept { store.notice = "有前置步骤，只能排在它后面" }
                    }
                }
            }
            if open.isEmpty && finished.isEmpty {
                if let filter {
                    ContentUnavailableView("没有「\(filter.label)」的任务", systemImage: "tag",
                                           description: Text("在任务详情的「更多设置」里可以加标签。"))
                } else if wishes {
                    ContentUnavailableView("还没有想做的事", systemImage: "sparkles",
                                           description: Text("想看的电影、想画的画、想去的地方，都可以放这里。每天 \(Self.clock(store.data.settings.wishFrom))–\(Self.clock(store.data.settings.wishUntil)) 排进日程。"))
                } else {
                    ContentUnavailableView("暂无任务", systemImage: "checklist")
                }
            }
            if wishes && !open.isEmpty {
                Text(wishFooter).font(.caption).foregroundStyle(.secondary).listRowBackground(Color.clear)
            }
        }
    }

    private var wishFooter: String {
        let settings = store.data.settings
        let expiry = switch settings.wishExpiryDays {
        case -1: "逾期后不会自动删除。"
        case 0: "逾期当天结束时自动删除。"
        case 1: "逾期第二天结束时自动删除。"
        default: "逾期 \(settings.wishExpiryDays) 天后自动删除。"
        }
        return "每天 \(Self.clock(settings.wishFrom))–\(Self.clock(settings.wishUntil)) 排进日程；必须做的截止时间紧张时先让给必须做。" + expiry
    }

    private func colour(of task: WorkTask) -> CategoryColor {
        store.data.settings.color(for: store.data.category(of: task))
    }

    static func clock(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60 % 24, minutes % 60) }

    private func doneButton(_ task: WorkTask, done: Bool) -> some View {
        Button(done ? "未完成" : "完成", systemImage: done ? "arrow.uturn.backward" : "checkmark") {
            store.change { $0.setDone(task.id, !done) }
        }
        .tint(done ? .gray : Orbital.mint)
    }

    @ViewBuilder private func editButtons(_ task: WorkTask) -> some View {
        let timing = store.data.active.map { $0.taskID == task.id || store.data.projectID(of: $0.taskID) == task.id } ?? false
        Button("删除", systemImage: "trash") {
            if timing { store.error = "正在计时，先结束再删除" } else { deleting = task }
        }
        .tint(.red)
        Button("编辑", systemImage: "pencil") { draft = task }.tint(Orbital.orange)
    }

    /// A step was tapped: straight to its timer.
    private func tapped(_ step: WorkTask, done: Bool) {
        if done { store.notice = "这一步已经做完了" }
        else if store.isBlocked(step) { store.notice = "先做完它前面的步骤" }
        else if store.data.remaining(step) == 0 { store.notice = "预计的番茄用完了，左滑「编辑」可以加" }
        else { start(step) }
    }

    /// A first-level task: progress bar over all its steps, and the one start button.
    private func taskRow(_ task: WorkTask, done: Bool) -> some View {
        let planned = store.data.plannedPomodoros(for: task)
        let hasSteps = !store.data.subtasks(of: task).isEmpty
        let canStart = hasSteps ? store.data.currentStep(of: task) != nil
            : store.data.remaining(task) > 0 && !store.isBlocked(task)
        return HStack {
            VStack(alignment: .leading, spacing: 6) {
                let progress = store.data.progress(of: task)
                Text(task.displayTitle).font(.headline)
                TagChips(tags: task.sortedTags)
                if let due = task.due {
                    Text("截止 \(due.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_CN"))))")
                        .font(.caption).foregroundStyle(DueUrgency(due: due).color)
                }
                GeometryReader { geometry in
                    Capsule().fill(Orbital.ink.opacity(0.13))
                        .overlay(alignment: .leading) {
                            Capsule().fill(colour(of: task).accent).frame(width: geometry.size.width * progress)
                        }
                }
                    .frame(height: 8)
                    .accessibilityElement()
                    .accessibilityValue(progress.formatted(.percent.precision(.fractionLength(0))))
                    .accessibilityLabel("番茄进度")
                Text("\(store.data.pomodoroCount(for: task)) / \(planned) 个番茄")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { draft = task }
            .accessibilityAction(named: Text("编辑任务")) { draft = task }
            if done {
                Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.secondary)
                    .accessibilityLabel("已完成")
            } else {
                Button("开始") { start(task) }
                    .buttonStyle(.borderedProminent).tint(Orbital.orange).foregroundStyle(.white)
                    .disabled(!canStart)
            }
        }
    }

    /// A step: its title and a progress ring. Tap starts it, swipe left edits or deletes, long-press drags.
    private func stepRow(_ step: WorkTask, done: Bool) -> some View {
        let planned = step.plannedPomodoros(work: store.data.settings.work)
        let progress = store.data.progress(of: step)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(step.title).font(.body)
                TagChips(tags: step.sortedTags)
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
        .accessibilityAction(named: Text("编辑任务")) { draft = step }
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
        let custom = Set(store.data.tasks.compactMap(\.category) + [task.category].compactMap { $0 })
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
                        if task.parentTaskID == nil {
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

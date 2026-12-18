import SwiftUI

struct TasksView: View {
    @EnvironmentObject private var store: ParcelStore
    @State private var draft: WorkTask?
    @State private var expanded: Set<UUID> = []
    let start: (WorkTask) -> Void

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
        List {
            NavigationLink("Branch", destination: BranchView())
                .listRowBackground(Orbital.mint)
            ForEach(sortedTasks.filter { $0.parentTaskID == nil }) { task in
                let children = sortedTasks.filter { $0.parentTaskID == task.id }
                VStack(alignment: .leading, spacing: 12) {
                    taskRow(task, isGroup: !children.isEmpty)
                    if !children.isEmpty {
                        DisclosureGroup(
                            "二级任务 · \(children.count)",
                            isExpanded: Binding(get: { expanded.contains(task.id) }, set: {
                                if $0 { expanded.insert(task.id) } else { expanded.remove(task.id) }
                            })
                        ) {
                            ForEach(children) { child in
                                Divider().padding(.vertical, 5)
                                taskRow(child, isGroup: false)
                            }
                        }.font(.subheadline)
                    }
                }.padding(.vertical, 4)
            }
            if store.data.tasks.isEmpty {
                ContentUnavailableView("暂无任务", systemImage: "checklist")
            }
        }
        .navigationTitle("任务")
        .toolbar { Button("新建任务", systemImage: "plus") { draft = WorkTask() } }
        .sheet(item: $draft) { TaskEditor(task: $0) }
    }

    private func taskRow(_ task: WorkTask, isGroup: Bool) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                let progress = min(1, Double(store.data.workedSeconds(for: task)) / Double(task.estimate * 60))
                Text(task.displayTitle).font(.headline)
                if let due = task.due {
                    Text("截止 \(due.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_CN"))))")
                        .font(.caption).foregroundStyle(due < .now ? Color(red: 0.67, green: 0.27, blue: 0.12) : Color(white: 0.55))
                }
                GeometryReader { geometry in
                    Capsule().fill(Orbital.ink.opacity(0.13))
                        .overlay(alignment: .leading) {
                            Capsule().fill(Orbital.mint).frame(width: geometry.size.width * progress)
                        }
                }
                    .frame(height: 8)
                    .accessibilityElement()
                    .accessibilityValue(progress.formatted(.percent.precision(.fractionLength(0))))
                    .accessibilityLabel("番茄进度")
                Text("\(store.data.pomodoroCount(for: task)) / \(task.plannedPomodoros) 个番茄")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onLongPressGesture { draft = task }
            .accessibilityAction(named: Text("编辑任务")) { draft = task }
            if !isGroup {
                Button("开始") { start(task) }
                    .buttonStyle(.borderedProminent).tint(Orbital.orange).foregroundStyle(.white)
                    .disabled(store.data.remaining(task) == 0 || store.isBlocked(task))
            }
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

    private var categories: [String] {
        let custom = Set(store.data.tasks.compactMap(\.category) + [task.category].compactMap { $0 })
            .subtracting(TaskCategory.defaults)
        return TaskCategory.defaults + custom.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("标题", text: $task.title)
                Picker("大类（必选）", selection: $task.category) {
                    Text("请选择").tag(String?.none)
                    ForEach(categories, id: \.self) { Text($0).tag(Optional($0)) }
                }
                Button("新增大类", systemImage: "plus") {
                    newCategory = ""
                    addingCategory = true
                }
                if store.data.subtasks(of: task).isEmpty {
                    Picker("所属一级任务", selection: $task.parentTaskID) {
                        Text("无（一级任务）").tag(UUID?.none)
                        ForEach(store.data.tasks.filter { $0.id != task.id && $0.parentTaskID == nil }) {
                            Text($0.displayTitle).tag(Optional($0.id))
                        }
                    }
                }
                Picker("项目", selection: $task.projectID) {
                    Text("无").tag(UUID?.none)
                    ForEach(store.data.nodes.filter { $0.taskID == nil }) { Text($0.title).tag(Optional($0.id)) }
                }
                Picker("状态", selection: $task.status) {
                    ForEach(TaskStatus.allCases, id: \.self) { Text($0.rawValue) }
                }
                Toggle("可选任务", isOn: Binding(get: { task.isOptional ?? false }, set: { task.isOptional = $0 }))
                Stepper("优先级 \(task.priority)", value: $task.priority, in: 1...3)
                Stepper("预计 \(task.plannedPomodoros) 个番茄", value: Binding(
                    get: { task.plannedPomodoros },
                    set: { task.estimate = $0 * 25 }
                ), in: 1...404)
                Stepper("每段 \(task.segment) 分钟", value: $task.segment, in: 1...180)
                Picker("精力需求", selection: $task.energy) { ForEach(Energy.allCases, id: \.self) { Text($0.rawValue) } }
                Picker("类型", selection: $task.kind) { ForEach(TaskKind.allCases, id: \.self) { Text($0.rawValue) } }
                OptionalDateField(title: "最早开始", date: $task.earliest)
                OptionalDateField(title: "截止日期", date: $task.due)
                TextField("备注", text: $task.notes, axis: .vertical)
                Section("前置依赖") {
                    ForEach(store.data.tasks.filter { $0.id != task.id && $0.id != task.parentTaskID && store.data.subtasks(of: $0).isEmpty }) { candidate in
                        Toggle(candidate.displayTitle, isOn: Binding(get: { task.dependencies.contains(candidate.id) }, set: {
                            if $0 { task.dependencies.insert(candidate.id) }
                            else { task.dependencies.remove(candidate.id) }
                        }))
                    }
                }
                if store.data.tasks.contains(where: { $0.id == task.id }) {
                    Button("删除任务", role: .destructive) { delete = true }.disabled(store.data.active?.taskID == task.id)
                }
            }
            .navigationTitle("任务详情").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save)
                        .disabled(task.category == nil || task.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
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
        guard task.category != nil else { return }
        task.estimate = task.plannedPomodoros * 25
        task.completedAt = task.status == .done ? task.completedAt ?? .now : nil
        if let parentID = task.parentTaskID, store.data.active?.taskID == parentID {
            store.error = "请先结束一级任务的计时"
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
            if let index = data.nodes.firstIndex(where: { $0.taskID == task.id }) {
                data.nodes[index].title = task.title
                if old?.projectID != task.projectID { data.nodes[index].parentID = task.projectID }
            } else {
                let index = data.nodes.count
                data.nodes.append(BranchNode(title: task.title, parentID: task.projectID, taskID: task.id,
                                             x: 100 + Double(index % 3) * 170, y: 60 + Double(index / 3) * 100))
            }
        }) { dismiss() }
    }

    private func remove() {
        if store.change({ data in
            data.tasks.removeAll { $0.id == task.id }
            for index in data.tasks.indices where data.tasks[index].parentTaskID == task.id {
                data.tasks[index].parentTaskID = nil
            }
            for index in data.tasks.indices { data.tasks[index].dependencies.remove(task.id) }
            data.plan.removeAll { $0.taskID == task.id }
            data.previousPlan = nil
            if let node = data.nodes.first(where: { $0.taskID == task.id }) {
                for index in data.nodes.indices where data.nodes[index].parentID == node.id {
                    data.nodes[index].parentID = node.parentID
                }
                data.nodes.removeAll { $0.id == node.id }
            }
        }) { dismiss() }
    }
}

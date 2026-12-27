import SwiftUI

/// Adds a task or opens one. The form goes by the type of its 大类; while adding, it changes along with the 大类.
struct TaskEditor: View {
    @EnvironmentObject private var store: ParcelStore
    @State var task: WorkTask
    /// Where a 大类 made here goes while the task has none.
    var list: UUID?
    /// After a new task is saved. Without it, a notice says where the task went.
    var added: ((WorkTask) -> Void)?
    /// Both remembered, or the form would change its layout while closing after a save.
    @State private var openedNew: Bool?
    @State private var openedLight: Bool?
    /// The deadline a new task starts out with, and whether its 大类 or project had it taken off.
    @State private var firstDue: Date?
    @State private var held = false
    @State private var addingCategory = false
    @State private var madeCategory: String?

    private var isNew: Bool { openedNew ?? !store.data.tasks.contains { $0.id == task.id } }
    private var light: Bool { openedLight ?? (isNew ? store.data.isLight(task) : store.data.type(of: task) != .pomodoro) }

    var body: some View {
        ZStack {
            if light {
                LightTaskEditor(task: $task, isNew: isNew, addCategory: { addingCategory = true }, saved: saved)
            } else {
                FullTaskEditor(task: $task, isNew: isNew, addCategory: { addingCategory = true }, saved: saved)
            }
        }
        .onAppear {
            guard openedNew == nil else { return }
            (openedNew, openedLight) = (isNew, light)
            firstDue = task.due ?? WorkTask.endOfDay()
            held = task.due == nil
        }
        .onChange(of: task.category) { refile() }
        .onChange(of: task.parentTaskID) { refile() }
        .sheet(isPresented: $addingCategory, onDismiss: {
            // Only now: the form behind may change to another type.
            if let madeCategory { task.category = madeCategory }
            madeCategory = nil
        }) {
            CategoryEditor(name: nil, list: task.category.map { store.data.info($0).listID } ?? list, saved: { madeCategory = $0 })
        }
    }

    private func refile() {
        guard isNew, let firstDue, !store.data.tasks.contains(where: { $0.id == task.id }) else { return }
        store.data.refile(&task, wasLight: light, due: firstDue, held: &held)
        openedLight = store.data.isLight(task)
    }

    private func saved() {
        guard isNew else { return }
        if let added { added(task) } else { store.notice = "已添加到 " + store.data.place(of: task) }
    }
}

/// The 大类 by list, and a way to add one.
struct CategoryPicker: View {
    @EnvironmentObject private var store: ParcelStore
    @Binding var selection: String?
    let add: () -> Void

    var body: some View {
        MenuPicker("大类", selection: $selection) {
            if selection == nil { Text("请选择").tag(String?.none) }
            ForEach(store.data.categoryGroups(current: selection), id: \.names) { group in
                Section(group.list) { ForEach(group.names, id: \.self) { Text($0).tag(Optional($0)) } }
            }
        }
        Button("新增大类", systemImage: "plus", action: add)
    }
}

/// 打卡, 记次数 and 收藏: a name and a description. No estimates, no steps. Opened through `TaskEditor`.
struct LightTaskEditor: View {
    @EnvironmentObject private var store: ParcelStore
    @Environment(\.dismiss) private var dismiss
    @Binding var task: WorkTask
    let isNew: Bool
    let addCategory: () -> Void
    let saved: () -> Void
    @State private var deleting = false
    @State private var more = false
    @FocusState private var naming: Bool

    private var type: CategoryType { store.data.type(of: task) }
    private var incomplete: Bool { task.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名字", text: $task.title).focused($naming)
                    TextField(type == .saved ? "地址、想点的菜、路线……想到什么写什么" : "备注", text: $task.notes, axis: .vertical)
                        .lineLimit(isNew ? 2... : 10...)
                }
                if isNew { Section { categoryPicker } }
                if type == .saved {
                    if !store.data.info(task.category).planned {
                        Section {
                            Toggle("这次真的要去", isOn: Binding(get: { task.pinned == true }, set: { task.pinned = $0 ? true : nil }))
                        } footer: {
                            Text("只把这一条排进日程，其他的还是种草。")
                        }
                    }
                    if store.data.isPlanned(task) || task.pinned == true {
                        Section { Stepper("大概要 \(task.estimate) 分钟", value: $task.estimate, in: 15...600, step: 15) }
                    }
                }
                if !isNew {
                    Section {
                        MoreSettingsButton(open: $more)
                        if more { categoryPicker }
                    }
                    Section {
                        if type == .saved {
                            Button(task.status == .done ? "放回去" : "去过了 / 做过了", systemImage: "checkmark") {
                                guard save() else { return }
                                store.change { $0.setDone(task.id, task.status != .done) }
                                dismiss()
                            }
                            .disabled(incomplete)
                            if !store.data.isInWishList(task.category) {
                                Button("移到必须做", systemImage: "checklist") {
                                    task.isOptional = nil
                                    if save() { dismiss() }
                                }
                                .disabled(incomplete)
                            }
                        }
                        Button("删除", role: .destructive) { deleting = true }
                            .disabled(store.data.active?.taskID == task.id)
                    }
                }
            }
            .navigationTitle(type.label).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { if save() { dismiss() } }.disabled(incomplete)
                }
            }
            .onAppear {
                if isNew && task.title.isEmpty { naming = true }
            }
            .confirmationDialog("删除「\(task.title)」？", isPresented: $deleting, titleVisibility: .visible) {
                Button("删除", role: .destructive) { if store.change({ $0.removeTask(task.id) }) { dismiss() } }
            }
        }
    }

    private var categoryPicker: some View { CategoryPicker(selection: $task.category, add: addCategory) }

    private func save() -> Bool {
        store.data.settle(&task, was: store.data.tasks.first { $0.id == task.id })
        let ok = store.change { data in
            if let index = data.tasks.firstIndex(where: { $0.id == task.id }) {
                data.tasks[index] = task
                if let node = data.nodes.firstIndex(where: { $0.taskID == task.id }) { data.nodes[node].title = task.title }
                data.unplan()
            } else {
                data.addTask(task)
            }
        }
        if ok { saved() }
        return ok
    }
}

/// Adds a 大类 or changes one: its list, what its tasks look like, and whether they are scheduled.
struct CategoryEditor: View {
    @EnvironmentObject private var store: ParcelStore
    @Environment(\.dismiss) private var dismiss
    /// Nil adds a new one.
    let name: String?
    let list: UUID?
    var saved: (String) -> Void = { _ in }
    @State private var info = CategoryInfo(name: "")
    @State private var colour = CategoryColor.mint
    @State private var chosePlan = false
    @State private var choseColour = false
    @State private var deleting = false

    private var count: Int { store.data.tasks.filter { $0.category == name && $0.parentTaskID == nil }.count }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名字", text: $info.name).disabled(name == TaskCategory.unsorted)
                    MenuPicker("放在哪个列表", selection: $info.listID) {
                        Text("单独放").tag(UUID?.none)
                        ForEach(store.data.lists ?? []) { Text($0.name).tag(Optional($0.id)) }
                    }
                    MenuPicker("颜色", selection: Binding(get: { colour }, set: { colour = $0; choseColour = true })) {
                        ForEach(CategoryColor.allCases, id: \.self) { colour in
                            Label { Text(colour.label) } icon: { Image(uiImage: colour.swatch) }.tag(colour)
                        }
                    }
                } footer: {
                    if info.listID != nil && info.listID == store.data.wishList?.id {
                        Text("「\(store.data.wishList?.name ?? "想做")」里的都不是必须做的。计入安排、又有截止日期的，逾期后会按设置自动删除。")
                    }
                }
                Section {
                    ForEach(CategoryType.allCases, id: \.self) { type in
                        Button {
                            info.type = type
                            if name == nil && !chosePlan { info.planned = type == .pomodoro }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(type.label)
                                    Text(type.detail).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if info.type == type { Image(systemName: "checkmark").foregroundStyle(Orbital.orange) }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(info.type == type ? .isSelected : [])
                    }
                } header: { Text("默认任务类型") } footer: { Text("有步骤的项目总是按番茄钟显示。") }
                Section {
                    if info.type.repeats {
                        Text("暂时不会自动排进日程").foregroundStyle(.secondary)
                    } else {
                        Toggle("计入安排", isOn: Binding(get: { info.planned }, set: { info.planned = $0; chosePlan = true }))
                    }
                } footer: {
                    if !info.type.repeats { Text("关掉以后，里面的任务只是放着，自动安排不会排它们。") }
                }
                if let name, name != TaskCategory.unsorted {
                    Section { Button("删除大类", role: .destructive) { deleting = true } }
                }
            }
            .navigationTitle(name == nil ? "新增大类" : "大类设置").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save).disabled(info.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                guard info.name.isEmpty else { return }
                if let name {
                    info = store.data.info(name)
                    colour = store.data.settings.color(for: name)
                } else {
                    info.listID = list
                    if list != nil && list == store.data.wishList?.id { info.type = .saved; info.planned = false }
                }
            }
            .confirmationDialog("删除「\(name ?? "")」？", isPresented: $deleting, titleVisibility: .visible) {
                Button("删除大类", role: .destructive) {
                    if let name, store.change({ $0.removeCategory(name) }) { dismiss() }
                }
            } message: {
                if count > 0 { Text("里面的 \(count) 个任务会移到「\(TaskCategory.unsorted)」，不会删掉。") }
            }
        }
    }

    private func save() {
        var kept = false
        let new = info.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let ok = store.change { data in
            kept = data.saveCategory(info, replacing: name)
            if kept && choseColour { data.settings.categoryColors[new] = colour }
        }
        if !kept { store.error = "已经有叫这个名字的大类了" } else if ok { saved(new); dismiss() }
    }
}

struct ListEditor: View {
    @EnvironmentObject private var store: ParcelStore
    @Environment(\.dismiss) private var dismiss
    /// Nil adds a new one.
    let id: UUID?
    @State private var name = ""
    @State private var deleting = false

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section { TextField("名字", text: $name) } footer: { Text("一个列表可以放好几个大类，左边只显示名字的前两个字。") }
                if let id, id != store.data.wishList?.id {
                    Section { Button("删除列表", role: .destructive) { deleting = true } }
                }
            }
            .navigationTitle(id == nil ? "新增列表" : "列表设置").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let done = store.change { data in
                            if let index = data.lists?.firstIndex(where: { $0.id == id }) { data.lists?[index].name = trimmed }
                            else { data.lists = (data.lists ?? []) + [CategoryList(name: trimmed)] }
                        }
                        if done { dismiss() }
                    }
                    .disabled(trimmed.isEmpty)
                }
            }
            .onAppear { if name.isEmpty { name = store.data.lists?.first { $0.id == id }?.name ?? "" } }
            .confirmationDialog("删除这个列表？", isPresented: $deleting, titleVisibility: .visible) {
                Button("删除列表", role: .destructive) { if let id, store.change({ $0.removeList(id) }) { dismiss() } }
            } message: { Text("里面的大类和任务都会留下，大类变成单独放。") }
        }
        .presentationDetents([.medium])
    }
}

/// 重复 of a 番茄钟 task, offered for the day it is due.
struct RepeatPicker: View {
    @Binding var task: WorkTask
    @State private var customizing = false

    private enum Choice: Hashable { case never, preset(Int), current, custom }

    private var due: Date { task.due ?? WorkTask.endOfDay() }
    private var presets: [Repeat] {
        let day = Calendar.current.component(.weekday, from: due)
        return [.daily(), .weekly([day]), .monthly(due), .monthlyByWeekday(due), .yearly(due), .weekly(Repeat.workdays)]
    }
    private var choice: Choice {
        guard let rule = task.repeats else { return .never }
        if rule.until != nil || rule.left != nil { return .current }
        return presets.firstIndex(of: rule.pattern).map { .preset($0) } ?? .current
    }

    var body: some View {
        MenuPicker("重复", selection: Binding(get: { choice }, set: pick)) {
            Text("不重复").tag(Choice.never)
            ForEach(presets.indices, id: \.self) { Text(presets[$0].label(due: due)).tag(Choice.preset($0)) }
            if choice == .current, let rule = task.repeats { Text(rule.label(due: due) + rule.ending).tag(Choice.current) }
            Text("自定义…").tag(Choice.custom)
        }
        .sheet(isPresented: $customizing) {
            RepeatEditor(due: due, rule: task.repeats ?? .weekly([Calendar.current.component(.weekday, from: due)])) { set($0) }
        }
    }

    private func pick(_ new: Choice) {
        switch new {
        case .never: task.repeats = nil
        case .preset(let index): set(presets[index])
        case .current: break
        case .custom: customizing = true
        }
    }

    private func set(_ new: Repeat) {
        var rule = new
        (rule.from, rule.fromLeft) = (task.repeats?.from, task.repeats?.fromLeft)
        task.due = rule.fitted(due)
        task.repeats = rule
    }
}

private extension Repeat {
    var ending: String {
        if let until { return "，到" + until.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_CN"))) }
        return left.map { "，还有 \($0) 次" } ?? ""
    }
}

/// 自定义 repeat: how often, on which days, and when it ends.
struct RepeatEditor: View {
    @Environment(\.dismiss) private var dismiss
    let due: Date
    @State var rule: Repeat
    let done: (Repeat) -> Void

    private enum End: Hashable { case never, date, count }
    private var weekday: Int { Calendar.current.component(.weekday, from: due) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Stepper("每 \(rule.every) \(rule.unit.label)", value: $rule.every, in: 1...Repeat.limit)
                    Picker("单位", selection: Binding(get: { rule.unit }, set: change)) {
                        ForEach(Repeat.Unit.allCases, id: \.self) { Text($0 == .month ? "月" : $0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if rule.unit == .week { days }
                    if rule.unit == .month {
                        MenuPicker("哪天", selection: Binding(get: { rule.week != nil }, set: { byWeekday in
                            let new = byWeekday ? Repeat.monthlyByWeekday(due) : .monthly(due)
                            (rule.weekdays, rule.week, rule.date) = (new.weekdays, new.week, new.date)
                        })) {
                            Text(Repeat.monthly(due).label(due: due).dropFirst(2)).tag(false)
                            Text(Repeat.monthlyByWeekday(due).label(due: due).dropFirst(2)).tag(true)
                        }
                    }
                }
                Section {
                    MenuPicker("结束", selection: Binding(
                        get: { rule.until != nil ? End.date : rule.left != nil ? .count : .never },
                        set: { end in
                            rule.until = end == .date ? WorkTask.endOfDay(Calendar.current.date(byAdding: .month, value: 3, to: due) ?? due) : nil
                            rule.left = end == .count ? 10 : nil
                        })) {
                        Text("一直重复").tag(End.never)
                        Text("到某天").tag(End.date)
                        Text("重复几次").tag(End.count)
                    }
                    if let until = rule.until {
                        DatePicker("最后一天", selection: Binding(get: { until }, set: { rule.until = WorkTask.endOfDay($0) }),
                                   in: due..., displayedComponents: .date)
                    }
                    if let left = rule.left {
                        Stepper("一共 \(left) 次", value: Binding(get: { left }, set: { rule.left = $0 }), in: 1...999)
                    }
                }
            }
            .navigationTitle("重复").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { done(rule); dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var days: some View {
        HStack(spacing: 6) {
            ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { day in
                let on = rule.weekdays?.contains(day) == true
                Button {
                    var picked = Set(rule.weekdays ?? [])
                    if on { picked.remove(day) } else { picked.insert(day) }
                    // A weekly repeat needs a day.
                    if !picked.isEmpty { rule.weekdays = picked.sorted() }
                } label: {
                    Text(Repeat.names[day - 1]).font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .foregroundStyle(on ? .white : Orbital.ink)
                        .background(on ? Orbital.orange : Orbital.ink.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("周" + Repeat.names[day - 1])
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }

    private func change(to unit: Repeat.Unit) {
        let new: Repeat = switch unit {
        case .day: .daily()
        case .week: .weekly([weekday])
        case .month: .monthly(due)
        case .year: .yearly(due)
        }
        (rule.unit, rule.weekdays, rule.week, rule.date) = (unit, new.weekdays, new.week, new.date)
    }
}

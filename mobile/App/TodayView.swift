import SwiftUI

struct TodayView: View {
    @EnvironmentObject private var store: ParcelStore
    @State private var task: WorkTask?
    @State private var event: FixedEvent?
    @State private var block: PlanBlock?
    @State private var proposal: SchedulePreview?
    let start: (WorkTask) -> Void
    let resumeFocus: () -> Void

    var body: some View {
        List {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                VStack(alignment: .leading, spacing: 14) {
                    Text(dateLabel(context.date))
                        .font(.headline)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 3)
                    let next = nextEntry(at: context.date)?.task
                    if let active = store.data.active {
                        let task = store.data.tasks.first { $0.id == active.taskID }
                        featuredCard(at: context.date, task: task, title: task?.title ?? active.title,
                                     minutes: active.total / 60, actionTitle: "返回倒计时",
                                     action: resumeFocus)
                    } else if let next {
                        featuredCard(at: context.date, task: next, title: next.title,
                                     minutes: min(next.segment, store.data.remaining(next)),
                                     actionTitle: "开始行动") { start(next) }
                    } else {
                        Text("暂无待开始的任务")
                            .font(.title2.bold())
                            .padding(18)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(featuredMint, in: RoundedRectangle(cornerRadius: 18))
                    }
                }
                .padding(.top, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            Button("自动重排", systemImage: "sparkle") { proposal = Scheduler.generate(store.data) }
            Section("时间轴") {
                ForEach(entries) { entry in
                    HStack {
                        Button {
                            if let fixed = entry.event { event = fixed }
                            else { block = entry.block }
                        } label: {
                            HStack {
                                if entry.event != nil {
                                    Image(systemName: "lock").foregroundStyle(.secondary)
                                }
                                VStack(alignment: .leading) {
                                    if let category = entry.task?.category {
                                        Text(category).font(.caption2).foregroundStyle(.secondary)
                                    }
                                    Text(entry.title)
                                    Text(timeLabel(entry)).font(.caption.monospaced()).foregroundStyle(.secondary)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.borderless)
                        if let task = entry.task { startButton(for: task) }
                    }
                    .overlay(alignment: .leading) {
                        if entry.task != nil {
                            Rectangle().fill(Orbital.orange).frame(width: 3)
                                .padding(.vertical, 4).offset(x: -10)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                }
                if entries.isEmpty { Text("今天还没有时间块").foregroundStyle(.secondary) }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink(destination: SettingsView()) { Label("设置", systemImage: "gearshape") }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("添加", systemImage: "plus") {
                    Button("任务") { task = WorkTask() }
                    Button("固定事件") { event = FixedEvent() }
                }
            }
        }
        .sheet(item: $task) { TaskEditor(task: $0) }
        .sheet(item: $event) { EventEditor(event: $0) }
        .sheet(item: $block) { PlanEditor(block: $0) }
        .sheet(isPresented: Binding(get: { proposal != nil }, set: { if !$0 { proposal = nil } })) {
            if let proposal { PreviewView(preview: proposal, original: store.data.plan) }
        }
    }

    private func nextEntry(at now: Date) -> Entry? {
        entries.first { entry in
            guard let task = entry.task else { return false }
            return entry.end > now && store.data.remaining(task) > 0 && !store.isBlocked(task)
        }
    }

    private var featuredMint: Color { Color(red: 0.59, green: 0.91, blue: 0.84) }

    private func featuredCard(at date: Date, task: WorkTask?, title: String, minutes: Int,
                              actionTitle: String, action: @escaping () -> Void) -> some View {
        let project = store.data.nodes.first { $0.id == task?.projectID }?.title
        return VStack(alignment: .leading, spacing: 5) {
            if let category = task?.category ?? project {
                Text(category).font(.subheadline).foregroundStyle(.secondary)
            }
            Text(title).font(.title.bold())
            Text("\(greeting(at: date))今天的行动正在顺利推进。")
                .font(.subheadline).foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            HStack(alignment: .bottom, spacing: 8) {
                HStack(spacing: 4) {
                    Image(systemName: "clock").accessibilityHidden(true)
                    Text("\(minutes)分钟 · \(energyLabel(task?.energy))")
                }
                .font(.footnote).foregroundStyle(.secondary)
                .padding(.bottom, 3)
                Spacer(minLength: 0)
                Button(action: action) {
                    Label(actionTitle, systemImage: "arrow.up.right")
                        .labelStyle(TrailingIconLabelStyle())
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color(red: 0.09, green: 0.24, blue: 0.18), in: RoundedRectangle(cornerRadius: 7))
                        .frame(minHeight: 44, alignment: .bottom)
                        .contentShape(Rectangle())
                }.buttonStyle(.borderless)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(featuredMint, in: RoundedRectangle(cornerRadius: 18))
    }

    private func greeting(at date: Date) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 5..<12: return "早上好，执行官。"
        case 12..<18: return "下午好，执行官。"
        default: return "晚上好，执行官。"
        }
    }

    private func energyLabel(_ energy: Energy?) -> String {
        energy == .high ? "高精力" : "轻松模式"
    }

    private struct TrailingIconLabelStyle: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 8) {
                configuration.title
                configuration.icon
            }
        }
    }

    private func startButton(for task: WorkTask) -> some View {
        Button { start(task) } label: {
            Text("开始")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color(red: 0.30, green: 0.60, blue: 0.52))
                .padding(.horizontal, 10)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("开始：\(task.displayTitle)")
        .disabled(store.data.remaining(task) == 0 || store.isBlocked(task) ||
                  (store.data.active != nil && store.data.active?.taskID != task.id))
    }

    private func dateLabel(_ date: Date) -> String {
        let calendar = Calendar.current
        let weekday = ["日", "一", "二", "三", "四", "五", "六"][calendar.component(.weekday, from: date) - 1]
        return "\(calendar.component(.month, from: date))月\(calendar.component(.day, from: date))日 · 周\(weekday)"
    }

    private func timeLabel(_ entry: Entry) -> String {
        "\(entry.start.formatted(date: .omitted, time: .shortened)) – \(entry.end.formatted(date: .omitted, time: .shortened))"
    }

    private struct Entry: Identifiable {
        let id: UUID
        let title: String
        let start: Date
        let end: Date
        var event: FixedEvent?
        var block: PlanBlock?
        var task: WorkTask?
    }

    private var entries: [Entry] {
        let today = Calendar.current.startOfDay(for: .now)
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: today) ?? today
        let fixed = store.data.events.map { Entry(id: $0.id, title: $0.title, start: $0.start, end: $0.end, event: $0) }
        let work = store.data.plan.compactMap { block in
            store.data.tasks.first { $0.id == block.taskID }.map {
                Entry(id: block.id, title: $0.title, start: block.start, end: block.end, block: block, task: $0)
            }
        }
        return (fixed + work).filter { $0.start < tomorrow && $0.end > today }.sorted { $0.start < $1.start }
    }
}

struct PreviewView: View {
    @EnvironmentObject private var store: ParcelStore
    @Environment(\.dismiss) private var dismiss
    let preview: SchedulePreview
    let original: [PlanBlock]

    var body: some View {
        NavigationStack {
            List {
                if !preview.warnings.isEmpty {
                    Section("待处理") { ForEach(preview.warnings.indices, id: \.self) { Text(preview.warnings[$0]) } }
                }
                ForEach(store.data.tasks) { task in
                    let before = original.filter { $0.taskID == task.id }.sorted { $0.start < $1.start }
                    let after = preview.blocks.filter { $0.taskID == task.id }.sorted { $0.start < $1.start }
                    if before.map({ DateInterval(start: $0.start, end: $0.end) }) != after.map({ DateInterval(start: $0.start, end: $0.end) }) {
                        Section(task.displayTitle) {
                            schedule("原计划", blocks: before)
                            schedule("新计划", blocks: after)
                        }
                    }
                }
            }
            .navigationTitle("重排预览").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        if store.change({ $0.previousPlan = original; $0.plan = preview.blocks }) { dismiss() }
                    }
                }
            }
        }
    }

    private func schedule(_ label: String, blocks: [PlanBlock]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            if blocks.isEmpty { Text("未安排") }
            ForEach(blocks) { block in
                Text("\(block.start.formatted(date: .abbreviated, time: .shortened)) – \(block.end.formatted(date: .omitted, time: .shortened))")
                    .font(.subheadline.monospaced())
            }
        }
    }
}

struct EventEditor: View {
    @EnvironmentObject private var store: ParcelStore
    @Environment(\.dismiss) private var dismiss
    @State var event: FixedEvent
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            Form {
                TextField("标题", text: $event.title)
                DatePicker("开始", selection: $event.start)
                DatePicker("结束", selection: $event.end)
                if store.data.events.contains(where: { $0.id == event.id }) {
                    Button("删除固定事件", role: .destructive) { confirmDelete = true }
                }
            }
            .navigationTitle("固定事件").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        if store.change({
                            $0.events.removeAll { $0.id == event.id }
                            $0.events.append(event)
                            $0.previousPlan = nil
                        }) { dismiss() }
                    }.disabled(event.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || event.start >= event.end)
                }
            }
            .confirmationDialog("删除固定事件？", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    if store.change({ $0.events.removeAll { $0.id == event.id }; $0.previousPlan = nil }) { dismiss() }
                }
            }
        }
    }
}

struct PlanEditor: View {
    @EnvironmentObject private var store: ParcelStore
    @Environment(\.dismiss) private var dismiss
    @State var block: PlanBlock

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("开始", selection: $block.start)
                DatePicker("结束", selection: $block.end)
            }
            .navigationTitle("调整时间").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存", action: save).disabled(block.start >= block.end) }
            }
        }
    }

    private func save() {
        let data = store.data
        let overlaps = data.events.contains { $0.start < block.end && $0.end > block.start } ||
            data.plan.contains { $0.id != block.id && $0.start < block.end && $0.end > block.start }
        guard let task = data.tasks.first(where: { $0.id == block.taskID }),
              !overlaps, block.start >= (task.earliest ?? .distantPast), block.end <= (task.due ?? .distantFuture)
        else { store.error = "该时段与事件、任务或日期限制冲突"; return }
        let dependenciesFit = task.dependencies.allSatisfy { id in
            guard let prerequisite = data.tasks.first(where: { $0.id == id }) else { return false }
            if data.remaining(prerequisite) == 0 { return true }
            let scheduled = data.plan.filter { $0.taskID == id && $0.start >= .now && $0.end <= block.start }
            return scheduled.reduce(0.0) { $0 + $1.end.timeIntervalSince($1.start) } >= Double(data.remaining(prerequisite) * 60)
        }
        guard dependenciesFit else { store.error = "该时段早于前置任务完成时间"; return }
        let dependentStarts = data.plan.filter { planned in
            data.tasks.contains { $0.id == planned.taskID && $0.dependencies.contains(task.id) }
        }
        guard dependentStarts.allSatisfy({ $0.start >= block.end }) else {
            store.error = "该时段晚于后续任务开始时间"
            return
        }
        if store.change({
            guard let index = $0.plan.firstIndex(where: { $0.id == block.id }) else { return }
            $0.plan[index] = block
            $0.previousPlan = nil
        }) { dismiss() }
    }
}

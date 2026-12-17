import SwiftUI

struct TodayView: View {
    @EnvironmentObject private var store: ParcelStore
    @State private var task: WorkTask?
    @State private var event: FixedEvent?
    @State private var proposal: SchedulePreview?
    let start: (WorkTask) -> Void
    let resumeFocus: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let upcoming = PlanEntry.all(store.data).filter { $0.end > context.date }
            let next = upcoming.first { entry in
                guard let task = entry.task else { return false }
                return store.data.remaining(task) > 0 && !store.isBlocked(task)
            }
            // The next different thing: skip further blocks of the same task.
            let after = upcoming.first {
                $0.start >= (next?.end ?? context.date) && ($0.task == nil || $0.task?.id != next?.task?.id)
            }
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(dateLabel(context.date)).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    Text(greeting(at: context.date)).font(.largeTitle.bold())
                }
                .padding(.top, 8)
                Spacer(minLength: 24)
                if let active = store.data.active {
                    let task = store.data.tasks.first { $0.id == active.taskID }
                    featuredCard(at: context.date, task: task, title: task?.title ?? active.title, startsAt: nil,
                                 minutes: active.total / 60, actionTitle: "返回倒计时", action: resumeFocus)
                } else if let next, let task = next.task {
                    featuredCard(at: context.date, task: task, title: task.title,
                                 startsAt: next.start > context.date ? next.start : nil,
                                 minutes: min(store.data.segment(for: task), store.data.remaining(task)),
                                 actionTitle: "开始行动") { start(task) }
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("现在没有要做的事").font(.title.bold())
                        Text("可以休息一下，或者点下面的「自动重排」安排新的计划。")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, minHeight: 260, alignment: .bottomLeading)
                    .background(featuredColor, in: RoundedRectangle(cornerRadius: 24))
                }
                if let after {
                    HStack(spacing: 10) {
                        Text("接下来").font(.footnote).foregroundStyle(.secondary)
                        Text(PlanEntry.dayTime(after.start, now: context.date)).font(.subheadline.monospacedDigit())
                        if after.event != nil { Image(systemName: "lock").font(.caption).foregroundStyle(.secondary) }
                        Text(after.title).font(.subheadline).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                    .padding(.top, 12)
                }
                Spacer(minLength: 24)
                Button { proposal = Scheduler.generate(store.data) } label: {
                    Label("自动重排", systemImage: "sparkle")
                        .font(.body.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                // Room for the round assistant button that sticks up out of the tab bar.
                .padding(.bottom, 30)
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(.systemGroupedBackground))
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
        .sheet(isPresented: Binding(get: { proposal != nil }, set: { if !$0 { proposal = nil } })) {
            if let proposal { PreviewView(preview: proposal, original: store.data.plan) }
        }
    }

    /// Card color by how tight the schedule is: mint when deadlines are comfortable,
    /// soft amber when they're getting tight, muted coral when work doesn't fit or an exam is near.
    private var pressure: Scheduler.Pressure { Scheduler.pressure(store.data) }

    private var featuredColor: Color {
        switch pressure {
        case .calm: return Color(red: 0.59, green: 0.91, blue: 0.84)
        case .tight: return Color(red: 0.99, green: 0.87, blue: 0.58)
        case .critical: return Color(red: 0.98, green: 0.69, blue: 0.60)
        }
    }

    private var pressureLabel: String {
        switch pressure {
        case .calm: return "节奏正常"
        case .tight: return "时间有点紧"
        case .critical: return "时间很紧"
        }
    }

    private func featuredCard(at date: Date, task: WorkTask?, title: String, startsAt: Date?, minutes: Int,
                              actionTitle: String, action: @escaping () -> Void) -> some View {
        let project = store.data.nodes.first { $0.id == task?.projectID }?.title
        return VStack(alignment: .leading, spacing: 0) {
            Text(startsAt == nil ? "现在" : PlanEntry.dayTime(startsAt!, now: date) + " 开始")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Color.white.opacity(0.55), in: Capsule())
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .trailing) {
                    Text(pressureLabel).font(.footnote).foregroundStyle(.secondary)
                }
            Spacer(minLength: 28)
            if let category = task?.category ?? project {
                Text(category).font(.subheadline).foregroundStyle(.secondary).padding(.bottom, 4)
            }
            Text(title)
                .font(.system(size: 34, weight: .bold))
                .lineLimit(3)
                .minimumScaleFactor(0.7)
            HStack(spacing: 4) {
                Image(systemName: "clock").accessibilityHidden(true)
                Text("\(minutes) 分钟 · \(energyLabel(task?.energy))")
            }
            .font(.footnote).foregroundStyle(.secondary)
            .padding(.top, 8)
            Button(action: action) {
                Label(actionTitle, systemImage: "arrow.up.right")
                    .labelStyle(TrailingIconLabelStyle())
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Color(red: 0.09, green: 0.24, blue: 0.18), in: RoundedRectangle(cornerRadius: 14))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 20)
        }
        .padding(22)
        .frame(maxWidth: .infinity, minHeight: 300, maxHeight: 400, alignment: .topLeading)
        .background(featuredColor, in: RoundedRectangle(cornerRadius: 26))
    }

    private func greeting(at date: Date) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 5..<12: return "早上好，执行官"
        case 12..<18: return "下午好，执行官"
        default: return "晚上好，执行官"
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

    private func dateLabel(_ date: Date) -> String {
        let calendar = Calendar.current
        let weekday = ["日", "一", "二", "三", "四", "五", "六"][calendar.component(.weekday, from: date) - 1]
        return "\(calendar.component(.month, from: date))月\(calendar.component(.day, from: date))日 · 周\(weekday)"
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

import SwiftUI

struct TodayView: View {
    @EnvironmentObject private var store: ParcelStore
    @State private var task: WorkTask?
    @State private var event: FixedEvent?
    @State private var importing = false
    @State private var planningMeal: Meals.Item?
    @AppStorage(HomeTool.key) private var tools = HomeTool.standard
    /// 临时列表 takes the card's place until its button is tapped again.
    @AppStorage(HomeTool.listKey) private var listing = false
    @State private var tool: HomeTool?
    @State private var listFull = false
    @State private var confessing = ""
    @State private var asking: AssistantAsk?
    @State private var askAfterNotes: AssistantAsk?
    let start: (WorkTask) -> Void
    let resumeFocus: () -> Void
    /// Hands the card's namespace up, so the timer can grow out of the card.
    var zoomSource: (Namespace.ID) -> Void = { _ in }
    let openSettings: () -> Void
    let openWeekPlan: () -> Void
    @Namespace private var zoom
    /// The card is pulled up, showing what comes next.
    @State private var peeking = false
    @AppStorage(ConfessionRoom.showKey) private var showConfession = true
    @GestureState(resetTransaction: Transaction(animation: .snappy)) private var pulled: CGFloat = 0

    var body: some View {
        GeometryReader { screen in
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = context.date
            // Marked meals are done with; one waiting to be marked stays.
            let upcoming = PlanEntry.all(store.data, now: now).filter { $0.end > now && $0.meal?.status == nil && $0.sleep == nil }
            let next = upcoming.first { entry in
                guard let task = entry.task else { return false }
                return store.data.remaining(task) > 0 && !store.isBlocked(task)
            }
            // Today's meals come before work: the earliest one whose time has come stays on the card,
            // however late, until it is marked eaten or skipped. Days change at 04:00.
            // After 晚安, the card says goodnight until the day changes at 04:00, ahead of meals and tasks.
            let night = store.data.active == nil ? Sleep.tonight(store.data, now: now, calendar: .current) : nil
            let meal = store.data.active == nil && night == nil
                ? Meals.items(store.data, day: Meals.day(of: now, calendar: .current), now: now, calendar: .current)
                    .first { $0.status == nil && $0.scheduled <= now } : nil
            // Then bedtime, unless deadlines are too tight.
            let bedtime = store.data.active == nil && meal == nil && night == nil &&
                Sleep.isDue(store.data, now: now, calendar: .current)
            let resting = bedtime || night != nil
            let shownEnd = meal?.end ?? (resting ? now : next?.end ?? now)
            // The next different thing: skip further blocks of the same task.
            let after = upcoming.first {
                $0.start >= shownEnd && (meal == nil || $0.meal?.id != meal?.id) &&
                    ($0.task == nil || meal != nil || resting || $0.task?.id != next?.task?.id)
            }
            ScrollView {
            HomeColumn(viewport: screen.size.height) {
                Text(dateLabel(context.date)).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                ToolBar(saved: $tools, active: showsList ? .list : nil, open: open)
                // The card and the next one tucked under it share a fixed space: pulling moves only the
                // card's bottom edge up, and what it uncovers is the next one.
                if showsList {
                    QuickListView(expand: { listFull = true }, finish: closeList)
                        .background(featuredColor, in: RoundedRectangle(cornerRadius: 26))
                        .matchedTransitionSource(id: HomeTool.listKey, in: zoom) { $0.clipShape(RoundedRectangle(cornerRadius: 26)) }
                } else {
                GeometryReader { space in
                let shown = after == nil ? 0 : peek
                ZStack(alignment: .top) {
                if let after {
                    nextStrip(after, now: context.date)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
                // One stable frame around whichever card shows: starting a task swaps the card for
                // 返回倒计时 at the very moment the timer opens, and the timer grows out of this frame.
                Group {
                if let active = store.data.active {
                    let task = store.data.tasks.first { $0.id == active.taskID }
                    featuredCard(at: context.date, task: task,
                                 title: active.mode == .work ? task?.title ?? active.title : "休息一下", startsAt: nil,
                                 minutes: active.total / 60, actionTitle: active.mode == .work ? "返回倒计时" : "返回休息",
                                 pausedLeft: active.runningSince == nil
                                    ? max(0, active.total - Int(active.elapsed(at: context.date))) : nil,
                                 action: resumeFocus)
                } else if let night {
                    goodnightCard(night)
                } else if let meal {
                    mealCard(meal, at: context.date)
                } else if bedtime {
                    sleepCard(at: context.date)
                } else if let next, let task = next.task {
                    featuredCard(at: context.date, task: task, title: task.title,
                                 startsAt: next.start > context.date ? next.start : nil,
                                 minutes: min(store.data.segment(for: task), store.data.remaining(task)),
                                 actionTitle: "开始行动") { start(task) }
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("现在没有要做的事").font(.title.bold())
                        Text("可以休息一下，或者动一下下面的状态条，排出新的计划。")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .background(featuredColor, in: RoundedRectangle(cornerRadius: 24))
                }
                }
                .frame(height: max(0, space.size.height - shown))
                .matchedTransitionSource(id: FocusZoom.id, in: zoom) { $0.clipShape(RoundedRectangle(cornerRadius: 26)) }
                // Before the card's own taps, so a pull that starts on a button doesn't press it. Once the next
                // thing shows, pulling scrolls the page instead; a tap on it tucks it back in.
                .highPriorityGesture(pull, including: after == nil || peeking ? .subviews : .all)
                }
                }
                }
                // How today feels: sliding it re-plans the day to match.
                MoodBar(level: store.data.mood(now: context.date)) { store.setMood($0) }
                weekPlan(at: context.date)
            }
            .padding(.horizontal, 20)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
            .background(Color(.systemGroupedBackground))
        }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("设置", systemImage: "gearshape", action: openSettings).tint(Orbital.ink)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("添加", systemImage: "plus") {
                    Button("任务") { task = WorkTask(due: WorkTask.endOfDay()) }
                    Button("行程单") { task = WorkTask(category: TaskCategory.unsorted, trip: Trip()) }
                    Button("固定事件") { event = FixedEvent() }
                    Button("导入", systemImage: "square.and.arrow.down") { importing = true }
                }
                .tint(Orbital.ink)
            }
        }
        .onAppear { zoomSource(zoom) }
        .sheet(item: $task) { task in
            if task.trip != nil { TripView(task: task) } else { TaskEditor(task: task) }
        }
        .sheet(item: $event) { EventEditor(event: $0) }
        .sheet(isPresented: $importing) { ImportView() }
        .fullScreenCover(item: $tool, onDismiss: {
            asking = askAfterNotes
            askAfterNotes = nil
        }) { toolPage($0) }
        .sheet(item: $asking) { AssistantView(opening: $0.text) }
        .fullScreenCover(isPresented: $listFull, onDismiss: { if store.data.quickFinished { closeList() } }) {
            QuickListView(finish: { listFull = false })
                .background(featuredColor.ignoresSafeArea())
                .overlay { SparksOverlay() }
                .navigationTransition(.zoom(sourceID: HomeTool.listKey, in: zoom))
        }
        .sheet(item: $planningMeal) { MealPlanEditor(item: $0) }
    }

    private var showsList: Bool { listing && HomeTool.shown(tools).contains(.list) }

    private func open(_ picked: HomeTool) {
        switch picked {
        case .list:
            if showsList { withAnimation(.snappy) { listing = false }; return }
            // Finished last time, but the app was left before it could close.
            if store.data.quickFinished { store.change { $0.quickList = nil } }
            listing = true
            listFull = true
        case .task, .event, .confession, .manual, .notes: tool = picked
        }
    }

    /// All done: the list is emptied and the card comes back.
    private func closeList() {
        withAnimation(.snappy) { listing = false }
        if store.data.quickList?.isEmpty == false { store.change { $0.quickList = nil } }
    }

    @ViewBuilder private func toolPage(_ tool: HomeTool) -> some View {
        switch tool {
        case .notes: InboxView(ask: { askAfterNotes = AssistantAsk(text: $0) })
        case .confession: ToolSheet { ConfessionView(text: $confessing) }
        case .manual: ToolSheet { ManualView() }
        case .task: TaskEditor(task: WorkTask(due: WorkTask.endOfDay()))
        case .event: EventEditor(event: FixedEvent())
        case .list: EmptyView()
        }
    }

    /// This week's plan, to look at. It is ticked off and changed in the calendar, which a tap opens.
    private func weekPlan(at date: Date) -> some View {
        Button(action: openWeekPlan) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("本周计划").font(.headline)
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                ForEach(store.data.planItems(.week, at: date)) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Circle()
                            .fill(item.done ? Color(.systemGray3) : CategoryColor.mint.accent)
                            .frame(width: 8, height: 8)
                            // Level with the middle of the first line.
                            .alignmentGuide(.firstTextBaseline) { $0.height / 2 + 6 }
                        Text(item.text)
                            .strikethrough(item.done)
                            .foregroundStyle(item.done ? .secondary : Orbital.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(item.done ? "已完成，\(item.text)" : item.text)
                }
            }
            .font(.body)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 18).padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static let peekEdge: CGFloat = 12, peekOpen: CGFloat = 50

    private var pull: some Gesture {
        DragGesture(minimumDistance: 12)
            .updating($pulled) { value, state, _ in state = -value.translation.height }
            .onEnded { value in
                let up = -value.translation.height
                guard abs(up) > 20, abs(up) > abs(value.translation.width) else { return }
                withAnimation(.snappy) { peeking = up > 0 }
            }
    }

    /// How much of the next thing shows under the card right now.
    private var peek: CGFloat { min(Self.peekOpen, max(Self.peekEdge, (peeking ? Self.peekOpen : Self.peekEdge) + pulled)) }

    /// The next thing, light gray because its turn hasn't come. It stays put; the card covers all but an edge of it.
    private func nextStrip(_ entry: PlanEntry, now: Date) -> some View {
        let open = (peek - Self.peekEdge) / (Self.peekOpen - Self.peekEdge)
        return HStack(spacing: 8) {
            Text(PlanEntry.dayTime(entry.start, now: now)).monospacedDigit()
            if entry.event != nil { Image(systemName: "lock").font(.caption) }
            if entry.trip != nil { Image(systemName: "map").font(.caption) }
            if entry.meal != nil { Image(systemName: "fork.knife").font(.caption) }
            Text(entry.title).lineLimit(1)
            Spacer(minLength: 0)
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .opacity(open)
        .padding(.horizontal, 18)
        .frame(height: Self.peekOpen)
        // Reaches up behind the card's rounded corners.
        .padding(.top, 30)
        .background(Color(.systemGray5), in: UnevenRoundedRectangle(bottomLeadingRadius: 24, bottomTrailingRadius: 24))
        .padding(.horizontal, 14 * (1 - open))
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.snappy) { peeking.toggle() } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("接下来 \(PlanEntry.dayTime(entry.start, now: now)) \(entry.title)")
    }

    /// The same line the timer shows: this session's while one runs, otherwise the next one's.
    private func confession(at date: Date, for task: WorkTask?) -> Confession? {
        guard showConfession else { return nil }
        if let active = store.data.active { return active.mode == .work ? store.data.confession(active.confessionID) : nil }
        return store.data.nextConfession(for: task.map(focusTarget)?.id, now: date)
    }

    /// Starting a project starts its current step, so the line is drawn for that step.
    private func focusTarget(_ task: WorkTask) -> WorkTask { store.data.currentStep(of: task) ?? task }

    /// Card color by how tight the schedule is: mint when deadlines are comfortable,
    /// soft amber when they're getting tight, muted coral when work doesn't fit or an exam is near.
    private var pressure: Scheduler.Pressure { Scheduler.pressure(store.data) }

    private var featuredColor: Color { pressure.cardColor }

    /// Said only when it is worth knowing; the colour shows it too.
    private var pressureLabel: String? {
        switch pressure {
        case .calm: return nil
        case .tight: return "安排有点满"
        case .critical: return "这几天比较满"
        }
    }

    private func featuredCard(at date: Date, task: WorkTask?, title: String, startsAt: Date?, minutes: Int,
                              actionTitle: String, pausedLeft: Int? = nil,
                              action: @escaping () -> Void) -> some View {
        let project = task?.parentTaskID.flatMap { id in store.data.tasks.first { $0.id == id }?.title }
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                if let startsAt {
                    Text(PlanEntry.dayTime(startsAt, now: date) + " 开始")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Color.white.opacity(0.55), in: Capsule())
                }
                Spacer(minLength: 0)
                if let pressureLabel { Text(pressureLabel).font(.footnote).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 28)
            let label = [task?.category, project].compactMap { $0 }.joined(separator: " · ")
            if !label.isEmpty {
                Text(label).font(.subheadline).foregroundStyle(.secondary).padding(.bottom, 4)
            }
            Text(title)
                .font(.system(size: 34, weight: .bold))
                .lineLimit(3)
                .minimumScaleFactor(0.7)
            HStack(spacing: 4) {
                if let pausedLeft {
                    // Put away mid-work: the countdown is waiting here.
                    Image(systemName: "pause.circle.fill").accessibilityHidden(true)
                    Text(String(format: "已暂停 · 还剩 %d:%02d", pausedLeft / 60, pausedLeft % 60))
                        .monospacedDigit()
                } else {
                    Image(systemName: "clock").accessibilityHidden(true)
                    Text("\(minutes) 分钟")
                }
            }
            .font(.footnote).foregroundStyle(.secondary)
            .padding(.top, 8)
            // Coming back after a break: what was left for this time.
            if store.data.active == nil, let last = store.data.nextStep(for: task?.id) {
                Label(last.text, systemImage: "text.bubble")
                    .font(.footnote)
                    .lineLimit(2)
                    .padding(.top, 6)
                    .accessibilityLabel("上次留给自己：\(last.text)")
            }
            if let words = confession(at: date, for: task) {
                Text("「\(words.text)」")
                    .font(.system(.footnote, design: .serif))
                    .foregroundStyle(Orbital.ink.opacity(0.65))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.top, 10)
                    .accessibilityLabel("你曾经说过：\(words.text)")
            }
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
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(featuredColor, in: RoundedRectangle(cornerRadius: 26))
        // The whole card starts it, not only the button.
        .contentShape(RoundedRectangle(cornerRadius: 26))
        .onTapGesture(perform: action)
    }

    /// A meal isn't timed: it is marked eaten or skipped.
    private func mealCard(_ item: Meals.Item, at date: Date) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                if item.isLate(at: date) {
                    Text("已经过了 " + PlanEntry.clock(item.scheduled))
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Color.white.opacity(0.55), in: Capsule())
                }
                Spacer()
                Button(item.plan == nil ? "写下吃什么" : "改一下") { planningMeal = item }
                    .font(.footnote).foregroundStyle(Orbital.link)
                    .buttonStyle(.plain)
            }
            Spacer(minLength: 28)
            if let plan = item.plan {
                // With a plan: the meal, what to eat, and why.
                Text(item.slot.name).font(.system(size: 34, weight: .bold))
                Text(plan.dish).font(.title3.weight(.semibold)).padding(.top, 6)
                if let note = plan.note {
                    Text(note).font(.footnote).foregroundStyle(.secondary).padding(.top, 4)
                }
            } else {
                Text(item.slot.name).font(.system(size: 34, weight: .bold))
            }
            HStack(spacing: 10) {
                Button { store.markMeal(item, .eaten) } label: {
                    Text(MealStatus.eaten.rawValue).font(.headline).foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(Color(red: 0.09, green: 0.24, blue: 0.18), in: RoundedRectangle(cornerRadius: 14))
                        .contentShape(Rectangle())
                }
                Button { store.markMeal(item, .skipped) } label: {
                    Text(MealStatus.skipped.rawValue).font(.headline)
                        .padding(.horizontal, 22).frame(minHeight: 52)
                        .background(Color.white.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .padding(.top, 20)
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CalendarView.mealTint, in: RoundedRectangle(cornerRadius: 26))
    }

    /// Bedtime isn't timed either. 晚安 is the button to press; 先收个尾 lets the next piece of work go first.
    /// After 晚安: nothing to do but sleep.
    private func goodnightCard(_ night: NightLog) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("\(PlanEntry.clock(night.bedtime)) 记下了", systemImage: "moon.zzz.fill")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Color.white.opacity(0.15), in: Capsule())
                Spacer()
                Button("点错了") { store.undoGoodnight() }
                    .font(.footnote).foregroundStyle(Color(red: 0.55, green: 0.80, blue: 1))
                    .buttonStyle(.plain)
            }
            Spacer(minLength: 28)
            Text("晚安").font(.system(size: 44, weight: .bold))
            Text("明天早上见，祝你好梦。")
                .font(.subheadline).foregroundStyle(.white.opacity(0.75)).padding(.top, 8)
        }
        .foregroundStyle(.white)
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(red: 0.20, green: 0.22, blue: 0.42), in: RoundedRectangle(cornerRadius: 26))
    }

    private func sleepCard(at date: Date) -> some View {
        let day = Meals.day(of: date, calendar: .current)
        let wrappedUp = store.data.sleepDeferral.map { $0.day == day && $0.until <= date } ?? false
        return VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 28)
            Text(wrappedUp ? "收好尾了" : "今天到这里").font(.subheadline).foregroundStyle(.secondary).padding(.bottom, 4)
            Text("睡觉").font(.system(size: 34, weight: .bold))
            Text("没做完的明天再排。")
                .font(.footnote).foregroundStyle(.secondary).padding(.top, 8)
            HStack(spacing: 10) {
                Button { store.goodnight() } label: {
                    Label("晚安", systemImage: "moon.zzz.fill").font(.headline).foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(Color(red: 0.20, green: 0.22, blue: 0.42), in: RoundedRectangle(cornerRadius: 14))
                        .contentShape(Rectangle())
                }
                Button { store.deferSleep() } label: {
                    Text("先收个尾").font(.subheadline)
                        .padding(.horizontal, 22).frame(minHeight: 52)
                        .background(Color.white.opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .padding(.top, 20)
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CalendarView.sleepTint, in: RoundedRectangle(cornerRadius: 26))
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
                Section {
                    TextField("标题", text: $event.title)
                    DatePicker("开始", selection: $event.start)
                    DatePicker("结束", selection: $event.end)
                }
                Section {
                    NavigationLink {
                        Form {
                            ForEach(FixedEvent.reminderChoices, id: \.self) { minutes in
                                Toggle(FixedEvent.reminderLabel(minutes), isOn: reminder(minutes))
                            }
                        }
                        .navigationTitle("提醒").navigationBarTitleDisplayMode(.inline)
                    } label: {
                        LabeledContent("通知", value: event.activeReminders.isEmpty ? "不提醒"
                                       : event.activeReminders.map(FixedEvent.reminderLabel).joined(separator: "、"))
                    }
                    Toggle("开始时响闹钟", isOn: Binding(get: { event.alarm == true }, set: { event.alarm = $0 ? true : nil }))
                } header: {
                    Text("提醒")
                } footer: {
                    Text(EventAlarms.available
                         ? "闹钟和「时钟」App 一样会响，静音模式下也会。第一次打开时系统会问你是否允许。"
                         : "闹钟需要 iOS 26.1 或更新版本。现在会在开始时发一条提醒代替。")
                }
                Section("地点和备注") {
                    TextField("地点", text: Binding(get: { event.location ?? "" }, set: { event.location = $0.isEmpty ? nil : $0 }))
                    TextField("备注", text: Binding(get: { event.notes ?? "" }, set: { event.notes = $0.isEmpty ? nil : $0 }), axis: .vertical)
                        .lineLimit(1...5)
                }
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

extension EventEditor {
    fileprivate func reminder(_ minutes: Int) -> Binding<Bool> {
        Binding(get: { event.activeReminders.contains(minutes) }, set: { on in
            var set = Set(event.activeReminders)
            if on { set.insert(minutes) } else { set.remove(minutes) }
            event.reminders = set.sorted(by: >)
        })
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
        let overlaps = data.allEvents.contains { $0.start < block.end && $0.end > block.start } ||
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

extension Scheduler.Pressure {
    /// The Today card's colour; the focus timer that grows out of it keeps it as its background.
    var cardColor: Color {
        switch self {
        case .calm: Color(red: 0.59, green: 0.91, blue: 0.84)
        case .tight: Color(red: 0.99, green: 0.87, blue: 0.58)
        case .critical: Color(red: 0.98, green: 0.69, blue: 0.60)
        }
    }
}

extension Orbital {
    /// The dark green of the card's 开始行动 button, used for controls drawn on a card colour.
    static let deep = Color(red: 0.09, green: 0.24, blue: 0.18)
}

/// The home page from top to bottom: date, 小工具, card, 状态栏, 本周计划. The card is about
/// 400 points high and leaves the plan's first line on screen; the rest scrolls.
private struct HomeColumn: Layout {
    let viewport: CGFloat
    private static let gaps: [CGFloat] = [12, 12, 14, 12]
    /// The plan's heading and first line.
    private static let planPeek: CGFloat = 84
    private var card: Int { 2 }
    /// Clears the round assistant button that sticks up out of the tab bar.
    private static let bottom: CGFloat = 38

    private func heights(_ width: CGFloat, _ subviews: Subviews) -> [CGFloat] {
        var heights = subviews.indices.map { $0 == card ? 0 : subviews[$0].sizeThatFits(.init(width: width, height: nil)).height }
        let others = heights[0] + heights[1] + heights[3] + min(heights[4], Self.planPeek) + Self.gaps.reduce(0, +) + Self.bottom
        heights[card] = min(420, max(270, viewport - others))
        return heights
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        return CGSize(width: width, height: heights(width, subviews).reduce(0, +) + Self.gaps.reduce(0, +) + Self.bottom)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for (index, height) in heights(bounds.width, subviews).enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX, y: y), proposal: .init(width: bounds.width, height: height))
            y += height + (index < Self.gaps.count ? Self.gaps[index] : 0)
        }
    }
}

/// A drag that starts sideways, with the finger's x in the view. Up and down is left to scrolling the page.
private struct SidewaysDrag: UIGestureRecognizerRepresentable {
    let changed: (CGFloat) -> Void
    /// nil when the drag was taken away.
    let ended: (CGFloat?) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let x = context.converter.localLocation.x
        switch recognizer.state {
        case .began, .changed: changed(x)
        case .ended: ended(x)
        case .cancelled, .failed: ended(nil)
        default: break
        }
    }
}

/// 状态栏: five steps from 非常不想做 to 把挑战给我. Drag or tap; letting go sets it.
struct MoodBar: View {
    let level: Int
    let set: (Int) -> Void
    @State private var dragging: Int?
    @State private var finger: CGFloat?
    private static let thumb: CGFloat = 26

    private static let colors: [Color] = [
        Color(red: 0.62, green: 0.66, blue: 0.78),   // 非常不想做: dusk blue
        Color(red: 0.72, green: 0.80, blue: 0.86),   // 有点累
        Orbital.mint,                                // 正常
        Color(red: 0.98, green: 0.78, blue: 0.42),   // 想做事: warm
        Orbital.orange,                              // 把挑战给我
    ]

    private var shown: Int { dragging ?? level }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("状态栏")
                Text(MoodLog.labels[shown] ?? "正常")
                    .contentTransition(.numericText())
                    .animation(.snappy, value: shown)
            }
            .font(.headline)
            GeometryReader { geometry in
                // One line with five stops: the thumb follows the finger and settles on the nearest.
                let span = geometry.size.width - Self.thumb
                let stop = { (x: CGFloat) in min(4, max(0, Int(((x - Self.thumb / 2) / span * 4).rounded()))) - 2 }
                let x = finger.map { min(span, max(0, $0 - Self.thumb / 2)) } ?? span * CGFloat(shown + 2) / 4
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(.tertiarySystemFill)).frame(height: 10)
                    Capsule().fill(Self.colors[shown + 2]).frame(width: x + Self.thumb / 2, height: 10)
                    Circle()
                        .fill(.white)
                        .overlay(Circle().stroke(Self.colors[shown + 2], lineWidth: 3))
                        .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
                        .frame(width: Self.thumb, height: Self.thumb)
                        .offset(x: x)
                }
                .frame(height: 28)
                .contentShape(Rectangle())
                .gesture(SidewaysDrag { x in
                    finger = x
                    let new = stop(x)
                    if new != dragging { withAnimation(.snappy(duration: 0.25)) { dragging = new } }
                } ended: { x in
                    // Letting go plans today again, on the same level too: there is no other button for it here.
                    if let x { set(stop(x)) }
                    withAnimation(.snappy(duration: 0.25)) { dragging = nil; finger = nil }
                })
                .onTapGesture { set(stop($0.x)) }
            }
            .frame(height: 28)
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .sensoryFeedback(.selection, trigger: shown)
        .accessibilityElement()
        .accessibilityLabel("状态栏")
        .accessibilityValue(MoodLog.labels[level] ?? "正常")
        .accessibilityHint("改了之后会自动重新安排今天")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: if level < 2 { set(level + 1) }
            case .decrement: if level > -2 { set(level - 1) }
            @unknown default: break
            }
        }
    }
}

import SwiftUI

/// A planned work block, a fixed event or a meal, as one item on the Today card or the calendar.
struct PlanEntry: Identifiable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    var event: FixedEvent?
    var block: PlanBlock?
    var task: WorkTask?
    var meal: Meals.Item?
    var sleep: Sleep.Entry?
    /// A 行程单 with a day.
    var trip: WorkTask?
    /// For a merged entry, every block it stands for.
    var blocks: [PlanBlock] = []

    /// Back-to-back blocks of one task (only breaks between them) become one entry.
    static func merged(_ entries: [PlanEntry], gap: TimeInterval) -> [PlanEntry] {
        var result: [PlanEntry] = []
        for entry in entries {
            if let last = result.last, let task = entry.task, last.task?.id == task.id,
               entry.start.timeIntervalSince(last.end) <= gap, let block = entry.block {
                var joined = PlanEntry(id: last.id, title: last.title, start: last.start, end: entry.end,
                                       block: last.block, task: task, blocks: last.blocks)
                joined.blocks.append(block)
                result[result.count - 1] = joined
            } else {
                var copy = entry
                copy.blocks = entry.block.map { [$0] } ?? []
                result.append(copy)
            }
        }
        return result
    }

    static func all(_ data: ParcelData, now: Date = .now, calendar: Calendar = .current) -> [PlanEntry] {
        let fixed = data.events.map { PlanEntry(id: $0.id.uuidString, title: $0.title, start: $0.start, end: $0.end, event: $0) }
        let trips = data.tripEvents(calendar: calendar).compactMap { event in
            data.tasks.first { $0.id == event.id }.map { PlanEntry(id: event.id.uuidString, title: event.title, start: event.start, end: event.end, trip: $0) }
        }
        // Planned work whose time went by without being done leaves no ghost behind.
        let work = data.plan.filter { !data.isMissed($0, now: now) }.compactMap { block in
            data.tasks.first { $0.id == block.taskID }.map {
                PlanEntry(id: block.id.uuidString, title: $0.title, start: block.start, end: block.end, block: block, task: $0)
            }
        }
        let from = calendar.date(byAdding: .day, value: -14, to: now) ?? now
        let to = calendar.date(byAdding: .day, value: Scheduler.horizonDays, to: now) ?? now
        let meals = Meals.items(data, from: from, to: to, now: now, calendar: calendar).map { item in
            PlanEntry(id: item.id, title: item.plan.map { "\(item.slot.name) · \($0.dish)" } ?? item.slot.name,
                      start: item.start, end: item.end, meal: item)
        }
        let nights = Sleep.entries(data, from: from, to: to, now: now, calendar: calendar).map {
            PlanEntry(id: $0.id, title: "睡觉", start: $0.start, end: $0.end, sleep: $0)
        }
        return (fixed + trips + work + meals + nights).sorted { $0.start < $1.start }
    }

    /// "15:00".
    static func clock(_ date: Date) -> String {
        let calendar = Calendar.current
        return String(format: "%02d:%02d", calendar.component(.hour, from: date), calendar.component(.minute, from: date))
    }

    /// "15:00", "明天 15:00" or "12月20日 15:00".
    static func dayTime(_ date: Date, now: Date = .now) -> String {
        let calendar = Calendar.current
        let time = clock(date)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case 0: return time
        case 1: return "明天 " + time
        default: return "\(calendar.component(.month, from: date))月\(calendar.component(.day, from: date))日 " + time
        }
    }
}

/// Day view laid out by the hour, with a week strip to move between days.
struct CalendarView: View {
    @EnvironmentObject private var store: ParcelStore
    @Binding var mode: Mode
    @Binding var day: Date
    @State private var task: WorkTask?
    @State private var event: FixedEvent?
    @State private var importing = false
    @State private var block: PlanBlock?
    @State private var meal: Meals.Item?
    @State private var planning: Meals.Item?
    let start: (WorkTask) -> Void

    enum Mode: String, CaseIterable { case day = "日", week = "周", month = "月", goals = "年" }

    private let hourHeight: CGFloat = 56
    private let gutter: CGFloat = 48
    private var calendar: Calendar { .current }

    var body: some View {
        VStack(spacing: 0) {
            Picker("视图", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.bottom, 6)
            switch mode {
            case .day: dayView
            case .week: PlansView(scopes: [.week], day: $day)
            case .month: PlansView(scopes: [.month], day: $day)
            case .goals: PlansView(scopes: [.year, .longTerm], day: $day)
            }
        }
        .navigationTitle(mode == .day ? monthLabel : "计划")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(mode == .week ? "本周" : mode == .month ? "本月" : "今天") {
                    withAnimation { day = calendar.startOfDay(for: .now) }
                }
                .disabled(isCurrent)
                .opacity(mode == .goals ? 0 : 1)
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("自动安排", systemImage: "sparkle") { store.reschedule() }.tint(Orbital.ink)
                Menu("添加", systemImage: "plus") {
                    Button("任务") { task = store.data.draft(in: nil, due: WorkTask.endOfDay(max(day, .now))) }
                    Button("行程单") { task = WorkTask(category: TaskCategory.unsorted, trip: Trip(day: day)) }
                    Button("固定事件") { event = FixedEvent(start: hourOnDay(9), end: hourOnDay(10)) }
                    Button("导入", systemImage: "square.and.arrow.down") { importing = true }
                }
                .tint(Orbital.ink)
            }
        }
        .sheet(item: $task) { task in
            if task.trip != nil { TripView(task: task) } else { TaskEditor(task: task) }
        }
        .sheet(item: $event) { EventEditor(event: $0) }
        .sheet(isPresented: $importing) { ImportView() }
        .sheet(item: $block) { PlanEditor(block: $0) }
        .confirmationDialog(meal?.slot.name ?? "", isPresented: Binding(get: { meal != nil }, set: { if !$0 { meal = nil } }),
                            titleVisibility: .visible, presenting: meal) { item in
            Button(MealStatus.eaten.rawValue) { store.markMeal(item, .eaten) }
            Button(MealStatus.skipped.rawValue) { store.markMeal(item, .skipped) }
            if item.status != nil { Button("撤销标记") { store.markMeal(item, nil) } }
            Button(item.plan == nil ? "写下吃什么" : "改菜单") { planning = item }
        } message: { item in
            if let plan = item.plan { Text("计划吃：\(plan.dish)") }
        }
        .sheet(item: $planning) { MealPlanEditor(item: $0) }
    }

    private var dayView: some View {
        VStack(spacing: 0) {
            weekStrip
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        grid(now: context.date)
                    }
                    .padding(.bottom, 24)
                }
                // Wait one layout pass, or there is nothing to scroll to yet.
                .task(id: day) {
                    try? await Task.sleep(for: .milliseconds(80))
                    withAnimation { proxy.scrollTo(scrollHour, anchor: .top) }
                }
            }
        }
    }

    /// Whether `day` is already in the current day, week or month for the view shown.
    private var isCurrent: Bool {
        switch mode {
        case .day: calendar.isDateInToday(day)
        case .week: calendar.isDate(day, equalTo: .now, toGranularity: .weekOfYear)
        case .month: calendar.isDate(day, equalTo: .now, toGranularity: .month)
        case .goals: true
        }
    }

    // MARK: Week strip

    private var weekStrip: some View {
        let weekStart = calendar.dateInterval(of: .weekOfYear, for: day)?.start ?? day
        let days = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: weekStart) }
        let busy = Set(PlanEntry.all(store.data).map { calendar.startOfDay(for: $0.start) })
        return HStack(spacing: 0) {
            ForEach(days, id: \.self) { date in
                let selected = calendar.isDate(date, inSameDayAs: day)
                let today = calendar.isDateInToday(date)
                Button { withAnimation { day = date } } label: {
                    VStack(spacing: 4) {
                        Text(weekdayLabel(date)).font(.caption2).foregroundStyle(.secondary)
                        Text("\(calendar.component(.day, from: date))")
                            .font(.callout.weight(selected || today ? .bold : .regular))
                            .foregroundStyle(selected ? .white : today ? Orbital.orange : Orbital.ink)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(selected ? (today ? Orbital.orange : Orbital.ink) : .clear))
                        Circle().fill(busy.contains(date) ? Orbital.mint : .clear).frame(width: 5, height: 5)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(dayLabel(date))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .gesture(DragGesture(minimumDistance: 30).onEnded { value in
            guard abs(value.translation.width) > abs(value.translation.height) else { return }
            let weeks = value.translation.width < 0 ? 1 : -1
            if let moved = calendar.date(byAdding: .weekOfYear, value: weeks, to: day) { withAnimation { day = moved } }
        })
    }

    // MARK: Hour grid

    private func grid(now: Date) -> some View {
        let entries = dayEntries
        let lanes = Self.lanes(entries)
        return GeometryReader { geometry in
            let width = geometry.size.width - gutter - 8
            ZStack(alignment: .topLeading) {
                ForEach(0..<24, id: \.self) { hour in
                    HStack(alignment: .top, spacing: 6) {
                        Text(hour == 0 ? "" : String(format: "%02d:00", hour))
                            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            .frame(width: gutter - 6, alignment: .trailing)
                            .offset(y: -7)
                        Rectangle().fill(Color.secondary.opacity(0.2)).frame(height: 0.5)
                    }
                    .offset(y: CGFloat(hour) * hourHeight)
                }
                ForEach(entries) { entry in
                    let lane = lanes[entry.id] ?? (0, 1)
                    let laneWidth = width / CGFloat(lane.count)
                    entryView(entry, now: now)
                        .frame(width: laneWidth - 2, height: max(18, height(of: entry)))
                        .offset(x: gutter + CGFloat(lane.index) * laneWidth, y: y(of: entry.start))
                }
                if calendar.isDate(now, inSameDayAs: day) {
                    HStack(spacing: 0) {
                        Circle().fill(.red).frame(width: 8, height: 8)
                        Rectangle().fill(.red).frame(height: 1.5)
                    }
                    .offset(x: gutter - 4, y: y(of: now) - 4)
                    .allowsHitTesting(false)
                }
            }
        }
        .frame(height: hourHeight * 24)
        // Real-layout anchors, so ScrollViewReader can scroll to an hour.
        .background(alignment: .top) {
            VStack(spacing: 0) {
                ForEach(0..<24, id: \.self) { Color.clear.frame(height: hourHeight).id($0) }
            }
        }
        .padding(.top, 10)
    }

    private func entryView(_ entry: PlanEntry, now: Date) -> some View {
        let isEvent = entry.event != nil
        let isMeal = entry.meal != nil
        let isSleep = entry.sleep != nil
        // A meal still waiting to be marked stays bright, however late; a night not slept yet is faint.
        let past = (entry.end <= now && !(isMeal && entry.meal?.status == nil)) || entry.sleep?.recorded == false
        let colour = store.data.settings.color(for: (entry.task ?? entry.trip).flatMap(store.data.category(of:)))
        let tint = isEvent ? Color.gray : isMeal ? Self.mealTint : isSleep ? Self.sleepTint : colour.tint
        return Button {
            if let fixed = entry.event { event = fixed } else if let trip = entry.trip { task = trip } else if let item = entry.meal { meal = item } else { block = entry.block }
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 3) {
                    if isEvent { Image(systemName: "lock.fill").font(.system(size: 8)) }
                    if entry.trip != nil { Image(systemName: "map.fill").font(.system(size: 8)) }
                    if isSleep { Image(systemName: "moon.zzz.fill").font(.system(size: 8)) }
                    if isMeal {
                        Image(systemName: entry.meal?.status == .eaten ? "checkmark" : entry.meal?.status == .skipped ? "minus" : "fork.knife")
                            .font(.system(size: 8, weight: .bold))
                    }
                    Text(entry.title).font(.caption.weight(.semibold)).lineLimit(height(of: entry) > 40 ? 2 : 1)
                }
                if height(of: entry) > 34 {
                    Text("\(PlanEntry.dayTime(entry.start, now: entry.start))–\(PlanEntry.dayTime(entry.end, now: entry.start))" +
                         (entry.blocks.count > 1 ? " · \(entry.blocks.count) 段" : ""))
                        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
                // The stops, as many as fit.
                if let rows = entry.trip?.trip?.rows {
                    ForEach(rows.prefix(max(0, Int((height(of: entry) - 40) / 16)))) { row in
                        Text("\(Trip.clock(row.from)) \(row.stop.title)").font(.caption2.monospacedDigit()).lineLimit(1)
                            .strikethrough(store.data.isDone(row.stop))
                    }
                }
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(tint.opacity(isEvent ? 0.25 : 0.55), in: RoundedRectangle(cornerRadius: 5))
            .overlay(alignment: .leading) {
                Rectangle().fill(isEvent ? Color.gray : isMeal ? Self.mealAccent : isSleep ? Self.sleepAccent : colour.accent)
                    .frame(width: 3)
                    .clipShape(RoundedRectangle(cornerRadius: 1.5))
            }
            .foregroundStyle(Orbital.ink)
            .opacity(past ? 0.45 : 1)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let task = entry.task {
                Button("开始", systemImage: "play.fill") { start(task) }
                    .disabled(store.data.remaining(task) == 0 || store.isBlocked(task))
                if entry.blocks.count > 1 {
                    ForEach(Array(entry.blocks.enumerated()), id: \.element.id) { index, part in
                        Button("调整第 \(index + 1) 段（\(PlanEntry.dayTime(part.start, now: part.start))）", systemImage: "clock") {
                            block = part
                        }
                    }
                } else {
                    Button("调整时间", systemImage: "clock") { block = entry.block }
                }
            }
        }
        .accessibilityLabel("\(entry.title)，\(PlanEntry.dayTime(entry.start))")
    }

    static let mealTint = Color(red: 0.99, green: 0.87, blue: 0.58)
    static let mealAccent = Color(red: 0.85, green: 0.62, blue: 0.20)
    static let sleepTint = Color(red: 0.80, green: 0.82, blue: 0.96)
    static let sleepAccent = Color(red: 0.42, green: 0.45, blue: 0.75)

    // MARK: Layout helpers

    private var dayEntries: [PlanEntry] {
        let end = calendar.date(byAdding: .day, value: 1, to: day) ?? day
        let entries = PlanEntry.all(store.data).filter { $0.start < end && $0.end > day }
        return PlanEntry.merged(entries, gap: Double(store.data.settings.breakMinutes * 60 + 60))
    }

    /// Side-by-side columns for entries that overlap in time.
    static func lanes(_ entries: [PlanEntry]) -> [String: (index: Int, count: Int)] {
        var result: [String: (index: Int, count: Int)] = [:]
        var cluster: [(PlanEntry, Int)] = []
        var laneEnds: [Date] = []
        func flush() {
            let count = max(1, laneEnds.count)
            for (entry, lane) in cluster { result[entry.id] = (lane, count) }
            cluster = []
            laneEnds = []
        }
        for entry in entries.sorted(by: { $0.start < $1.start }) {
            if let latest = laneEnds.max(), entry.start >= latest { flush() }
            if let free = laneEnds.firstIndex(where: { $0 <= entry.start }) {
                laneEnds[free] = entry.end
                cluster.append((entry, free))
            } else {
                laneEnds.append(entry.end)
                cluster.append((entry, laneEnds.count - 1))
            }
        }
        flush()
        return result
    }

    private func y(of date: Date) -> CGFloat {
        CGFloat(max(0, min(1440, date.timeIntervalSince(day) / 60))) / 60 * hourHeight
    }

    private func height(of entry: PlanEntry) -> CGFloat {
        let end = calendar.date(byAdding: .day, value: 1, to: day) ?? day
        return y(of: min(entry.end, end)) - y(of: max(entry.start, day))
    }

    private var scrollHour: Int {
        if calendar.isDateInToday(day) { return max(0, calendar.component(.hour, from: .now) - 1) }
        let first = dayEntries.first.map { calendar.component(.hour, from: max($0.start, day)) } ?? 9
        return max(0, first - 1)
    }

    private func hourOnDay(_ hour: Int) -> Date {
        calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
    }

    private var monthLabel: String {
        "\(calendar.component(.year, from: day))年\(calendar.component(.month, from: day))月"
    }

    private func weekdayLabel(_ date: Date) -> String {
        ["日", "一", "二", "三", "四", "五", "六"][calendar.component(.weekday, from: date) - 1]
    }

    private func dayLabel(_ date: Date) -> String {
        "\(calendar.component(.month, from: date))月\(calendar.component(.day, from: date))日 周\(weekdayLabel(date))"
    }
}

/// 吃什么 for one meal: write it ahead, change it, or clear it. The assistant can do the same from chat.
struct MealPlanEditor: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: ParcelStore
    let item: Meals.Item
    @State private var dish: String
    @State private var note: String

    init(item: Meals.Item) {
        self.item = item
        _dish = State(initialValue: item.plan?.dish ?? "")
        _note = State(initialValue: item.plan?.note ?? "")
    }

    private var title: String { Self.dayName(item.day) + item.slot.name }

    /// 今天 / 明天 / 12月20日, counting days from 04:00.
    static func dayName(_ day: Date) -> String {
        let calendar = Calendar.current
        let today = Meals.day(of: .now, calendar: calendar)
        let days = calendar.dateComponents([.day], from: today, to: day).day ?? 0
        return days == 0 ? "今天" : days == 1 ? "明天" : days == 2 ? "后天" : days == -1 ? "昨天"
            : day.formatted(.dateTime.month().day())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("吃什么，比如 番茄炒虾仁配饭", text: $dish)
                    TextField("备注（可不填），比如 海鲜今天要吃掉", text: $note, axis: .vertical).lineLimit(1...3)
                } footer: {
                    Text("到饭点时会显示在卡片上。计划可以随时改，没照着吃也没关系，点「吃完了」就好。")
                }
                if item.plan != nil {
                    Section {
                        Button("不按计划了，清空", role: .destructive) { save(dish: "") }
                    }
                }
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save(dish: dish) }
                        .disabled(dish.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                  dish.count > MealPlan.dishLimit || note.count > MealPlan.noteLimit)
                }
            }
        }
    }

    private func save(dish: String) {
        if store.change({ $0.setMealPlan(item.slot.id, day: item.day, dish: dish, note: note) }) { dismiss() }
    }
}

/// Week plan, month plan, or this year's and 3–5 year goals: a few one-line items each, written by hand.
/// The week view also shows the month's plan, and the month view the year's goals, for reference.
struct PlansView: View {
    @EnvironmentObject private var store: ParcelStore
    let scopes: [PlanScope]
    @Binding var day: Date
    @State private var drafts: [String: String] = [:]
    @State private var editing: PlanItem?
    @State private var editText = ""
    @FocusState private var adding: String?

    /// One section of the page: a scope in one period.
    struct Slot: Identifiable {
        let scope: PlanScope
        let date: Date
        var id: String { "\(scope.rawValue)-\(date.timeIntervalSince1970)" }
    }

    /// The 年 page: this year and the next two, then 3–5 years. Week and month follow the arrows.
    private var slots: [Slot] {
        guard scopes.count > 1 else { return [Slot(scope: main, date: day)] }
        let years = (0..<3).compactMap { calendar.date(byAdding: .year, value: $0, to: .now) }
        return years.map { Slot(scope: .year, date: $0) } + [Slot(scope: .longTerm, date: .now)]
    }

    private var calendar: Calendar { .current }
    private var main: PlanScope { scopes[0] }
    /// The longer plan shown above, read-only, so the short one can be checked against it.
    private var above: PlanScope? { main == .week ? .month : main == .month ? .year : nil }

    var body: some View {
        List {
            if main.component != .year, main != .longTerm, scopes.count == 1 {
                Section { periodSwitcher }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }
            ForEach(slots) { slot in
                section(slot)
            }
            // The level above, for reference only: plain grey lines under this period's own plans.
            if let above, case let items = store.data.planItems(above, at: day), !items.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text(above == .month ? "本月计划" : "今年的目标").font(.caption.weight(.semibold))
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        Text("\(index + 1). \(item.text)").strikethrough(item.done)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))
                .accessibilityElement(children: .combine)
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .alert("改一下", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }), presenting: editing) { item in
            TextField("内容", text: $editText)
            Button("保存") { _ = store.change { $0.editPlanItem(item.id, text: editText) } }
            Button("删除", role: .destructive) { _ = store.change { $0.removePlanItem(item.id) } }
            Button("取消", role: .cancel) {}
        }
    }

    private var periodSwitcher: some View {
        HStack {
            Button { move(-1) } label: { Image(systemName: "chevron.left").padding(10) }
                .accessibilityLabel(main == .week ? "上一周" : "上个月")
            Spacer()
            Text(periodLabel(main)).font(.headline)
            Spacer()
            Button { move(1) } label: { Image(systemName: "chevron.right").padding(10) }
                .accessibilityLabel(main == .week ? "下一周" : "下个月")
        }
        .buttonStyle(.plain)
        .foregroundStyle(Orbital.ink)
    }

    private func section(_ slot: Slot) -> some View {
        let scope = slot.scope
        let items = store.data.planItems(scope, at: slot.date)
        let room = scope.limit - items.count
        return Section {
            ForEach(items) { item in
                HStack(spacing: 12) {
                    Button { _ = store.change { $0.togglePlanItem(item.id) } } label: {
                        Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(item.done ? Orbital.mint : .secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.done ? "标为没完成" : "标为完成")
                    Text(item.text)
                        .strikethrough(item.done)
                        .foregroundStyle(item.done ? .secondary : Orbital.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture { editText = item.text; editing = item }
                }
                .swipeActions {
                    Button("删除", role: .destructive) { _ = store.change { $0.removePlanItem(item.id) } }.tint(.red)
                }
            }
            if room > 0 {
                HStack(spacing: 12) {
                    Image(systemName: "plus").foregroundStyle(.secondary).frame(width: 22)
                    TextField(placeholder(slot), text: Binding(get: { drafts[slot.id] ?? "" }, set: { drafts[slot.id] = $0 }))
                        .focused($adding, equals: slot.id)
                        .submitLabel(.done)
                        .onSubmit { add(slot) }
                }
            }
        } header: {
            Text(scopes.count > 1 ? headerLabel(slot) : scope.label)
        } footer: {
            Text(room > 0 ? "一条一行，还能加 \(room) 条。点一条可以改，左滑删除。" : "已经 \(scope.limit) 条了，挑最重要的就好。")
        }
    }

    private func add(_ slot: Slot) {
        let text = drafts[slot.id] ?? ""
        var added = false
        _ = store.change { added = $0.addPlanItem(text, scope: slot.scope, at: slot.date) }
        guard added else { return }
        drafts[slot.id] = ""
        // Keep the field open for the next line while there is room.
        if store.data.planItems(slot.scope, at: slot.date).count < slot.scope.limit { adding = slot.id }
    }

    private func move(_ amount: Int) {
        guard let component = main.component,
              let moved = calendar.date(byAdding: component, value: amount, to: day) else { return }
        withAnimation { day = calendar.startOfDay(for: moved) }
    }

    private func placeholder(_ slot: Slot) -> String {
        switch slot.scope {
        case .week: "这周想做成的一件事"
        case .month: "这个月想做成的一件事"
        case .year: calendar.isDate(slot.date, equalTo: .now, toGranularity: .year)
            ? "今年的目标，比如 拿到某个 offer" : "这一年想做成的事"
        case .longTerm: "三到五年后想成为什么样"
        }
    }

    private func headerLabel(_ slot: Slot) -> String {
        slot.scope == .year ? "\(calendar.component(.year, from: slot.date)) 年目标" : "三到五年"
    }

    /// "12月14日 – 12月20日" or "2026年12月".
    private func periodLabel(_ scope: PlanScope) -> String {
        guard let component = scope.component, let interval = calendar.dateInterval(of: component, for: day) else { return "" }
        if scope == .month { return "\(calendar.component(.year, from: day))年\(calendar.component(.month, from: day))月" }
        let last = interval.end.addingTimeInterval(-1)
        func short(_ date: Date) -> String { "\(calendar.component(.month, from: date))月\(calendar.component(.day, from: date))日" }
        return "\(short(interval.start)) – \(short(last))"
    }
}

extension CategoryColor {
    /// A filled circle that keeps its colour inside menus, which otherwise tint every symbol alike.
    var swatch: UIImage {
        UIImage(systemName: "circle.fill")?.withTintColor(UIColor(tint), renderingMode: .alwaysOriginal) ?? UIImage()
    }

    /// Block fill in the calendar.
    var tint: Color {
        switch self {
        case .orange: Color(red: 1.00, green: 0.78, blue: 0.62)
        case .green: Color(red: 0.74, green: 0.91, blue: 0.70)
        case .mint: Orbital.mint
        case .purple: Color(red: 0.85, green: 0.79, blue: 0.96)
        case .gray: Color(white: 0.84)
        }
    }

    /// Edge stripes and progress bars.
    var accent: Color {
        switch self {
        case .orange: Orbital.orange
        case .green: Color(red: 0.36, green: 0.68, blue: 0.38)
        case .mint: Color(red: 0.27, green: 0.64, blue: 0.57)
        case .purple: Color(red: 0.55, green: 0.42, blue: 0.78)
        case .gray: Color(white: 0.55)
        }
    }
}

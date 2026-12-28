import SwiftUI

/// 行程单: a line of stops down the page. Every change is saved at once; a new one is kept from its first word or stop.
struct TripView: View {
    @EnvironmentObject private var store: ParcelStore
    @Environment(\.dismiss) private var dismiss
    private let id: UUID
    @State private var draft: WorkTask
    @State private var title: String
    @State private var line = ""
    @State private var sheet: Sheet?
    @State private var deleting = false
    @State private var isNew = false
    @FocusState private var focus: Field?

    private enum Field { case title, line }
    private enum Sheet: Identifiable {
        case stop(TripStop), tasks, assistant, day
        var id: String {
            switch self { case .stop(let stop): stop.id.uuidString; case .tasks: "tasks"; case .assistant: "assistant"; case .day: "day" }
        }
    }

    init(task: WorkTask) {
        id = task.id
        _draft = State(initialValue: task)
        _title = State(initialValue: task.title)
    }

    private var saved: WorkTask? { store.data.tasks.first { $0.id == id } }
    private var task: WorkTask { saved ?? draft }
    private var trip: Trip { task.trip ?? Trip() }

    var body: some View {
        let rows = trip.rows
        let next = rows.first { !store.data.isDone($0.stop) }?.id
        NavigationStack {
            List {
                VStack(alignment: .leading, spacing: 12) {
                    TextField("去哪儿", text: $title)
                        .font(.system(size: 28, weight: .bold))
                        .focused($focus, equals: .title)
                        .submitLabel(.done)
                    header(rows)
                }
                .modifier(TripRow(top: 4, bottom: 14))
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    let done = store.data.isDone(row.stop)
                    TripStopRow(row: row, done: done, next: row.id == next,
                                before: index == 0 ? nil : store.data.isDone(rows[index - 1].stop), last: index == rows.count - 1,
                                colour: store.data.settings.color(for: task.category).accent,
                                tick: { withAnimation { _ = store.change { $0.setStop(row.id, in: id, done: !done) } } },
                                open: { sheet = .stop(row.stop) })
                        .modifier(TripRow())
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("删除", systemImage: "trash") { remove(row.stop) }.tint(.red)
                        }
                }
                .onMove { from, to in edit { $0.stops.move(fromOffsets: from, toOffset: to) } }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 10)
            .background(Color(.systemGroupedBackground))
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) { bar }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Picker("大类", selection: Binding(get: { task.category }, set: { new in change { $0.category = new } })) {
                            ForEach(store.data.categoryGroups(current: task.category), id: \.names) { group in
                                Section(group.list) { ForEach(group.names, id: \.self) { Text($0).tag(Optional($0)) } }
                            }
                        }
                        .pickerStyle(.menu)
                        if saved != nil { Button("删除行程单", systemImage: "trash", role: .destructive) { deleting = true } }
                    } label: { Label("更多", systemImage: "ellipsis.circle") }
                        .tint(Orbital.ink)
                }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { addLine(); dismiss() } }
            }
            .confirmationDialog("删除「\(task.title)」？", isPresented: $deleting, titleVisibility: .visible) {
                Button("删除", role: .destructive) { if store.change({ $0.removeTask(id) }) { dismiss() } }
            } message: { if trip.stops.contains(where: { $0.taskID != nil }) { Text("从任务里选来的站，原来的任务会留下。") } }
            .sheet(item: $sheet) { sheet in
                switch sheet {
                case .stop(let stop): TripStopEditor(stop: stop, from: trip.rows.first { $0.id == stop.id }?.from ?? trip.start, save: save, delete: { remove(stop) })
                case .tasks: TripTaskPicker(tasks: store.data.tripCandidates(for: trip)) { tasks in
                    add(tasks.map { TripStop(title: $0.title, minutes: max(5, min(1440, $0.estimate)), taskID: $0.id) })
                }
                case .assistant: TripAssistant(add: add)
                case .day: TripDayPicker(day: trip.day) { day in edit { $0.day = day } }
                }
            }
            .onChange(of: focus) { old, _ in if old == .title { saveTitle() } }
            .onAppear {
                guard saved == nil else { return }
                isNew = true
                if title.isEmpty { focus = .title }
            }
            .onDisappear {
                saveTitle()
                // An undated one isn't in 本周 or the calendar.
                if isNew, let saved, saved.trip?.day == nil { store.notice = "已添加到 " + store.data.place(of: saved) }
            }
        }
        // A line being typed must not be lost to a swipe.
        .interactiveDismissDisabled(!line.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    private func header(_ rows: [Trip.Row]) -> some View {
        HStack(spacing: 8) {
            Button { focus = nil; sheet = .day } label: {
                Text(trip.day.map(Self.dayLabel) ?? "日期待定")
                    .foregroundStyle(trip.day == nil ? .secondary : Orbital.ink)
                    .padding(.horizontal, 11).frame(minHeight: 36)
                    .background(Color(.systemGray5), in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(trip.day.map { "日期 " + Self.dayLabel($0) } ?? "日期待定")
            DatePicker("出发时间", selection: Binding(
                get: { Self.time(trip.start) },
                set: { new in edit { $0.start = Self.minutes(new) } }), displayedComponents: .hourAndMinute)
                .labelsHidden()
            Spacer(minLength: 0)
            if let last = rows.last {
                Text(Trip.clock(last.to) + " 结束").foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
        }
        .font(.subheadline)
    }

    private var bar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 0) {
                TextField("加一站，比如 午饭 45分钟", text: $line)
                    .focused($focus, equals: .line)
                    .submitLabel(.done)
                    .onSubmit(addLine)
                Button(action: addLine) {
                    Image(systemName: "plus").font(.body.weight(.semibold)).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .foregroundStyle(Orbital.ink)
                .accessibilityLabel("加一站")
            }
            .padding(.leading, 16)
            .background(Color(.secondarySystemGroupedBackground), in: Capsule())
            Button { focus = nil; sheet = .tasks } label: {
                Image(systemName: "checklist").foregroundStyle(Orbital.ink).frame(width: 44, height: 44)
                    .background(Color(.secondarySystemGroupedBackground), in: Circle())
            }
            .accessibilityLabel("从任务里选")
            Button { focus = nil; sheet = .assistant } label: { CatAvatar(size: 44) }
                .accessibilityLabel("让小P 排")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color(.systemGroupedBackground))
        .overlay(alignment: .top) { Divider() }
        .disabled(trip.stops.count >= Trip.stopLimit)
    }

    // MARK: Changes

    private func change(_ edit: (inout WorkTask) -> Void) {
        var new = task
        edit(&new)
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { new.title = String(name.prefix(100)) }
        draft = new
        // Nothing in it yet: not worth keeping.
        if saved == nil && name.isEmpty && new.trip?.stops.isEmpty != false { return }
        if new.title.isEmpty { new.title = "行程单" }
        guard new != saved else { return }
        var replanned = false
        let ok = store.change { data in
            guard data.saveTrip(new) else { return }
            data.previousPlan = data.plan
            data.plan = Scheduler.generate(data).blocks
            replanned = true
        }
        if ok && replanned { store.notice = "已避开行程，重新安排" }
    }

    private func edit(_ edit: (inout Trip) -> Void) {
        change { task in
            var trip = task.trip ?? Trip()
            let count = trip.stops.count
            edit(&trip)
            trip.stops = Array(trip.stops.prefix(Trip.stopLimit))
            // More to do: open again.
            if trip.stops.count > count { (task.status, task.completedAt) = (.pending, nil) }
            task.trip = trip
        }
    }

    private func saveTitle() { change { _ in } }

    private func addLine() {
        guard let stop = TripStop(typed: line) else { return }
        withAnimation { edit { $0.add(stop) } }
        line = ""
        focus = .line
    }

    private func add(_ stops: [TripStop]) {
        guard !stops.isEmpty else { return }
        withAnimation { edit { $0.stops += stops } }
    }

    private func save(_ stop: TripStop) {
        edit { trip in
            guard let index = trip.stops.firstIndex(where: { $0.id == stop.id }) else { return }
            trip.stops[index] = stop
        }
    }

    private func remove(_ stop: TripStop) { withAnimation { edit { $0.stops.removeAll { $0.id == stop.id } } } }

    // MARK: Words

    static func dayLabel(_ day: Date) -> String {
        day.formatted(.dateTime.month().day().weekday().locale(Locale(identifier: "zh_CN")))
    }

    static func time(_ minutes: Int) -> Date {
        Calendar.current.date(bySettingHour: minutes / 60 % 24, minute: minutes % 60, second: 0, of: .now) ?? .now
    }

    static func minutes(_ date: Date) -> Int {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }
}

/// No separators, and no space between rows, so the line runs through.
private struct TripRow: ViewModifier {
    var top: CGFloat = 0
    var bottom: CGFloat = 0
    func body(content: Content) -> some View {
        content
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: top, leading: 16, bottom: bottom, trailing: 16))
    }
}

private struct TripStopRow: View {
    let row: Trip.Row
    let done: Bool
    /// The first stop still open.
    let next: Bool
    /// Whether the stop before is done; nil for the first.
    let before: Bool?
    let last: Bool
    let colour: Color
    let tick: () -> Void
    let open: () -> Void

    private func line(_ on: Bool?) -> some View {
        Rectangle().fill(on == nil ? .clear : on == true ? colour : Color(.systemGray4)).frame(width: 2)
    }

    var body: some View {
        VStack(spacing: 0) {
            if row.gap > 0 {
                HStack(spacing: 8) {
                    line(before ?? false).frame(width: 30)
                    Text("空 " + Trip.length(row.gap)).font(.footnote).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .frame(height: 26)
            }
            HStack(spacing: 8) {
                Button(action: tick) {
                    ZStack {
                        VStack(spacing: 0) {
                            line(before ?? (row.gap > 0 ? false : nil))
                            line(last ? nil : done)
                        }
                        Circle().fill(done ? colour : Color(.systemGroupedBackground)).frame(width: 20, height: 20)
                        if done { Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(.white) }
                        else { Circle().strokeBorder(next ? Orbital.orange : Color(.systemGray2), lineWidth: 2.5).frame(width: next ? 20 : 16, height: next ? 20 : 16) }
                    }
                    .frame(width: 30).frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel((done ? "取消完成 " : "完成 ") + row.stop.title)
                Button(action: open) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.stop.title).font(.headline).lineLimit(3)
                            Text("\(Trip.clock(row.from)) – \(Trip.clock(row.to))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            if row.late > 0, let at = row.stop.at {
                                Text("原定 \(Trip.clock(at))，会晚 \(Trip.length(row.late))")
                                    .font(.caption).foregroundStyle(Color(red: 0.72, green: 0.28, blue: 0.06))
                            }
                            if let notes = row.stop.notes { Text(notes).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                        }
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text(Trip.length(row.stop.minutes)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                    }
                    .padding(.vertical, 12).padding(.horizontal, 14)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle())
                }
                .opacity(done ? 0.5 : 1)
                .padding(.vertical, 5)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.plain)
    }
}

private struct TripStopEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var stop: TripStop
    /// When it starts now, which a fixed time begins with.
    let from: Int
    let save: (TripStop) -> Void
    let delete: () -> Void

    /// Fine steps for short stops, wider ones past an hour.
    private func step(_ up: Bool) {
        let size = stop.minutes > 60 || up && stop.minutes == 60 ? 15 : 5
        stop.minutes = min(1440, max(5, stop.minutes + (up ? size : -size)))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名字", text: $stop.title)
                    TextField("备注", text: Binding(get: { stop.notes ?? "" }, set: { stop.notes = $0.isEmpty ? nil : String($0.prefix(TripStop.notesLimit)) }), axis: .vertical)
                        .lineLimit(2...)
                }
                Section {
                    Stepper("预计 " + Trip.length(stop.minutes)) { step(true) } onDecrement: { step(false) }
                    Toggle("固定时间", isOn: Binding(get: { stop.at != nil }, set: { stop.at = $0 ? from % 1440 : nil }))
                    if let at = stop.at {
                        DatePicker("几点", selection: Binding(get: { TripView.time(at) }, set: { stop.at = TripView.minutes($0) }),
                                   displayedComponents: .hourAndMinute)
                    }
                }
                Section { Button("删除这一站", role: .destructive) { delete(); dismiss() } }
            }
            .navigationTitle("这一站").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        stop.title = String(stop.title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(TripStop.titleLimit))
                        save(stop)
                        dismiss()
                    }
                    .disabled(stop.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct TripDayPicker: View {
    @Environment(\.dismiss) private var dismiss
    let day: Date?
    let pick: (Date?) -> Void
    @State private var date: Date

    init(day: Date?, pick: @escaping (Date?) -> Void) {
        (self.day, self.pick) = (day, pick)
        _date = State(initialValue: day ?? .now)
    }

    var body: some View {
        NavigationStack {
            VStack {
                DatePicker("日期", selection: $date, displayedComponents: .date).datePickerStyle(.graphical)
                if day != nil { Button("先不定日期") { pick(nil); dismiss() } }
                Spacer(minLength: 0)
            }
            .padding(.horizontal)
            .navigationTitle("哪天去").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("放进日历") { pick(Calendar.current.startOfDay(for: date)); dismiss() }
                }
            }
        }
        .presentationDetents([.height(540)])
    }
}

/// A line that can be ticked, as in the two ways of adding several stops at once.
private struct TripChoice: View {
    let title: String
    let detail: String
    let on: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 12) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title3)
                    .foregroundStyle(on ? CategoryColor.mint.accent : Color(.systemGray3))
                Text(title).foregroundStyle(Orbital.ink)
                Spacer(minLength: 8)
                Text(detail).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct TripTaskPicker: View {
    @EnvironmentObject private var store: ParcelStore
    @Environment(\.dismiss) private var dismiss
    let tasks: [WorkTask]
    let add: ([WorkTask]) -> Void
    /// In the order they were tapped, which is the order they go in.
    @State private var picked: [UUID] = []

    var body: some View {
        NavigationStack {
            List {
                ForEach([false, true], id: \.self) { wish in
                    let group = tasks.filter { ($0.isOptional == true) == wish }
                    if !group.isEmpty {
                        Section(wish ? "想做" : "必须做") {
                            ForEach(group) { task in
                                TripChoice(title: task.title, detail: Trip.length(max(5, min(1440, task.estimate))), on: picked.contains(task.id)) {
                                    if let index = picked.firstIndex(of: task.id) { picked.remove(at: index) } else { picked.append(task.id) }
                                }
                            }
                        }
                    }
                }
            }
            .overlay { if tasks.isEmpty { ContentUnavailableView("没有可以加的任务", systemImage: "checklist") } }
            .navigationTitle("从任务里选").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(picked.isEmpty ? "加入" : "加入 \(picked.count) 站") {
                        add(picked.compactMap { id in tasks.first { $0.id == id } })
                        dismiss()
                    }
                    .disabled(picked.isEmpty)
                }
            }
        }
    }
}

/// Says what to do, or pastes a travel guide, and 小P makes stops of it. Nothing is added before it is confirmed.
private struct TripAssistant: View {
    @EnvironmentObject private var login: CloudLogin
    @Environment(\.dismiss) private var dismiss
    let add: ([TripStop]) -> Void
    @State private var text = ""
    @State private var before = ""
    @State private var stops: [TripStop] = []
    @State private var skipped: Set<UUID> = []
    @State private var problem: String?
    @State private var busy = false
    @StateObject private var dictation = Dictation(longest: .seconds(60))
    @FocusState private var typing: Bool

    private var chosen: [TripStop] { stops.filter { !skipped.contains($0.id) } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("说说想去哪、做什么，或者粘贴一段攻略", text: $text, axis: .vertical)
                        .lineLimit(5...12).focused($typing).disabled(busy)
                    HStack {
                        Button(dictation.listening ? "说完了" : "语音输入", systemImage: dictation.listening ? "stop.fill" : "mic") {
                            typing = false
                            Task { await dictation.toggle() }
                        }
                        .foregroundStyle(Orbital.ink)
                        Spacer()
                        Button(busy ? "正在拆…" : "拆成几站") { Task { await sort() } }
                            .fontWeight(.semibold)
                            .disabled(busy || dictation.listening || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .buttonStyle(.borderless)
                } footer: {
                    if let problem = dictation.problem ?? problem { Text(problem) }
                }
                if !stops.isEmpty {
                    Section {
                        ForEach(stops) { stop in
                            TripChoice(title: stop.title, detail: (stop.at.map { Trip.clock($0) + " · " } ?? "") + Trip.length(stop.minutes),
                                       on: !skipped.contains(stop.id)) { skipped.formSymmetricDifference([stop.id]) }
                        }
                    }
                }
            }
            .navigationTitle("小P").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(chosen.isEmpty ? "加入" : "加入 \(chosen.count) 站") { add(chosen); dismiss() }.disabled(chosen.isEmpty || busy)
                }
            }
            .onAppear { typing = true }
            .onDisappear { if dictation.listening { dictation.stop() } }
            .onChange(of: dictation.listening) { _, on in if on { before = text.isEmpty ? "" : text + " " } }
            .onChange(of: dictation.text) { _, words in if !words.isEmpty { text = before + words } }
        }
    }

    private func sort() async {
        typing = false
        busy = true
        problem = nil
        defer { busy = false }
        skipped = []
        do {
            guard login.signedIn, AIConsent.given else { throw AIError.login }
            stops = try await GatewayAIService(accessToken: login.access()).trip(text)
            if stops.isEmpty { problem = "里面没看到要去的地方或要做的事。" }
        } catch AIError.tooLong {
            problem = "一次最多 \(GatewayAIService.tripLimit) 字，删掉一些再试。"
        } catch {
            stops = TripStop.split(text)
            problem = switch error {
            case AIError.login: "登录小P 后可以用 AI 拆，这次先按标点拆。"
            case AIError.quota: "今天的 AI 次数用完了，这次先按标点拆。"
            default: "AI 这次没接上，先按标点拆。"
            }
        }
    }
}

/// A 行程单 in the task list: a small line of dots, when it is, and what comes next.
struct TripCard: View {
    @EnvironmentObject private var store: ParcelStore
    let task: WorkTask
    let compact: Bool

    var body: some View {
        let rows = (task.trip ?? Trip()).rows
        let done = rows.filter { store.data.isDone($0.stop) }.count
        let next = rows.first { !store.data.isDone($0.stop) }
        let colour = store.data.settings.color(for: task.category).accent
        HStack(spacing: compact ? 4 : 8) {
            VStack(spacing: 0) {
                ForEach(0..<3, id: \.self) { index in
                    if index > 0 { Rectangle().fill(colour.opacity(0.45)).frame(width: 2, height: 7) }
                    // Start, on the way, there.
                    let on = index == 0 ? done > 0 : index == 1 ? done * 2 >= rows.count && done > 0 : done > 0 && next == nil
                    Circle().fill(on ? colour : .clear).overlay(Circle().strokeBorder(colour, lineWidth: 2)).frame(width: 9, height: 9)
                }
            }
            .frame(width: 30)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(task.title).font(compact ? .subheadline.weight(.semibold) : .headline).lineLimit(compact ? 1 : 2)
                Text(when(rows)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                if !compact, done > 0, let next { Text("下一站 " + next.stop.title).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            if !rows.isEmpty { Text("\(done)/\(rows.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private func when(_ rows: [Trip.Row]) -> String {
        guard let trip = task.trip, let day = trip.day else { return rows.isEmpty ? "日期待定" : "日期待定 · " + Trip.length(task.trip?.minutes ?? 0) }
        let label = TripView.dayLabel(day)
        return compact || rows.isEmpty ? label : "\(label) · \(Trip.clock(trip.start)) – \(Trip.clock(rows.last!.to))"
    }
}

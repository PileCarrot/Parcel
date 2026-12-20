import SwiftUI
import Charts

struct FocusView: View {
    @EnvironmentObject private var store: ParcelStore
    @Environment(\.dismiss) private var dismiss
    @State private var lastSession: FocusSession?
    @AppStorage(FocusSound.key) private var sound = FocusSound.off
    /// 给下一次的自己, edited during a rest and saved to the project when the rest view goes away.
    @State private var note = ""
    @FocusState private var editingNote: Bool

    private func project(of session: FocusSession) -> WorkTask? {
        let id = session.projectID ?? store.data.projectID(of: session.taskID)
        return store.data.tasks.first { $0.id == id }
    }

    private func saveNote() {
        guard let session = store.data.active ?? lastSession, session.mode != .work,
              let project = project(of: session) else { return }
        store.setNextStep(note, project: project.id)
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    if let session = store.data.active ?? lastSession {
                        let total = Double(session.total)
                        let remaining = store.data.active == nil ? 0 : max(0, total - session.elapsed(at: context.date))
                        let left = Int(ceil(remaining))
                        let resting = session.mode != .work
                        VStack(spacing: 12) {
                            Text(resting ? "休息一下" : session.title)
                                .font(.title2.weight(.semibold))
                                .multilineTextAlignment(.center)
                            if resting, let project = project(of: session) {
                                Text(project.title).font(.subheadline).foregroundStyle(.secondary)
                            }
                            ZStack {
                                Circle().strokeBorder(Orbital.ink.opacity(0.13), lineWidth: 11)
                                Circle().trim(from: 0, to: remaining / total)
                                    .stroke(resting ? Orbital.mint : Orbital.orange, style: StrokeStyle(lineWidth: 11, lineCap: .round))
                                    .rotationEffect(.degrees(-90))
                                    .padding(5.5)
                                Text(String(format: "%02d:%02d", left / 60, left % 60))
                                    .font(.system(size: 53, weight: .semibold, design: .monospaced))
                                    .minimumScaleFactor(0.5)
                                    .padding()
                            }
                            .aspectRatio(1, contentMode: .fit)
                            .frame(maxWidth: 255)
                            .accessibilityLabel("剩余 \(left / 60) 分钟 \(left % 60) 秒")
                            if !resting, let last = store.data.nextStep(for: session.taskID) {
                                NextStepCard(text: last.text, at: last.at)
                            }
                            if resting, project(of: session) != nil {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("给下一次的自己（可不填）").font(.subheadline.weight(.semibold))
                                    TextField("做到哪了，下次从哪开始", text: $note, axis: .vertical)
                                        .lineLimit(3...6)
                                        .focused($editingNote)
                                        .padding(12)
                                        .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                                        .onChange(of: note) {
                                            if note.count > WorkTask.nextStepLimit { note = String(note.prefix(WorkTask.nextStepLimit)) }
                                        }
                                    Text("下次开始这个项目时，会显示在倒计时下面。").font(.caption).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: 360)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: geometry.size.height * (resting ? 0.5 : 0.66))
                        .padding(.top, resting ? 64 : 0)
                        .padding(.bottom, resting ? 12 : 0)
                        VStack(spacing: 12) {
                            if left > 0 {
                                Button { store.togglePause() } label: {
                                    Text(session.runningSince == nil ? "继续" : "暂停")
                                        .frame(maxWidth: .infinity, minHeight: 32)
                                }
                                .buttonStyle(.borderedProminent).tint(Orbital.mint).foregroundStyle(Orbital.ink)
                            }
                            Button {
                                saveNote()
                                store.finish()
                                if store.data.active == nil { dismiss() }
                            } label: {
                                Text(resting ? "结束休息" : "结束").frame(maxWidth: .infinity, minHeight: 32)
                            }
                            .buttonStyle(.bordered)
                        }
                        .frame(maxWidth: 220)
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, 24)
                    }
                }
                .padding(.horizontal, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { editingNote = false }
            }
        }
        .overlay(alignment: .topLeading) {
            // The timer keeps running; the Today card offers 返回倒计时.
            if store.data.active != nil {
                Button { dismiss() } label: {
                    Label("收起", systemImage: "chevron.down")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Orbital.ink.opacity(0.7))
                .accessibilityLabel("收起，计时继续")
                .padding(.leading, 12)
            }
        }
        .overlay(alignment: .topTrailing) {
            Menu {
                Picker("专注声音", selection: $sound) {
                    ForEach(FocusSound.allCases) { Text($0.label).tag($0) }
                }
            } label: {
                Label(sound == .off ? "声音" : sound.label, systemImage: sound == .off ? "speaker.slash" : "speaker.wave.2")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(Orbital.ink.opacity(0.7))
            .accessibilityLabel("专注声音：\(sound.label)")
            .padding(.trailing, 12)
        }
        .background(Orbital.paper.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .interactiveDismissDisabled()
        .onChange(of: store.data.active, initial: true) { old, session in
            guard let session else { return }
            lastSession = session
            // A rest just began: start from the note already saved for this project.
            if session.mode != .work, old?.id != session.id {
                note = project(of: session)?.nextStep ?? ""
            }
        }
        .onChange(of: editingNote) { if !editingNote { saveNote() } }
        .onDisappear(perform: saveNote)
    }
}

struct DurationFields: View {
    @Binding var seconds: Int
    var body: some View {
        Stepper("分钟 \(seconds / 60)", value: Binding(get: { seconds / 60 }, set: {
            seconds = min(86400, $0 * 60 + seconds % 60)
        }), in: 0...1440)
        Stepper("秒 \(seconds % 60)", value: Binding(get: { seconds % 60 }, set: {
            seconds = min(86400, seconds / 60 * 60 + $0)
        }), in: 0...59)
    }
}

struct HistoryView: View {
    @EnvironmentObject private var store: ParcelStore
    @State private var period = Period.day
    @State private var anchor = Date()
    @State private var customStart = Calendar.current.startOfDay(for: .now)
    @State private var customEnd = Calendar.current.startOfDay(for: .now)
    @State private var draft: FocusRecord?

    private enum Period: String, CaseIterable {
        case day = "日", week = "周", month = "月", custom = "自定"

        var component: Calendar.Component {
            switch self {
            case .day, .custom: return .day
            case .week: return .weekOfYear
            case .month: return .month
            }
        }
    }

    private let palette: [Color] = [
        Orbital.mint, Orbital.orange, Color(red: 0.27, green: 0.49, blue: 0.44),
        Color(red: 0.71, green: 0.76, blue: 0.48), Color(red: 0.65, green: 0.67, blue: 0.82),
        Color(red: 0.83, green: 0.71, blue: 0.54)
    ]

    private var range: DateInterval {
        let calendar = Calendar.current
        if period != .custom { return calendar.dateInterval(of: period.component, for: anchor)! }
        let start = calendar.startOfDay(for: min(customStart, customEnd))
        let lastDay = calendar.startOfDay(for: max(customStart, customEnd))
        return DateInterval(start: start, end: calendar.date(byAdding: .day, value: 1, to: lastDay)!)
    }

    var body: some View {
        let all = store.data.records
        let calendar = Calendar.current
        let today = all.filter { calendar.isDateInToday($0.date) }
        let week = all.filter { calendar.isDate($0.date, equalTo: .now, toGranularity: .weekOfYear) }
        let records = all.filter { $0.date >= range.start && $0.date < range.end }.sorted { $0.date > $1.date }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 0) {
                    summary("今日专注", today)
                    Divider().padding(.vertical, 4)
                    summary("本周专注", week)
                }
                .padding(.vertical, 16)
                .background(.white, in: RoundedRectangle(cornerRadius: 18))
                card("专注时长分布") {
                    Picker("范围", selection: $period) {
                        ForEach(Period.allCases, id: \.self) { Text($0.rawValue) }
                    }.pickerStyle(.segmented)
                    if period == .custom {
                        DatePicker("开始", selection: $customStart, displayedComponents: .date)
                        DatePicker("结束", selection: $customEnd, displayedComponents: .date)
                    } else {
                        HStack {
                            shiftButton(-1, icon: "chevron.left", label: "上一时段")
                            Spacer()
                            dateLabel
                            Spacer()
                            shiftButton(1, icon: "chevron.right", label: "下一时段")
                        }
                    }
                    distribution(records)
                }
                journal(records)
            }.padding(16)
        }
        .background(Orbital.mint.opacity(0.22).ignoresSafeArea())
        .navigationTitle("日志")
        .toolbar {
            NavigationLink(destination: SettingsView()) { Label("设置", systemImage: "gearshape") }
            Button("补记", systemImage: "plus", action: addRecord)
        }
        .sheet(item: $draft) { RecordEditor(record: $0) }
    }

    private func journal(_ records: [FocusRecord]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("历史记录").font(.title3.bold())
                Spacer()
                Button("补记", action: addRecord).font(.subheadline)
            }
            if records.isEmpty {
                Text("这段时间还没有专注记录").foregroundStyle(.secondary)
            }
            ForEach(records) { record in
                Button { draft = record } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(journalLine(record))
                            .font(.subheadline.monospacedDigit())
                            .fixedSize(horizontal: false, vertical: true)
                        if let notes = record.notes, !notes.isEmpty {
                            Text("备注：\(notes)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white, in: RoundedRectangle(cornerRadius: 18))
    }

    private func addRecord() {
        draft = FocusRecord(date: period == .custom ? range.start : anchor)
    }

    private func journalLine(_ record: FocusRecord) -> String {
        let time = Date.FormatStyle().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
            .locale(Locale(identifier: "en_GB"))
        let date = record.date.formatted(Date.ISO8601FormatStyle(timeZone: .current).month().day().dateSeparator(.dash))
        let end = record.endedAt ?? record.date.addingTimeInterval(Double(record.seconds))
        let linkedTask = store.data.tasks.first { $0.id == record.taskID }
        let title: String
        if let task = linkedTask, let category = task.category, !record.title.hasPrefix("[") {
            title = "[\(category)]\(record.title)"
        } else {
            title = record.title
        }
        let endLabel = Calendar.current.isDate(record.date, inSameDayAs: end) ? end.formatted(time) :
            "\(end.formatted(Date.ISO8601FormatStyle(timeZone: .current).month().day().dateSeparator(.dash))) \(end.formatted(time))"
        return "\(date) \(record.date.formatted(time))—\(endLabel)\n工作 - \(title)"
    }

    private var dateLabel: some View {
        let last = range.end.addingTimeInterval(-1)
        return Group {
            if period == .day {
                Text(range.start, format: .dateTime.year().month().day())
            } else {
                Text("\(range.start.formatted(.dateTime.month().day())) – \(last.formatted(.dateTime.month().day()))")
            }
        }.font(.subheadline.monospacedDigit())
    }

    private func shiftButton(_ step: Int, icon: String, label: String) -> some View {
        Button {
            if let next = Calendar.current.date(byAdding: period.component, value: step, to: range.start) {
                anchor = next
            }
        } label: {
            Image(systemName: icon).frame(minWidth: 44, minHeight: 44)
        }.accessibilityLabel(label)
    }

    @ViewBuilder
    private func distribution(_ records: [FocusRecord]) -> some View {
        let total = seconds(records)
        let groups = Dictionary(grouping: records.filter { $0.seconds > 0 }, by: \.projectID)
        let ranked = groups.map { (id: $0.key, seconds: seconds($0.value)) }.sorted {
            if $0.seconds != $1.seconds { return $0.seconds > $1.seconds }
            return ($0.id?.uuidString ?? "") < ($1.id?.uuidString ?? "")
        }
        if total == 0 {
            ContentUnavailableView("暂无时长分布", systemImage: "chart.pie")
        } else {
            Chart(ranked.indices, id: \.self) { index in
                let group = ranked[index]
                SectorMark(angle: .value("专注时长", group.seconds), angularInset: ranked.count == 1 ? 0 : 1)
                    .foregroundStyle(palette[index % palette.count])
                    .accessibilityLabel(projectTitle(group.id))
                    .accessibilityValue(duration(group.seconds))
            }.frame(height: 210).padding(.vertical, 4)
            Text("合计 \(duration(total))").font(.subheadline.weight(.semibold))
            ForEach(ranked.indices, id: \.self) { index in
                let group = ranked[index]
                HStack {
                    Circle().fill(palette[index % palette.count]).frame(width: 9, height: 9)
                    Text(projectTitle(group.id))
                    Spacer(minLength: 8)
                    Text(duration(group.seconds))
                    Text((Double(group.seconds) / Double(total)).formatted(.percent.precision(.fractionLength(0...1))))
                        .foregroundStyle(.secondary)
                }.font(.subheadline.monospacedDigit())
            }
        }
    }

    private func projectTitle(_ id: UUID?) -> String {
        guard let id else { return "未归类" }
        return store.data.tasks.first { $0.id == id }?.title ?? "已删除项目"
    }

    private func seconds(_ records: [FocusRecord]) -> Int {
        records.reduce(0) { $0 + $1.seconds }
    }

    private func duration(_ seconds: Int) -> String {
        if seconds > 0 && seconds < 60 { return "\(seconds)秒" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)分" }
        return "\(minutes / 60)小时\(minutes % 60)分"
    }

    /// Half of the top card: a title, then how many sessions and how long.
    private func summary(_ title: String, _ records: [FocusRecord]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline).padding(.horizontal, 16)
            HStack(alignment: .top, spacing: 0) {
                metric("次数", "\(records.count)")
                metric("时长", duration(seconds(records)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(spacing: 6) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline.monospacedDigit())
                .minimumScaleFactor(0.65).lineLimit(1)
        }.frame(maxWidth: .infinity)
    }

    private func card<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white, in: RoundedRectangle(cornerRadius: 18))
    }
}

struct RecordEditor: View {
    @EnvironmentObject private var store: ParcelStore
    @Environment(\.dismiss) private var dismiss
    @State var record: FocusRecord

    var body: some View {
        NavigationStack {
            Form {
                TextField("标题", text: $record.title)
                DatePicker("记录时间", selection: $record.date)
                Picker("任务", selection: $record.taskID) {
                    Text("无").tag(UUID?.none)
                    ForEach(store.data.tasks) { Text($0.title).tag(Optional($0.id)) }
                    if let id = record.taskID, !store.data.tasks.contains(where: { $0.id == id }) {
                        Text("已删除任务").tag(Optional(id))
                    }
                }.onChange(of: record.taskID) { _, id in
                    let task = store.data.tasks.first { $0.id == id }
                    record.projectID = store.data.projectID(of: task?.id)
                    if let task { record.title = task.displayTitle }
                }
                DurationFields(seconds: $record.seconds)
                    .onChange(of: record.seconds) { record.endedAt = nil }
                    .onChange(of: record.date) { record.endedAt = nil }
                TextField("备注", text: Binding(get: { record.notes ?? "" }, set: {
                    record.notes = $0.isEmpty ? nil : $0
                }), axis: .vertical)
            }
            .navigationTitle("专注记录").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        if store.change({
                            $0.records.removeAll { $0.id == record.id }
                            $0.records.append(record)
                        }) { dismiss() }
                    }.disabled(record.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

/// The note left during the last rest on this project, shown under the countdown.
struct NextStepCard: View {
    let text: String
    let at: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("上次留给自己", systemImage: "text.bubble").font(.subheadline.weight(.semibold))
                Spacer()
                if let at {
                    Text(at.formatted(.dateTime.month().day().hour().minute().locale(Locale(identifier: "zh_CN"))))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(text).font(.body).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .frame(maxWidth: 360)
        .background(Orbital.mint.opacity(0.22), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

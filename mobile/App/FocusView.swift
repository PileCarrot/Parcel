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
    @EnvironmentObject private var login: CloudLogin
    /// Things that come to mind mid-focus: typed or said, kept on this phone until dealt with.
    @AppStorage(InboxNote.key) private var inboxData = Data()
    @State private var capture = ""
    @State private var beforeDictation = ""
    @State private var flash: String?
    @StateObject private var dictation = Dictation()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var capturing: Bool
    @State private var showingInbox = false
    @State private var asking: AssistantAsk?
    /// Picked in 随手记; the assistant opens once that sheet has gone.
    @State private var askAfterInbox: AssistantAsk?
    /// The note bar stays a small round button until tapped, so it does not sit there inviting other thoughts.
    @State private var captureOpen = false
    @AppStorage(FocusGoal.key) private var goal = ""
    @AppStorage(SeasonalSky.key) private var snow = true
    /// Where the open note bar is, so 小P can sit on it.
    @State private var barFrame: CGRect?
    /// Set for a moment before the bar goes down, so 小P hops off first.
    @State private var catLeaving = false
    /// The work session paused because the timer was put away; going back resumes it.
    @AppStorage("parcel.focus.pausedOnLeave") private var pausedOnLeave = ""

    private var inbox: [InboxNote] { InboxNote.decode(inboxData) }
    private var working: Bool { (store.data.active ?? lastSession)?.mode == .work }

    private func saveCapture() {
        dictation.stop()
        let text = capture.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        inboxData = InboxNote.encode(inbox + [InboxNote(text: String(text.prefix(500)))])
        capture = ""
        putAway()
        flash = "记下了，休息时再处理"
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            flash = nil
        }
    }

    private func closeCapture() {
        dictation.stop()
        putAway()
    }

    /// Puts the note bar away; when 小P is sitting on it, it hops down first.
    private func putAway() {
        let catUp = captureOpen && !catLeaving && store.data.active?.mode == .work && !reduceMotion
        guard catUp else { capturing = false; captureOpen = false; return }
        catLeaving = true
        Task {
            try? await Task.sleep(for: .seconds(0.45))
            capturing = false
            captureOpen = false
            catLeaving = false
        }
    }

    private func askAssistant() {
        dictation.stop()
        let text = capture.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        // Without a login and a yes to AI, the assistant can only hold it as a draft: keep a copy in 随手记 too.
        if !(login.signedIn && AIConsent.given) { inboxData = InboxNote.encode(inbox + [InboxNote(text: String(text.prefix(500)))]) }
        capture = ""
        capturing = false
        captureOpen = false
        asking = AssistantAsk(text: text)
    }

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
                                // Focus has no ring: the whole background fills up instead (FocusFill).
                                if resting {
                                    Circle().strokeBorder(Orbital.ink.opacity(0.13), lineWidth: 11)
                                    Circle().trim(from: 0, to: remaining / total)
                                        .stroke(Orbital.mint, style: StrokeStyle(lineWidth: 11, lineCap: .round))
                                        .rotationEffect(.degrees(-90))
                                        .padding(5.5)
                                } else {
                                    Color.clear  // keeps the square the ring used to fill
                                }
                                Text(String(format: "%02d:%02d", left / 60, left % 60))
                                    .font(.system(size: resting ? 53 : 64, weight: .semibold, design: .monospaced))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.5)
                                    .padding()
                            }
                            .aspectRatio(1, contentMode: .fit)
                            .frame(maxWidth: 255)
                            .accessibilityLabel("剩余 \(left / 60) 分钟 \(left % 60) 秒")
                            if !resting, !goal.isEmpty {
                                Label(goal, systemImage: "flag")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(Orbital.ink.opacity(0.75))
                                    .multilineTextAlignment(.center)
                            }
                            if !resting, let last = store.data.nextStep(for: session.taskID) {
                                NextStepCard(text: last.text, at: last.at, fill: Color.white.opacity(0.3))
                            }
                            if !resting, let words = store.data.confession(session.confessionID) {
                                VStack(spacing: 4) {
                                    Text(words.intro(now: context.date)).font(.caption).foregroundStyle(Orbital.ink.opacity(0.55))
                                    Text("「\(words.text)」").font(.system(.callout, design: .serif))
                                        .foregroundStyle(Orbital.ink.opacity(0.8))
                                }
                                .multilineTextAlignment(.center)
                                .padding(.top, 4)
                                .accessibilityElement(children: .combine)
                            }
                            if resting, !inbox.isEmpty {
                                Button { showingInbox = true } label: {
                                    Label("随手记了 \(inbox.count) 件事，现在处理一下？", systemImage: "tray.full")
                                        .font(.subheadline.weight(.medium))
                                        .padding(.horizontal, 14).padding(.vertical, 10)
                                        .background(Color.white, in: Capsule())
                                }
                                .buttonStyle(.plain)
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
                                .buttonStyle(.borderedProminent)
                                .tint(resting ? Orbital.mint : Orbital.deep)
                                .foregroundStyle(resting ? Orbital.ink : .white)
                            }
                            Button {
                                saveNote()
                                store.finish()
                                if store.data.active == nil { dismiss() }
                            } label: {
                                Text(resting ? "结束休息" : "结束").frame(maxWidth: .infinity, minHeight: 32)
                            }
                            .buttonStyle(.bordered)
                            .tint(resting ? nil : Color.white)
                            .foregroundStyle(Orbital.ink)
                        }
                        .frame(maxWidth: 220)
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, 24)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 72) // room for the note bar
            }
            .scrollDismissesKeyboard(.interactively)
        }
        // The timer stays put while typing a quick note; only the note bar rides up with the keyboard.
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { editingNote = false; capturing = false }
            }
        }
        // Open, a tap anywhere else puts the note bar away (anything typed stays for next time).
        .overlay {
            if captureOpen || dictation.listening {
                Color.black.opacity(0.001).ignoresSafeArea().onTapGesture(perform: closeCapture)
            }
        }
        // 小P lives along the bottom; when the note bar comes up it gets lifted onto it, and hops off before it goes.
        .overlay {
            if let session = store.data.active, session.mode == .work {
                FocusBuddy(session: session,
                           perch: captureOpen && !catLeaving ? barFrame : nil,
                           onBlank: closeCapture,
                           snowy: snow && SeasonalSky.winter && !reduceMotion)
                    .ignoresSafeArea()
            }
        }
        .overlay(alignment: .bottom) {
            if store.data.active != nil { captureArea }
        }
        .sheet(isPresented: $showingInbox, onDismiss: {
            asking = askAfterInbox
            askAfterInbox = nil
        }) { InboxView(ask: { askAfterInbox = AssistantAsk(text: $0) }) }
        .sheet(item: $asking) { AssistantView(opening: $0.text) }
        .onChange(of: dictation.listening) { _, on in
            if on { beforeDictation = capture.isEmpty ? "" : capture + " " }
            // Listening takes the audio session; give the focus sound back afterwards.
            else { FocusAudio.shared.sync(store.data.active, sound: sound) }
        }
        .onChange(of: dictation.text) { _, words in
            if !words.isEmpty { capture = beforeDictation + words }
        }
        .overlay(alignment: .topLeading) {
            // A work timer pauses while put away; the Today card offers 返回倒计时, which picks it up again.
            if store.data.active != nil {
                Button { dismiss() } label: {
                    Label("收起", systemImage: "chevron.down")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Orbital.ink.opacity(0.7))
                .accessibilityLabel("收起，计时暂停")
                .padding(.leading, 12)
            }
        }
        .overlay(alignment: .topTrailing) {
            Menu {
                MenuPicker("专注声音", selection: $sound) {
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
        .overlay { CelebrationOverlay() }
        // Focus keeps the colour of the Today card it grew out of; a rest goes back to paper.
        .background {
            if working, let session = store.data.active ?? lastSession {
                FocusFill(session: session, running: store.data.active != nil,
                          base: Scheduler.pressure(store.data).cardColor)
                if snow { SeasonalSky() }
            } else {
                Orbital.paper.ignoresSafeArea()
            }
        }
        .animation(.easeInOut(duration: 0.6), value: working)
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
        .onDisappear {
            saveNote()
            dictation.stop()
            // Put away mid-work: the countdown waits until the timer is opened again.
            if let session = store.data.active, session.mode == .work, session.runningSince != nil {
                store.togglePause()
                pausedOnLeave = session.id.uuidString
            }
        }
        .onAppear {
            if let session = store.data.active, session.runningSince == nil,
               pausedOnLeave == session.id.uuidString {
                store.togglePause()
            }
            pausedOnLeave = ""
        }
    }

    /// Closed: a round speech-bubble button. Open: the note bar.
    @ViewBuilder private var captureArea: some View {
        Group {
            if captureOpen || dictation.listening {
                captureBar.transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                HStack(spacing: 10) {
                    Spacer()
                    if let flash {
                        Text(flash).font(.footnote.weight(.medium))
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(Color.white.opacity(0.85), in: Capsule())
                            .transition(.opacity)
                    }
                    Button {
                        captureOpen = true
                        capturing = true
                    } label: {
                        Image(systemName: "text.bubble")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(Orbital.ink.opacity(0.75))
                            .frame(width: 54, height: 54)
                            .background(Color.white.opacity(0.9), in: Circle())
                            .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("随手记")
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 52) // above 小P, who lives on the bottom edge
                .transition(.opacity)
            }
        }
        .animation(.spring(duration: 0.3), value: captureOpen)
        .animation(.easeInOut(duration: 0.25), value: flash)
        .onChange(of: capturing) {
            if !capturing, capture.isEmpty, !dictation.listening { captureOpen = false }
        }
    }

    /// One line at the bottom: write or say what came up, then keep it for later or hand it to the assistant.
    private var captureBar: some View {
        let text = capture.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(spacing: 6) {
            if let problem = dictation.problem {
                Text(problem).font(.footnote).foregroundStyle(Orbital.orange)
                    .onTapGesture { dictation.problem = nil }
            }
            HStack(spacing: 8) {
                Button { Task { await dictation.toggle() } } label: {
                    Image(systemName: dictation.listening ? "stop.circle.fill" : "mic.circle")
                        .font(.system(size: 28))
                        .foregroundStyle(dictation.listening ? Orbital.orange : Orbital.ink.opacity(0.75))
                        .symbolEffect(.pulse, isActive: dictation.listening)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(dictation.listening ? "停止听写" : "语音随手记")
                TextField(dictation.listening ? "在听…（最长 30 秒）" : "记一下，休息时再处理", text: $capture, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($capturing)
                    .submitLabel(.done)
                    .onSubmit(saveCapture)
                if !text.isEmpty {
                    Button(action: saveCapture) {
                        Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 20))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("记下，稍后处理")
                    Button(action: askAssistant) {
                        Image(systemName: "sparkles").font(.system(size: 20))
                            .foregroundStyle(Orbital.ink)
                            .frame(width: 34, height: 34)
                            .background(Orbital.mint, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("交给助手，直接加成任务")
                } else {
                    if !inbox.isEmpty {
                        Button { showingInbox = true } label: {
                            Label("\(inbox.count)", systemImage: "tray.full")
                                .font(.subheadline.weight(.medium).monospacedDigit())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("随手记 \(inbox.count) 条")
                    }
                    Button(action: closeCapture) {
                        Image(systemName: "chevron.down.circle.fill").font(.system(size: 24))
                            .foregroundStyle(Orbital.ink.opacity(0.35))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("收起随手记")
                }
            }
            .foregroundStyle(Orbital.ink.opacity(0.75))
            .padding(.leading, 10).padding(.trailing, 8).padding(.vertical, 8)
            .background(Color.white, in: Capsule())
            .shadow(color: .black.opacity(0.06), radius: 6, y: 2)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { barFrame = $0 }
            .onDisappear { barFrame = nil }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
    }
}

/// Something noted during a focus session, kept on this phone until it is dealt with.
struct InboxNote: Codable, Identifiable, Equatable {
    static let key = "focusInbox"
    var id = UUID()
    var text: String
    var at = Date()

    static func decode(_ data: Data) -> [InboxNote] { (try? JSONDecoder().decode([InboxNote].self, from: data)) ?? [] }
    static func encode(_ notes: [InboxNote]) -> Data { (try? JSONEncoder().encode(notes)) ?? Data() }
}

struct AssistantAsk: Identifiable {
    let id = UUID()
    let text: String
}

/// The notes from focus sessions: hand them to the assistant, keep one as a task, or let it go.
struct InboxView: View {
    @EnvironmentObject private var store: ParcelStore
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var login: CloudLogin
    @AppStorage(InboxNote.key) private var inboxData = Data()
    let ask: (String) -> Void

    private var notes: [InboxNote] { InboxNote.decode(inboxData) }

    private func remove(_ ids: Set<UUID>) {
        inboxData = InboxNote.encode(notes.filter { !ids.contains($0.id) })
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(notes) { note in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(note.text)
                            Text(note.at, format: .dateTime.month().day().hour().minute())
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .swipeActions(edge: .trailing) {
                            Button("删掉", role: .destructive) { remove([note.id]) }.tint(.red)
                        }
                        .swipeActions(edge: .leading) {
                            Button("加成任务") {
                                var task = WorkTask(title: String(note.text.prefix(100)))
                                task.estimate = store.data.settings.work
                                if store.change(source: .user, { $0.addTask(task); $0.previousPlan = nil }) { remove([note.id]) }
                            }
                            .tint(Orbital.mint)
                        }
                        .contextMenu {
                            Button("交给助手", systemImage: "sparkles") {
                                // Signed out or not agreed to AI yet, the assistant only keeps it as a draft, so the note stays here.
                                if login.signedIn && AIConsent.given { remove([note.id]) }
                                dismiss()
                                ask(note.text)
                            }
                        }
                    }
                } footer: {
                    Text("向右滑加成任务（进「待分类」），向左滑删掉，长按交给助手。只存在这台手机上。")
                }
                if notes.count > 1 {
                    Button("全部交给助手", systemImage: "sparkles") {
                        let all = notes.map(\.text).joined(separator: "\n")
                        if login.signedIn && AIConsent.given { remove(Set(notes.map(\.id))) }
                        dismiss()
                        ask(all)
                    }
                }
            }
            .overlay { if notes.isEmpty { ContentUnavailableView("都处理完了", systemImage: "tray") } }
            .navigationTitle("随手记").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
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
    /// Its tab is the one shown.
    let visible: Bool
    @State private var page: Page?
    @State private var confession = ""
    @State private var editingSettings = false
    @EnvironmentObject private var store: ParcelStore
    @State private var period = Period.day
    @State private var anchor = Date()
    @State private var customStart = Calendar.current.startOfDay(for: .now)
    @State private var customEnd = Calendar.current.startOfDay(for: .now)
    @State private var draft: FocusRecord?
    @AppStorage(ConfessionRoom.nameKey) private var roomName = ""
    @AppStorage(ConfessionRoom.iconKey) private var roomIcon = ConfessionRoom.defaultIcon

    private enum Page: Hashable { case confessions, settings }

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
                Button { page = .confessions } label: {
                    HStack(spacing: 12) {
                        Image(systemName: roomIcon).font(.title3).frame(width: 28)
                        Text(ConfessionRoom.shown(roomName)).font(.headline)
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(16)
                    .background(.white, in: RoundedRectangle(cornerRadius: 18))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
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
            Button("设置", systemImage: "gearshape") { page = .settings }.tint(Orbital.ink)
            Button("补记", systemImage: "plus", action: addRecord).tint(Orbital.ink)
        }
        .sheet(item: $draft) { RecordEditor(record: $0) }
        .navigationDestination(item: $page) { page in
            switch page {
            case .confessions: ConfessionView(text: $confession)
            case .settings: SettingsView(holdsEdits: $editingSettings)
            }
        }
        // Coming back to this tab starts at the journal. Words not put in yet are kept, and so are unsaved settings.
        .onChange(of: visible) { if !visible, !(page == .settings && editingSettings) { page = nil } }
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
        }.tint(Orbital.ink).accessibilityLabel(label)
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
                MenuPicker("任务", selection: $record.taskID) {
                    Text("无").tag(UUID?.none)
                    ForEach(store.data.tasks.filter { $0.trip == nil || $0.id == record.taskID }) { Text($0.title).tag(Optional($0.id)) }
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
    var fill = Orbital.mint.opacity(0.22)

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
        .background(fill, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

/// A short "well done" between a finished focus session and the rest after it.
@MainActor
final class Celebration: ObservableObject {
    static let shared = Celebration()
    struct Shown: Equatable { let id = UUID(); let count: Int }
    @Published var shown: Shown?

    func show(count: Int) {
        let next = Shown(count: count)
        shown = next
        Task {
            try? await Task.sleep(for: .seconds(2.8))
            if shown == next { shown = nil }
        }
    }
}

struct CelebrationOverlay: View {
    @ObservedObject private var celebration = Celebration.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let shown = celebration.shown {
                Color.black.opacity(0.08).ignoresSafeArea()
                    .onTapGesture { celebration.shown = nil }
                    .transition(.opacity)
                if !reduceMotion { Confetti().id(shown.id).allowsHitTesting(false).transition(.opacity) }
                VStack(spacing: 6) {
                    Text("🍅").font(.system(size: 54)).accessibilityHidden(true)
                    Text("完成一个番茄！").font(.title2.bold())
                    Text("今天第 \(shown.count) 个 · 休息一下吧").font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 32).padding(.vertical, 24)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 24))
                .shadow(color: .black.opacity(0.12), radius: 18, y: 6)
                .transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
                .onTapGesture { celebration.shown = nil }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isModal)
            }
        }
        .animation(.spring(duration: 0.45, bounce: 0.4), value: celebration.shown)
        .sensoryFeedback(.success, trigger: celebration.shown?.id) { _, new in new != nil }
    }
}

/// Paper bits thrown up from the middle of the screen, falling and turning.
struct Confetti: View {
    private struct Piece {
        let vx = Double.random(in: -420...420), vy = Double.random(in: -1050...(-450))
        let spin = Double.random(in: -9...9), tilt = Double.random(in: 0...(2 * .pi))
        let wobble = Double.random(in: 4...9), size = Double.random(in: 7...12)
        let round = Bool.random()
        let color = [Orbital.mint, Orbital.orange, Color(red: 0.98, green: 0.80, blue: 0.30),
                     Color(red: 0.72, green: 0.62, blue: 0.95), Color(red: 0.98, green: 0.58, blue: 0.70)].randomElement()!
    }
    @State private var pieces = (0..<110).map { _ in Piece() }
    @State private var start = Date()
    private let length = 2.6

    var body: some View {
        TimelineView(.animation) { context in
            Canvas { canvas, size in
                let t = context.date.timeIntervalSince(start)
                guard t < length else { return }
                let fade = min(1, (length - t) / 0.6)
                for piece in pieces {
                    let x = size.width / 2 + piece.vx * t + sin(t * piece.wobble + piece.tilt) * 12
                    let y = size.height * 0.42 + piece.vy * t + 0.5 * 1500 * t * t
                    guard y < size.height + 20 else { continue }
                    var bit = canvas
                    bit.opacity = fade
                    bit.translateBy(x: x, y: y)
                    bit.rotate(by: .radians(piece.tilt + piece.spin * t))
                    // Flipping paper: the width shrinks and grows as it turns over.
                    let w = piece.size * (piece.round ? 1 : abs(cos(t * piece.wobble)) * 0.8 + 0.2)
                    let h = piece.round ? piece.size : piece.size * 1.6
                    let rect = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
                    bit.fill(piece.round ? Path(ellipseIn: rect) : Path(roundedRect: rect, cornerRadius: 2),
                             with: .color(piece.color))
                }
            }
        }
        .ignoresSafeArea()
    }
}

/// Focus progress as the whole screen: a paler shade comes down from the top, and when the time is up
/// the screen is all pale. The colour itself runs from deeper at the top to lighter at the bottom.
private struct FocusFill: View {
    let session: FocusSession
    let running: Bool
    let base: Color

    /// 0 at noon, 1 from nine in the evening to six in the morning, easing in between.
    static func dusk(_ date: Date, calendar: Calendar = .current) -> Double {
        let hour = Double(calendar.component(.hour, from: date)) + Double(calendar.component(.minute, from: date)) / 60
        let away = hour < 12 ? (12 - hour) / 6 : (hour - 12) / 9
        return (1 - cos(.pi * min(1, away))) / 2
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let done = running
                ? FocusSession.shownProgress(elapsed: session.elapsed(at: context.date), total: Double(session.total)) : 1
            let dusk = Self.dusk(context.date)
            let evening = Color(red: 0.40, green: 0.60, blue: 0.74)   // a calm blue the card colour leans to
            let top = base.mix(with: evening, by: 0.12 + 0.43 * dusk)
            let bottom = base.mix(with: evening, by: 0.25 * dusk).mix(with: .white, by: 0.42 - 0.17 * dusk)
            GeometryReader { geometry in
                ZStack(alignment: .top) {
                    LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)
                    Color.white.opacity(0.4)
                        .frame(height: geometry.size.height * done)
                        .frame(maxWidth: .infinity)
                }
                .animation(.linear(duration: 0.5), value: done)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

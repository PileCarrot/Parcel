import SwiftUI
import UniformTypeIdentifiers

struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var bytes: Data
    init(bytes: Data) { self.bytes = bytes }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else {
            throw DataError.invalid("无法读取备份文件")
        }
        self.bytes = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}

struct SettingsView: View {
    /// Set when it isn't pushed: what takes it away.
    var close: (() -> Void)?
    /// Tells the page under it whether leaving would lose edits.
    var holdsEdits: Binding<Bool> = .constant(false)
    @EnvironmentObject private var store: ParcelStore
    @EnvironmentObject private var login: CloudLogin
    @AppStorage("shareMealPlansAI") private var shareMeals = false
    @EnvironmentObject private var autoSync: AutoSync
    @AppStorage("syncLifeRecords") private var syncLife = false
    @AppStorage(AutoSync.key) private var syncAutomatically = true
    @State private var settings = Settings()
    @AppStorage(FocusChime.key) private var chime = FocusChime.cheer
    @AppStorage(LaunchView.enabledKey) private var launchEnabled = true
    @AppStorage(BuddyTone.key) private var buddyTone = BuddyTone.gentle
    @AppStorage(SeasonalSky.key) private var snow = true
    @State private var loaded = false
    @State private var askSave = false
    @Environment(\.dismiss) private var dismiss

    private var unsaved: Bool { loaded && settings != store.data.settings }

    private func leave() { if let close { close() } else { dismiss() } }

    @discardableResult
    private func save() -> Bool {
        guard store.change({ $0.settings = settings }) else { return false }
        store.notice = "设置已保存"
        return true
    }

    private var categories: [String] { Set(store.data.tasks.compactMap(\.category)).sorted() }
    @State private var exporting = false
    @State private var importing = false
    @State private var document: BackupDocument?
    @State private var backup: ParcelData?
    @State private var confirm = false

    @State private var leaving = false

    private var accountSection: some View {
        Section {
            if login.signedIn {
                LabeledContent("已登录", value: login.email ?? "")
                Button("退出登录") { leaving = true }
            } else {
                NavigationLink("登录") { AccountView() }
            }
        } header: { Text("账号") } footer: {
            if !login.signedIn { Text("不登录也能用。同步和小P需要登录。") }
        }
        .confirmationDialog("退出登录？", isPresented: $leaving, titleVisibility: .visible) {
            Button("退出登录") { login.signOut() }
            Button("取消", role: .cancel) {}
        } message: { Text("任务和记录会留在这台手机上，只是不再同步。") }
    }

    var body: some View {
        Form {
            if Onboarding.enabled { accountSection }
            Section {
                NavigationLink(destination: ManualView()) {
                    LabeledContent("我的说明书", value: "\((store.data.manual ?? "").count)/\(ParcelData.manualLimit)")
                }
            } footer: {
                Text("写下什么话能鼓励你、状态差的时候什么对你有用。Parcel 会在合适的时候拿出来。")
            }
            Section("番茄钟") {
                Stepper("专注 \(settings.work) 分钟", value: $settings.work, in: 1...180)
                Stepper("短休 \(settings.rest) 分钟", value: $settings.rest, in: 1...180)
                Stepper("长休 \(settings.longRest) 分钟", value: $settings.longRest, in: 1...180)
                MenuPicker("结束提示音", selection: $chime) {
                    ForEach(FocusChime.allCases) { Text($0.label).tag($0) }
                }
                .onChange(of: chime) { FocusAudio.shared.chime(chime) }
                Toggle("开始前的启动清单", isOn: $launchEnabled)
                MenuPicker("小P说话", selection: $buddyTone) {
                    ForEach(BuddyTone.allCases) { Text($0.label).tag($0) }
                }
                Toggle("冬天飘雪", isOn: $snow)
            }
            Section {
                DatePicker("每天开始", selection: time($settings.availableFrom), displayedComponents: .hourAndMinute)
                DatePicker("每天结束", selection: time($settings.availableUntil), displayedComponents: .hourAndMinute)
                Stepper("休息间隔 \(settings.breakMinutes) 分钟", value: $settings.breakMinutes, in: 0...120)
                Stepper(settings.dailyPomodoroCap == 0 ? "每天番茄不设上限" : "每天最多 \(settings.dailyPomodoroCap) 个番茄",
                        value: $settings.dailyPomodoroCap, in: 0...40)
                Stepper("最多排满空闲时间的 \(Int((settings.fillRatio * 100).rounded()))%",
                        value: Binding(get: { Int((settings.fillRatio * 100).rounded()) },
                                       set: { settings.fillRatio = Double($0) / 100 }),
                        in: 10...100, step: 5)
                MenuPicker("优先匹配精力", selection: $settings.preferredEnergy) {
                    ForEach(Energy.allCases, id: \.self) { Text($0.rawValue) }
                }
            } header: { Text("排程") } footer: {
                Text("两个上限取较小的那个。没做完的会自动往后排。")
            }
            if !categories.isEmpty {
                Section {
                    ForEach(categories, id: \.self) { category in
                        MenuPicker(category, selection: Binding(
                            get: { settings.color(for: category) },
                            set: { settings.categoryColors[category] = $0 })) {
                            ForEach(CategoryColor.allCases, id: \.self) { colour in
                                // A plain symbol would be drawn in the menu's one colour; the swatch keeps its own.
                                Label { Text(colour.label) } icon: { Image(uiImage: colour.swatch) }
                                    .tag(colour)
                            }
                        }
                    }
                } header: { Text("大类颜色") } footer: {
                    Text("日历和任务列表里按大类上色。饭点是黄色，睡觉是蓝色。")
                }
            }
            Section {
                DatePicker("想做时段开始", selection: time($settings.wishFrom), displayedComponents: .hourAndMinute)
                DatePicker("想做时段结束", selection: time($settings.wishUntil), displayedComponents: .hourAndMinute)
                MenuPicker("逾期后自动删除", selection: $settings.wishExpiryDays) {
                    Text("当天").tag(0)
                    Text("隔天").tag(1)
                    Text("三个月后").tag(90)
                    Text("不删除").tag(-1)
                }
            } header: { Text("想做") } footer: {
                Text("所有截止日期前都还留有预估时间 \(settings.wishSafetyFactor.formatted()) 倍的余量时，想做才排进这个时段；不够时先排必须做的。")
            }
            Section {
                ForEach($settings.meals) { $meal in
                    HStack {
                        TextField("名称", text: $meal.name).frame(maxWidth: 90)
                            .onChange(of: meal.name) { _, value in
                                if value.count > MealSlot.nameLimit { meal.name = String(value.prefix(MealSlot.nameLimit)) }
                            }
                        DatePicker("时间", selection: time($meal.start), displayedComponents: .hourAndMinute).labelsHidden()
                        Spacer()
                        Stepper("\(meal.minutes) 分钟", value: $meal.minutes, in: 10...180, step: 10)
                            .font(.subheadline).fixedSize()
                    }
                }
                .onDelete { settings.meals.remove(atOffsets: $0) }
                if settings.meals.count < 8 {
                    Button("添加一餐", systemImage: "plus") {
                        settings.meals.append(MealSlot(name: "夜宵", start: 22 * 60, minutes: 30))
                    }
                }
            } header: { Text("饭点") } footer: {
                Text("饭点像固定日程一样占住时间。到点没点「吃完了」会往后顺延，最多 \(Meals.grace / 60) 小时；每天凌晨 \(Meals.dayStart / 60) 点换日。向左滑可以删掉一餐。")
            }
            Section {
                DatePicker("睡觉", selection: time($settings.sleepFrom), displayedComponents: .hourAndMinute)
                DatePicker("起床", selection: time($settings.sleepUntil), displayedComponents: .hourAndMinute)
            } header: { Text("睡觉") } footer: {
                Text("到睡觉时间，今日页会显示睡觉卡片，点「晚安」记下入睡时间。所有截止日期前还留有预估时间 \(settings.sleepSafetyFactor.formatted()) 倍的余量时才会提醒睡觉。")
            }
            Section {
                Button { save() } label: {
                    Text(unsaved ? "保存设置" : "设置已保存").font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.borderedProminent)
                .tint(Orbital.link)
                .disabled(!unsaved || !settings.isValid)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
            Section {
                Toggle("向 AI 提供饭点和饮食计划", isOn: $shareMeals)
                Toggle("同步饮食与睡眠记录", isOn: $syncLife)
                Toggle("自动同步", isOn: $syncAutomatically)
                Button(autoSync.running ? "同步中…" : "立即同步") { autoSync.request(store, login, manual: true) }
                    .disabled(autoSync.running || !store.canEdit || !login.signedIn)
                if !autoSync.status.isEmpty { Text(autoSync.status).font(.caption) }
            } header: { Text("隐私与同步") } footer: {
                Text(login.signedIn
                     ? "登录后，打开 App、离开 App 和修改后几秒会自动合并任务、分支、事件、专注记录和目标。关闭生活记录同步不会清除已上传的副本。聊天中主动输入的内容仍会发送给 AI。"
                     : Onboarding.enabled ? "登录后才能同步。" : "在小P里登录后才能同步。")
            }
            Section("备份") {
                Button("导出备份") {
                    do {
                        document = BackupDocument(bytes: try store.data.encoded())
                        exporting = true
                    } catch { store.error = error.localizedDescription }
                }.disabled(!store.canEdit)
                Button("导入备份") { importing = true }
            }
        }
        .navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
        .gesture(RightEdgeSwipe(enabled: close != nil) { if unsaved { askSave = true } else { leave() } })
        .onChange(of: unsaved) { holdsEdits.wrappedValue = unsaved }
        .onDisappear { holdsEdits.wrappedValue = false }
        // Load once: coming back from a sub-page must not wipe edits not saved yet.
        .onAppear { if !loaded { settings = store.data.settings; loaded = true } }
        // Another account's settings came in underneath: follow them, unless there are edits here.
        .onChange(of: store.data.settings) { old, new in if settings == old { settings = new } }
        .navigationBarBackButtonHidden(unsaved)
        .toolbar {
            if unsaved || close != nil {
                ToolbarItem(placement: .topBarLeading) {
                    Button { if unsaved { askSave = true } else { leave() } } label: { Label("返回", systemImage: "chevron.backward") }
                        .tint(Orbital.ink)
                }
            }
            if unsaved {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") { save() }.fontWeight(.semibold).tint(Orbital.link).disabled(!settings.isValid)
                }
            }
        }
        .confirmationDialog("设置改了还没保存", isPresented: $askSave, titleVisibility: .visible) {
            Button("保存并返回") { if save() { leave() } }.disabled(!settings.isValid)
            Button("不保存", role: .destructive) { settings = store.data.settings; leave() }
            Button("继续修改", role: .cancel) {}
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: "Parcel-Mobile") {
            if case .failure(let error) = $0 { store.error = error.localizedDescription }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) {
            switch $0 {
            case .success(let url):
                backup = store.readBackup(url)
                confirm = backup != nil
            case .failure(let error): store.error = error.localizedDescription
            }
        }
        .confirmationDialog("用备份替换当前数据？", isPresented: $confirm, titleVisibility: .visible) {
            Button("恢复备份", role: .destructive) {
                if let backup { store.restore(backup); settings = store.data.settings }
                backup = nil
            }
            Button("取消", role: .cancel) { backup = nil }
        } message: {
            if let backup {
                Text("\(backup.tasks.count) 项任务 · \(backup.events.count) 个事件 · \(backup.records.count) 条记录")
            }
        }
    }

    private func time(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding(get: {
            Calendar.current.date(bySettingHour: minutes.wrappedValue / 60, minute: minutes.wrappedValue % 60,
                                  second: 0, of: .now) ?? .now
        }, set: {
            let components = Calendar.current.dateComponents([.hour, .minute], from: $0)
            minutes.wrappedValue = (components.hour ?? 0) * 60 + (components.minute ?? 0)
        })
    }
}

/// Signing in from Settings; goes back once it is done.
private struct AccountView: View {
    @EnvironmentObject private var login: CloudLogin
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form { LoginSections() }
            .navigationTitle("登录").navigationBarTitleDisplayMode(.inline)
            .onChange(of: login.signedIn) { if login.signedIn { dismiss() } }
    }
}

/// A swipe in from the right edge: pushes a page that came from the left back out.
private struct RightEdgeSwipe: UIGestureRecognizerRepresentable {
    let enabled: Bool
    let action: () -> Void

    func makeUIGestureRecognizer(context: Context) -> UIScreenEdgePanGestureRecognizer {
        let pan = UIScreenEdgePanGestureRecognizer()
        pan.edges = .right
        pan.isEnabled = enabled
        return pan
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIScreenEdgePanGestureRecognizer, context: Context) {
        guard recognizer.state == .ended else { return }
        if recognizer.translation(in: recognizer.view).x < -60 || recognizer.velocity(in: recognizer.view).x < -400 { action() }
    }
}

/// 我的说明书: what helps the user, in their own words.
struct ManualView: View {
    /// Off until the user turns it on: the manual is personal, and it goes to DeepSeek.
    static let shareKey = "shareManualAI"
    @AppStorage(Self.shareKey) private var share = false
    @EnvironmentObject private var store: ParcelStore
    @State private var text = ""

    var body: some View {
        Form {
            Section {
                TextEditor(text: $text).frame(minHeight: 260)
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(text.count)/\(ParcelData.manualLimit) 字").monospacedDigit()
                        .foregroundStyle(text.count > ParcelData.manualLimit ? Orbital.orange : .secondary)
                    Text("比如：做完难的任务后想听到哪句话；状态差的时候先做什么会好一点。在排程助手里长按你说的话，也可以写进这里。")
                }
            }
            Section {
                Toggle("让小P参考说明书", isOn: $share)
            } footer: {
                Text("打开后，每次和小P说话都会把已保存的说明书一起发给 DeepSeek，小P会照着你写的方式回应你。它不会因此改动任务或排程。关掉后不再发送。")
            }
        }
        .navigationTitle("我的说明书").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    store.change { $0.manual = trimmed.isEmpty ? nil : trimmed }
                }
                .disabled(text.count > ParcelData.manualLimit || text == (store.data.manual ?? ""))
            }
        }
        .onAppear { text = store.data.manual ?? "" }
    }
}

/// The first open of each day (from 04:00) asks when the user got up. A page, not a dismissable alert.
struct WakeView: View {
    @EnvironmentObject private var store: ParcelStore
    /// Not up yet (awake in the night, say): get into the app now, be asked again later.
    var skip: () -> Void = {}
    @State private var hour = 7
    @State private var minute = 30
    private let minutes = [0, 15, 30, 45]

    var body: some View {
        let calendar = Calendar.current
        let day = Meals.day(of: .now, calendar: calendar)
        let lastNight = calendar.date(byAdding: .day, value: -1, to: day).flatMap { night in
            store.data.nights?.first { $0.day == night }
        }
        VStack(spacing: 0) {
            Spacer()
            Image(systemName: "sun.horizon.fill").font(.system(size: 44)).foregroundStyle(Orbital.orange)
            Text("今天的起床时间是").font(.title.bold()).padding(.top, 16)
            if let lastNight {
                Text("昨晚 \(PlanEntry.clock(lastNight.bedtime)) 说了晚安").font(.subheadline).foregroundStyle(.secondary)
                    .padding(.top, 6)
            }
            HStack(spacing: 0) {
                Picker("时", selection: $hour) {
                    ForEach(0..<24, id: \.self) { Text(String(format: "%02d 点", $0)).tag($0) }
                }
                Picker("分", selection: $minute) {
                    ForEach(minutes, id: \.self) { Text(String(format: "%02d 分", $0)).tag($0) }
                }
            }
            .pickerStyle(.wheel)
            .frame(height: 200)
            .padding(.top, 24)
            Spacer()
            Button {
                guard let wake = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) else { return }
                store.recordWake(wake, day: day)
            } label: {
                Text("确定").font(.headline).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background(Color(red: 0.09, green: 0.24, blue: 0.18), in: RoundedRectangle(cornerRadius: 16))
            }
            .buttonStyle(.plain)
            Button("还没起床，暂时跳过", action: skip)
                .font(.footnote)
                .foregroundStyle(Orbital.link)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
                .buttonStyle(.plain)
                .padding(.bottom, 6)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }
}

struct AssistantSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft = AssistantPreferences.load()
    @State private var failed = false

    var body: some View {
        Form {
            Section("语气") {
                MenuPicker("助手风格", selection: $draft.tone.style) {
                    ForEach(AssistantTone.Style.allCases, id: \.self) { style in
                        Text(style.label).tag(style)
                    }
                }
                .onChange(of: draft.tone.style) { _, style in
                    draft.tone.emoji = style == .companion ? .moderate : style == .cat ? .rare : .off
                    draft.tone.nudge = style == .companion ? .gentle : .normal
                }
                TextField("怎么称呼你（可留空）", text: $draft.name)
                    .onChange(of: draft.name) { _, value in
                        if value.count > 16 { draft.name = String(value.prefix(16)) }
                    }
                MenuPicker("Emoji 频率", selection: $draft.tone.emoji) {
                    Text("不用").tag(AssistantTone.Emoji.off)
                    Text("偶尔").tag(AssistantTone.Emoji.rare)
                    Text("适量").tag(AssistantTone.Emoji.moderate)
                }
                MenuPicker("督促力度", selection: $draft.tone.nudge) {
                    Text("轻柔").tag(AssistantTone.Nudge.gentle)
                    Text("适中").tag(AssistantTone.Nudge.normal)
                    Text("直接").tag(AssistantTone.Nudge.direct)
                }
            }
            Section {
                Text("资料找齐了，可我还是写不动。").foregroundStyle(.secondary)
                Text(draft.addressed(draft.tone.sample))
                    .padding(12).background(Orbital.mint.opacity(0.22), in: RoundedRectangle(cornerRadius: 14))
            } header: {
                Text("回复预览")
            } footer: {
                Text("本地示例，不消耗额度。称呼仅在本机显示。保存后下次发送生效，排程规则不变。")
            }
            Section {
                Text("AI 会收到最近对话、待确认草稿和未完成的当前计划与目标。已保存的饮食计划和「我的说明书」仅在设置中授权后分享。用「忏悔：」开头的话只存进这台手机，不发给 AI。")
                    .font(.footnote).foregroundStyle(.secondary)
            } header: { Text("隐私") }
            Button("保存助手设置") {
                do {
                    try draft.save()
                    dismiss()
                } catch { failed = true }
            }
            if failed { Text("保存失败，请重试。").foregroundStyle(.red) }
        }
        .navigationTitle("助手设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}

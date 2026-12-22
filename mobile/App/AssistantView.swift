import SwiftUI

/// Task and meal-plan intake. AI proposes; the user confirms before anything is saved or scheduled.
struct AssistantView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: ParcelStore
    @AppStorage("shareMealPlansAI") private var shareMeals = false
    @State private var busy = false
    @State private var pending: [WorkTask] = []
    @State private var originalTasks: [WorkTask] = []
    @State private var pendingDrafts: [TaskParseResponse.Draft] = []
    @State private var pendingPlans: [TaskParseResponse.PlanDraft] = []
    @State private var planDate = Date.now
    private var hasDrafts: Bool { !pending.isEmpty || !pendingMeals.isEmpty || !pendingPlans.isEmpty }
    @State private var pendingMeals: [MealChange] = []
    @State private var history: [ConversationTurn] = []
    @State private var needsClarification = false
    @State private var showPreview = false
    @EnvironmentObject private var login: CloudLogin
    @State private var email = ""
    @State private var mailLink = ""
    @State private var mailCode = ""
    @Environment(\.openURL) private var openURL
    @State private var local = false
    @State private var messages: [Message] = []
    /// The introduction, examples and what the AI receives: only the first time the chat is opened.
    @AppStorage("parcel.assistant.introduced") private var introduced = false
    @State private var introducing = false
    /// 小P is typing its hello.
    @State private var greeting = false
    @State private var draft = ""
    @StateObject private var dictation = Dictation()
    /// What was in the box when dictation started; the words heard are added after it.
    @State private var beforeDictation = ""
    @FocusState private var typing: Bool

    private struct Message: Identifiable {
        let id = UUID()
        let fromUser: Bool
        let text: String
    }

    /// Text to start with, e.g. handed over from the focus timer: sent at once when signed in.
    private let opening: String?
    @State private var openingSent = false

    init(opening: String? = nil) { self.opening = opening }

    private let suggestions = ["下周五前交申请，大概要 8 个番茄", "先整理笔记 25 分钟，再用 1 小时写报告", "明天午饭把冰箱里的虾吃掉，做番茄炒虾仁"]

    var body: some View {
        NavigationStack {
            Group {
                if login.signedIn || local { conversation }
                else { loginForm }
            }
            .navigationTitle("小P · 排程助手").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink(destination: AssistantSettingsView()) {
                        Label("助手设置", systemImage: "gearshape")
                    }
                }
                if login.signedIn || local {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Button("新对话") { resetConversation() }
                            Button(local ? "返回登录" : "退出本机登录") {
                                resetConversation()
                                if !local { login.signOut() }
                                local = false
                            }
                        } label: { Image(systemName:"ellipsis.circle") }
                        .disabled(busy)
                    }
                }
            }
            .interactiveDismissDisabled(busy)
            .scrollDismissesKeyboard(.interactively)
        }
        .task {
            guard let opening, !openingSent else { return }
            openingSent = true
            if login.signedIn { send(opening) } else { draft = opening }
        }
    }

    private func resetConversation() {
        resetBatch()
        draft = ""
        messages = []
        introducing = false
        Task { await greet() }
    }

    /// The first time, who 小P is and what it can do. After that, three dots and a hello that fits the hour.
    private func greet() async {
        guard messages.isEmpty, !greeting, !busy, opening == nil || openingSent else { return }
        if !introduced {
            introduced = true
            introducing = true
            messages = [Message(fromUser: false, text: "我是小P，也可以叫我 Parcel 或小珀。可以新建或修改任务，也可以告诉我先做什么、再做什么。确认后才会保存。")]
            return
        }
        greeting = true
        defer { greeting = false }
        try? await Task.sleep(for: .seconds(0.9))
        // Something was sent meanwhile: no hello on top of it.
        guard messages.isEmpty else { return }
        let now = Date.now
        let next = PlanEntry.all(store.data, now: now)
            .filter { $0.meal == nil && $0.sleep == nil && $0.start > now && $0.start.timeIntervalSince(now) < 2 * 3600 }
            .min { $0.start < $1.start }
        let done = store.data.records.filter { Calendar.current.isDateInToday($0.date) }.count
        messages = [Message(fromUser: false, text: AssistantPreferences.load()
            .greeting(now: now, doneToday: done, next: next.map { ($0.title, $0.start) }))]
    }

    private var loginForm: some View {
        Form {
            Section {
                TextField("受邀邮箱",text:$email)
                    .keyboardType(.emailAddress).textContentType(.emailAddress)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TimelineView(.periodic(from:.now, by:1)) { tick in
                    let seconds = max(0, Int(ceil(login.retryAt - tick.date.timeIntervalSince1970)))
                    Button(seconds > 0 ? "还需等待 \(seconds) 秒" : "发送登录链接") {
                        Task { await login.sendLink(email) }
                    }
                    .disabled(login.busy || !email.contains("@") || seconds > 0)
                }
                if login.busy { ProgressView() }
                if !login.notice.isEmpty { Text(login.notice).font(.callout) }
            } header: { Text("获取邮件") }
            Section {
                TextField("邮件里的验证码", text:$mailCode)
                    .keyboardType(.numberPad).textContentType(.oneTimeCode)
                Button("用验证码登录") {
                    Task { await login.verify(email, code:mailCode); mailCode = "" }
                }.disabled(login.busy || !email.contains("@") || !(6...8).contains(mailCode.filter(\.isNumber).count))
            } header: { Text("收到验证码？") } footer: {
                Text("邮件里有数字验证码时，填在这里就行，不用打开链接。上面的邮箱要和收信的一致。")
            }
            Section {
                SecureField("在这里粘贴登录链接", text:$mailLink)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .privacySensitive()
                Button("用链接登录") {
                    guard let url = ParcelAuth.mailURL(mailLink) else {
                        login.flash("请复制 Parcel 邮件中登录按钮的完整链接。")
                        return
                    }
                    mailLink = ""
                    openURL(url) { ok in
                        if !ok { login.flash("无法打开链接，请在这台设备的 Safari 中打开。") }
                    }
                }.disabled(login.busy || mailLink.isEmpty)
            } header: { Text("已有登录邮件？") } footer: {
                Text("复制最新邮件中登录按钮的链接，粘贴到上方。链接 10 分钟内有效，只能使用一次。")
            }
            Section {
                Text("登录后，助手会将当前对话和待确认草稿交给 DeepSeek 解析。已有日程和专注记录留在本机。").font(.footnote).foregroundStyle(.secondary)
            }
            #if DEBUG && targetEnvironment(simulator)
            Button("使用本地调试服务") { local = true }
            #endif
        }
    }

    private var conversation: some View {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                            // The avatar only on the first of 小P's messages in a row, like a chat app.
                            bubble(message, avatar: !message.fromUser && (index == 0 || messages[index - 1].fromUser))
                        }
                        if busy || greeting { typingBubble.id("typing") }
                        if hasDrafts { confirmationCard.padding(.leading, 44) }
                        if introducing && messages.count == 1 {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(suggestions, id: \.self) { text in
                                    Button(text) { send(text) }.disabled(busy)
                                        .font(.subheadline)
                                        .padding(.horizontal, 14).padding(.vertical, 9)
                                        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                                        .foregroundStyle(Orbital.ink)
                                }
                            }
                            .padding(.top, 4)
                            .padding(.leading, 44)
                            Text("AI 会收到最近对话、待确认草稿和未完成的当前计划与目标。已保存的饮食计划仅在设置中授权后分享。想说说心里话，用「忏悔：」开头，只存进这台手机的\(ConfessionRoom.name)，不发给 AI。")
                                .font(.caption).foregroundStyle(.secondary)
                                .padding(.leading, 44)
                        }
                    }
                    .padding()
                }
                // Tapping anywhere outside the input box puts the keyboard away.
                .contentShape(Rectangle())
                .onTapGesture { typing = false }
                .task { await greet() }
                .onChange(of: messages.count) {
                    if let last = messages.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
                .onChange(of: busy) {
                    if busy { withAnimation { proxy.scrollTo("typing", anchor: .bottom) } }
                }
            }
            .background(Color(.systemGroupedBackground))
            .safeAreaInset(edge: .bottom) { inputBar }
            .sheet(isPresented: $showPreview) {
                PreviewView(preview: Scheduler.generate(store.data), original: store.data.plan)
            }
    }

    /// A chat bubble: 小P's on the left with its avatar, the user's on the right in mint.
    private func bubble(_ message: Message, avatar: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if message.fromUser {
                Spacer(minLength: 56)
            } else if avatar {
                CatAvatar()
            } else {
                Color.clear.frame(width: 36, height: 1)
            }
            Text(message.text)
                .textSelection(.enabled)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(message.fromUser ? Orbital.mint : Color(.secondarySystemGroupedBackground),
                            in: UnevenRoundedRectangle(cornerRadii: message.fromUser
                                ? .init(topLeading: 18, bottomLeading: 18, bottomTrailing: 18, topTrailing: 6)
                                : .init(topLeading: avatar ? 6 : 18, bottomLeading: 18, bottomTrailing: 18, topTrailing: 18)))
                .contextMenu {
                    if message.fromUser {
                        Button("写进我的说明书", systemImage: "book.closed") { addToManual(message.text) }
                        Button("放进\(ConfessionRoom.name)", systemImage: ConfessionRoom.icon) { confess(message.text) }
                    }
                }
            if !message.fromUser { Spacer(minLength: 56) }
        }
        .padding(.top, avatar || message.fromUser ? 4 : 0)
        .id(message.id)
    }

    /// 小P thinking: three dots that rise in turn.
    private var typingBubble: some View {
        HStack(alignment: .top, spacing: 8) {
            CatAvatar(face: .happy)
            TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                let time = context.date.timeIntervalSinceReferenceDate
                HStack(spacing: 5) {
                    ForEach(0..<3) { dot in
                        Circle().frame(width: 7, height: 7)
                            .offset(y: -3 * max(0, sin((time * 5) - Double(dot) * 0.8)))
                    }
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16).padding(.vertical, 15)
                .background(Color(.secondarySystemGroupedBackground),
                            in: UnevenRoundedRectangle(cornerRadii: .init(topLeading: 6, bottomLeading: 18, bottomTrailing: 18, topTrailing: 18)))
            }
            Spacer()
        }
        .accessibilityElement()
        .accessibilityLabel("小P正在想")
    }

    private var inputBar: some View {
        HStack(spacing: 10) {
            Button { Task { await dictation.toggle() } } label: {
                Image(systemName: dictation.listening ? "stop.circle.fill" : "mic.circle")
                    .font(.system(size: 30))
                    .foregroundStyle(dictation.listening ? Orbital.orange : Orbital.ink)
                    .symbolEffect(.pulse, isActive: dictation.listening)
            }
            .disabled(busy)
            .accessibilityLabel(dictation.listening ? "停止听写" : "语音输入")
            TextField(!hasDrafts ? "说说你的安排…" : "继续补充或修改…", text: $draft, axis: .vertical)
                .lineLimit(1...4)
                .focused($typing)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
                .onSubmit { send(draft) }
            Button { send(draft) } label: {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 34))
            }
            .tint(Orbital.ink)
            .disabled(busy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("发送")
        }
        .padding(.horizontal).padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .top) {
            if let problem = dictation.problem {
                Text(problem).font(.footnote).foregroundStyle(Orbital.orange)
                    .padding(8).background(.bar, in: Capsule()).offset(y: -40)
                    .onTapGesture { dictation.problem = nil }
            }
        }
        .onChange(of: dictation.listening) { _, on in
            if on { beforeDictation = draft.isEmpty ? "" : draft + " " }
        }
        .onChange(of: dictation.text) { _, words in
            if !words.isEmpty { draft = beforeDictation + words }
        }
        .onDisappear { dictation.stop() }
    }

    private func taskDetails(_ task: WorkTask) -> [String] {
        let old = originalTasks.first { $0.id == task.id }
        func name(_ id: UUID?) -> String {
            guard let id else { return "无" }
            return (pending + store.data.tasks).first { $0.id == id }?.displayTitle ?? "未找到"
        }
        func time(_ day: Date?) -> String { day?.formatted(date: .abbreviated, time: .shortened) ?? "无" }
        func prerequisites(_ task: WorkTask) -> String {
            task.dependencies.isEmpty ? "无" : task.dependencies.map { name($0) }.sorted().joined(separator: "、")
        }
        var rows = [String]()
        func line(_ label: String, _ value: (WorkTask) -> String, show: Bool = true) {
            if let old {
                if value(old) != value(task) { rows.append("\(label)  \(value(old)) → \(value(task))") }
            } else if show { rows.append("\(label)  \(value(task))") }
        }
        if old != nil { line("标题", { $0.title }) }
        line("前置任务", prerequisites, show: !task.dependencies.isEmpty)
        line("项目", { name($0.parentTaskID) }, show: task.parentTaskID != nil)
        line("大类", { $0.category ?? TaskCategory.unsorted })
        line("预计", { "\($0.estimate) 分钟" })
        line("最早开始", { time($0.earliest) }, show: task.earliest != nil)
        line("截止", { time($0.due) }, show: task.due != nil)
        line("优先级", { "\($0.priority) · \($0.status.rawValue)" })
        line("类型", { "\($0.kind.rawValue) · 精力\($0.energy.rawValue) · \($0.isOptional == true ? "想做" : "必须做")" + ($0.unfamiliar == true ? " · 第一次做" : "") })
        line("标签", { $0.sortedTags.isEmpty ? "无" : $0.sortedTags.map(\.label).joined(separator: "、") }, show: task.tags != nil)
        line("备注", { $0.notes.isEmpty ? "无" : $0.notes }, show: !task.notes.isEmpty)
        if let old, old.dependencies == task.dependencies, !task.dependencies.isEmpty {
            rows.append("前置任务  " + prerequisites(task))
        }
        return rows.isEmpty ? ["没有字段变化"] : rows
    }

    private func removeTaskDraft(_ index: Int) {
        let id = pending[index].id
        if pending.contains(where: { $0.dependencies.contains(id) || $0.parentTaskID == id }) {
            messages.append(Message(fromUser: false, text: "其他草稿还关联着这项任务，请先移除关联或相关草稿。"))
            return
        }
        pending.remove(at: index)
        pendingDrafts.remove(at: index)
        if !hasDrafts { needsClarification = false }
    }

    private var confirmationCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(!pendingPlans.isEmpty ? "待确认" : pendingMeals.isEmpty ? "待确认任务" : pending.isEmpty ? "待确认饮食计划" : "待确认").font(.headline)
            Text(needsClarification ? "请先回答上面的问题。" : "你可以继续补充或修改。")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(Array(pendingPlans.enumerated()), id: \.offset) { index, plan in
                HStack {
                    Text(plan.scope.label).font(.caption).foregroundStyle(.secondary)
                    Text(plan.text)
                    Spacer()
                    removeButton { pendingPlans.remove(at: index) }
                }
            }
            ForEach(pendingMeals) { change in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "fork.knife").font(.caption).foregroundStyle(CalendarView.mealAccent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(MealPlanEditor.dayName(change.day) + change.slot.name + "：" + (change.dish ?? "清空计划"))
                            .font(.subheadline.weight(.semibold))
                        if let note = change.note { Text(note).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 0)
                    removeButton { pendingMeals.removeAll { $0.id == change.id } }
                }
            }
            ForEach(Array(pending.enumerated()), id: \.element.id) { index, task in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        let editing = originalTasks.contains { $0.id == task.id }
                        Text((editing ? "修改 · " : "新建 · ") + task.displayTitle)
                            .font(.subheadline.weight(.semibold))
                        ForEach(taskDetails(task), id: \.self) { line in
                            Text(line).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    removeButton { removeTaskDraft(index) }
                }
            }
            Button(pending.isEmpty ? "确认" : "确认保存，预览排程") {
                let tasks = pending, meals = pendingMeals
                guard tasks.isEmpty || store.data.tasks == originalTasks else {
                    messages.append(Message(fromUser: false, text: "任务列表已变化，请重新发送要求，核对最新草稿。"))
                    return
                }
                let plans = pendingPlans
                var skipped: [String] = []
                if store.change(source: .ai, { data in
                    for plan in plans where !data.addPlanItem(plan.text, scope: plan.scope, at: planDate) {
                        skipped.append("\(plan.scope.label)已满，未加入「\(plan.text)」。")
                    }
                    data.confirmDrafts(tasks: tasks, meals: meals)
                }) {
                    resetBatch()
                    for notice in skipped { messages.append(Message(fromUser: false, text: notice)) }
                    if tasks.isEmpty && meals.isEmpty && skipped.count == plans.count { return }
                    if tasks.isEmpty {
                        messages.append(Message(fromUser: false, text: !plans.isEmpty ? (skipped.isEmpty ? "已保存。" : "其余确认项已保存。") : "饮食计划已保存，到饭点时会显示在卡片上。"))
                    } else {
                        messages.append(Message(fromUser: false, text: "已保存。请在排程预览中确认是否应用新计划；取消预览不会删除新任务。"))
                        showPreview = true
                    }
                } else {
                    messages.append(Message(fromUser: false, text: "保存失败，请检查本地数据。"))
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(busy || needsClarification)
            Button("先不要了", role: .cancel) {
                resetBatch()
                messages.append(Message(fromUser: false, text: "好，这些先不加了。想到什么再告诉我。"))
            }
            .buttonStyle(.bordered)
            .disabled(busy)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    /// Takes one item out of the drafts before confirming.
    private func removeButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.tertiary)
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityLabel("去掉这一条")
    }

    private func addToManual(_ text: String) {
        var fits = true
        let saved = store.change { fits = $0.appendToManual(text) }
        messages.append(Message(fromUser: false, text: !fits
            ? "说明书已经写满 \(ParcelData.manualLimit) 字了。可以到 设置 › 我的说明书 精简一下再加。"
            : saved ? "已写进你的说明书。" : "没能保存，请检查本地数据。"))
    }

    /// 「忏悔：…」 is kept in 忏悔室 on this phone and not sent to the AI.
    private static func confession(in text: String) -> String? {
        for word in [ConfessionRoom.name, "忏悔室", "忏悔录", "忏悔"] where text.hasPrefix(word) {
            let rest = text.dropFirst(word.count)
            guard let mark = rest.first, "：:，, \n".contains(mark) else { return nil }
            return rest.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    private func confess(_ text: String) {
        let text = Self.confession(in: text) ?? text
        guard text.count <= Confession.limit else {
            draft = "忏悔：" + text
            messages.append(Message(fromUser: false, text: "这句有 \(text.count) 个字，\(ConfessionRoom.name)一句最多 \(Confession.limit) 个字。我放回输入框了，留下最要紧的那句再发。"))
            return
        }
        var kept = false
        let saved = store.change { kept = $0.confess(text) }
        messages.append(Message(fromUser: false, text: kept && saved ? "我收好了。以后你专注的时候，会拿出来给你看。" : "没能保存。写成「忏悔：」加一句话再试试。"))
    }

    private func resetBatch() {
        pending = []
        originalTasks = []
        pendingDrafts = []
        pendingMeals = []
        pendingPlans = []
        history = []
        needsClarification = false
    }

    private func send(_ text: String) {
        dictation.stop()
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        guard text.unicodeScalars.count <= 2000 else {
            messages.append(Message(fromUser: false, text: AIError.tooLong.localizedDescription))
            return
        }
        messages.append(Message(fromUser: true, text: text))
        draft = ""
        if let words = Self.confession(in: text) { confess(words); return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let token = local ? nil : try await login.access()
                let preferences = AssistantPreferences.load()
                let now = Date.now
                let service = GatewayAIService(goals: store.data.goalContext(now: now), pendingPlans: pendingPlans,
                                               accessToken: token, tone: preferences.tone)
                let calendar = Calendar.current
                let result = try await service.parse(text, focusMinutes: store.data.settings.work, now: now,
                                                     history: history, pending: pendingDrafts,
                                                     meals: shareMeals ? MealChange.context(store.data, now: now, calendar: calendar) : nil,
                                                     pendingMeals: shareMeals ? pendingMeals.map { $0.draft(calendar: calendar) } : [])
                let updatedTasks = try result.validatedTasks(in: store.data)
                let updatedMeals = try result.validatedMeals(store.data.settings, calendar: calendar)
                // A clarification must not silently replace a previously visible draft.
                needsClarification = result.needsClarification ?? false
                var reply = result.reply.isEmpty ? "请确认解析结果。" : result.reply
                if !needsClarification {
                    let available = try result.availablePlans(in: store.data, at: now, calendar: calendar)
                    pendingPlans = available.items
                    planDate = now
                    if !available.notice.isEmpty {
                        reply = (!available.items.isEmpty || !updatedTasks.isEmpty || !updatedMeals.isEmpty ? reply + "\n" : "") + available.notice
                    }
                    originalTasks = store.data.tasks
                    pending = updatedTasks
                    pendingDrafts = result.tasks
                    pendingMeals = updatedMeals
                }
                history = ConversationTurn.recent(history + [
                    ConversationTurn(role: .user, text: text),
                    ConversationTurn(role: .assistant, text: reply)
                ])
                messages.append(Message(fromUser: false, text: preferences.addressed(reply)))
            } catch AIError.login {
                login.signOut()
                login.notice = AIError.login.localizedDescription
                draft = text
            } catch {
                let reason: String
                switch error {
                case let failure as DataError:
                    reason = failure.localizedDescription
                case let failure as AIError:
                    reason = failure.localizedDescription
                case is DecodingError:
                    reason = AIError.invalidDraft.localizedDescription
                case let failure as URLError where failure.code == .timedOut:
                    reason = AIError.timeout.localizedDescription
                default:
                    reason = AIError.unavailable.localizedDescription
                }
                messages.append(Message(fromUser: false, text: reason))
                draft = text
            }
        }
    }
}

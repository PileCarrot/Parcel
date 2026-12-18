import SwiftUI

/// Task and meal-plan intake. AI proposes; the user confirms before anything is saved or scheduled.
struct AssistantView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: ParcelStore
    @State private var busy = false
    @State private var pending: [WorkTask] = []
    @State private var pendingDrafts: [TaskParseResponse.Draft] = []
    @State private var pendingMeals: [MealChange] = []
    @State private var history: [ConversationTurn] = []
    @State private var needsClarification = false
    @State private var showPreview = false
    @EnvironmentObject private var login: CloudLogin
    @State private var email = ""
    @State private var mailLink = ""
    @Environment(\.openURL) private var openURL
    @State private var local = false
    @State private var messages: [Message] = [
        Message(fromUser: false, text: "告诉我想做什么、什么时候要交。我会先整理成任务，等你确认后再排进日历。"),
    ]
    @State private var draft = ""
    @FocusState private var typing: Bool

    private struct Message: Identifiable {
        let id = UUID()
        let fromUser: Bool
        let text: String
    }

    private let suggestions = ["下周五前交申请，大概要 8 个番茄", "明晚前整理 50 分钟的阅读笔记", "明天午饭把冰箱里的虾吃掉，做番茄炒虾仁"]

    var body: some View {
        NavigationStack {
            Group {
                if login.signedIn || local { conversation }
                else { loginForm }
            }
            .navigationTitle("排程助手").navigationBarTitleDisplayMode(.inline)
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
        }
    }

    private func resetConversation() {
        resetBatch()
        draft = ""
        messages = [Message(fromUser:false,text:"告诉我新的任务安排。")]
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
                        ForEach(messages) { bubble($0) }
                        if busy { ProgressView("正在解析…") }
                        if !pending.isEmpty || !pendingMeals.isEmpty { confirmationCard }
                        if messages.count == 1 {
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
                            Text("当前对话的最近消息、饭点名称和接下来的饮食计划会交给 AI 解析；不会发送你的日程或其他记录。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding()
                }
                .onChange(of: messages.count) {
                    if let last = messages.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
            .background(Color(.systemGroupedBackground))
            .safeAreaInset(edge: .bottom) { inputBar }
            .sheet(isPresented: $showPreview) {
                PreviewView(preview: Scheduler.generate(store.data), original: store.data.plan)
            }
    }

    private func bubble(_ message: Message) -> some View {
        HStack {
            if message.fromUser { Spacer(minLength: 48) }
            Text(message.text)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(message.fromUser ? Orbital.mint : Color(.secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 18))
                .contextMenu {
                    if message.fromUser {
                        Button("写进我的说明书", systemImage: "book.closed") { addToManual(message.text) }
                    }
                }
            if !message.fromUser { Spacer(minLength: 48) }
        }
        .id(message.id)
    }

    private var inputBar: some View {
        HStack(spacing: 10) {
            TextField(pending.isEmpty && pendingMeals.isEmpty ? "说说你的安排…" : "继续补充或修改…", text: $draft, axis: .vertical)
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
    }

    private var confirmationCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(pendingMeals.isEmpty ? "待确认任务" : pending.isEmpty ? "待确认饮食计划" : "待确认").font(.headline)
            Text(needsClarification ? "请先回答上面的问题。" : "你可以继续补充或修改。")
                .font(.caption).foregroundStyle(.secondary)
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
                        Text(task.title).font(.subheadline.weight(.semibold))
                        Text("预计 \(task.estimate) 分钟 · \(task.kind.rawValue) · 精力 \(task.energy.rawValue)\(task.isOptional == true ? " · 可选" : "")")
                            .font(.caption).foregroundStyle(.secondary)
                        if let due = task.due { Text("截止 " + due.formatted(date: .abbreviated, time: .shortened)).font(.caption) }
                    }
                    Spacer(minLength: 0)
                    removeButton {
                        // `pending` and `pendingDrafts` are the same list, validated and as sent back to the AI.
                        pending.remove(at: index)
                        if pendingDrafts.indices.contains(index) { pendingDrafts.remove(at: index) }
                        if pending.isEmpty && pendingMeals.isEmpty { needsClarification = false }
                    }
                }
            }
            Button(pending.isEmpty ? "确认" : "确认添加，预览排程") {
                let tasks = pending, meals = pendingMeals
                if store.change({ data in
                    data.confirmDrafts(tasks: tasks, meals: meals)
                }) {
                    resetBatch()
                    if tasks.isEmpty {
                        messages.append(Message(fromUser: false, text: "饮食计划已保存，到饭点时会显示在卡片上。"))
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

    private func resetBatch() {
        pending = []
        pendingDrafts = []
        pendingMeals = []
        history = []
        needsClarification = false
    }

    private func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        guard text.unicodeScalars.count <= 2000 else {
            messages.append(Message(fromUser: false, text: AIError.tooLong.localizedDescription))
            return
        }
        messages.append(Message(fromUser: true, text: text))
        draft = ""
        busy = true
        Task {
            defer { busy = false }
            do {
                let token = local ? nil : try await login.access()
                let preferences = AssistantPreferences.load()
                let service = GatewayAIService(accessToken: token, tone: preferences.tone)
                let calendar = Calendar.current
                let result = try await service.parse(text, focusMinutes: store.data.settings.work, now: .now,
                                                     history: history, pending: pendingDrafts,
                                                     meals: MealChange.context(store.data, now: .now, calendar: calendar),
                                                     pendingMeals: pendingMeals.map { $0.draft(calendar: calendar) })
                let updatedTasks = try result.validatedTasks()
                let updatedMeals = try result.validatedMeals(store.data.settings, calendar: calendar)
                // A clarification must not silently replace a previously visible draft.
                needsClarification = result.needsClarification ?? false
                if !needsClarification {
                    pending = updatedTasks
                    pendingDrafts = result.tasks
                    pendingMeals = updatedMeals
                }
                let reply = result.reply.isEmpty ? "请确认解析结果。" : result.reply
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
                messages.append(Message(fromUser: false, text: (error as? AIError ?? .unavailable).localizedDescription))
                draft = text
            }
        }
    }
}

import Foundation

struct ConversationTurn: Codable {
    enum Role: String, Codable { case user, assistant }
    let role: Role
    let text: String

    static func recent(_ history: [ConversationTurn]) -> [ConversationTurn] {
        var selected: [ConversationTurn] = []
        var remaining = 6000
        for message in history.suffix(12).reversed() {
            let count = message.text.unicodeScalars.count
            guard count <= 2000, count <= remaining else { break }
            selected.append(message)
            remaining -= count
        }
        return Array(selected.reversed())
    }
}

struct TaskParseResponse: Codable {
    struct Draft: Codable {
        let title: String
        let estimateMinutes: Int?
        let due: String?
        let energy: String?
        let kind: String?
        let optional: Bool?
        var edit: String?
        var category: String?
        var parent: String?
        /// Older prompts: the project a task belongs to, which is now its first-level task (`parent`).
        var project: String?
        var dependencies: [String]?
        var removeDependencies: [String]?
        var priority: Int?
        var unfamiliar: Bool?
        var earliest: String?
        var status: String?
        var notes: String?
        var clear: [String]?
        /// TaskTag raw values to add and to remove.
        var tags: [String]?
        var removeTags: [String]?

        func materialize(in data: ParcelData, now: Date) throws -> WorkTask {
            let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 160, (notes?.count ?? 0) <= 2000,
                  (clear ?? []).allSatisfy(["due","earliest","parent","project","dependencies","notes"].contains)
            else { throw AIError.invalidDraft }
            var task: WorkTask
            if let edit {
                task = try ParcelData.resolve(edit, in: data.tasks)
                if data.active?.taskID == task.id { throw DataError.invalid("请先结束这个任务的计时。") }
                // A shortened name used only for lookup must never rename a task.
                if title != edit { task.title = name }
            } else {
                guard estimateMinutes != nil, optional != nil, energy != nil, kind != nil else { throw AIError.invalidDraft }
                task = WorkTask(title: name, category: TaskCategory.unsorted)
            }
            if let category {
                guard !category.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AIError.invalidDraft }
                task.category = category
            }
            if let estimateMinutes {
                guard (1...10100).contains(estimateMinutes) else { throw AIError.invalidDraft }
                task.estimate = estimateMinutes
            }
            if let optional { task.isOptional = optional }
            if let unfamiliar { task.unfamiliar = unfamiliar }
            if let priority {
                guard (1...3).contains(priority) else { throw AIError.invalidDraft }
                task.priority = priority
            }
            if let energy {
                guard let value = ["low": Energy.low, "medium": .medium, "high": .high][energy] else { throw AIError.invalidDraft }
                task.energy = value
            }
            if let kind {
                guard let value = ["input": TaskKind.input, "output": .output, "other": .other, "chore": .chore][kind] else { throw AIError.invalidDraft }
                task.kind = value
            }
            if let status {
                guard let value = ["pending": TaskStatus.pending, "active": .active, "done": .done][status] else { throw AIError.invalidDraft }
                task.status = value
                task.completedAt = value == .done ? task.completedAt ?? now : nil
            }
            for key in clear ?? [] {
                switch key {
                case "due": task.due = nil
                case "earliest": task.earliest = nil
                case "notes": task.notes = ""
                case "parent", "project": task.parentTaskID = nil
                case "dependencies": task.dependencies = []
                default: throw AIError.invalidDraft
                }
            }
            if let notes { task.notes = notes }
            let added = (tags ?? []).compactMap(TaskTag.init(rawValue:))
            let removed = (removeTags ?? []).compactMap(TaskTag.init(rawValue:))
            guard added.count == (tags ?? []).count, removed.count == (removeTags ?? []).count else { throw AIError.invalidDraft }
            guard added.filter(\.isPlace).count <= 1, Set(added).isDisjoint(with: removed) else { throw AIError.invalidDraft }
            for tag in removed { task.setTag(tag, false) }
            for tag in added { task.setTag(tag, true) }
            func date(_ text: String) throws -> Date {
                let iso = ISO8601DateFormatter()
                if let value = iso.date(from: text) { return value }
                iso.formatOptions.insert(.withFractionalSeconds)
                guard let value = iso.date(from: text) else { throw AIError.invalidDraft }
                return value
            }
            if let earliest { task.earliest = try date(earliest) }
            if let due { task.due = try date(due) }
            if let start = task.earliest, let end = task.due, start >= end {
                throw DataError.invalid("「\(name)」的最早开始时间必须早于截止时间。")
            }
            return task
        }
    }
    /// 吃什么 for a meal: `date` is the local day (days change at 04:00), `meal` a meal name, a nil dish clears it.
    struct MealDraft: Codable, Equatable {
        let date: String
        let meal: String
        let dish: String?
        let note: String?
    }

    struct PlanDraft: Codable, Equatable {
        let scope: PlanScope
        let text: String
    }

    var plans: [PlanDraft]? = nil

    func availablePlans(in data: ParcelData, at date: Date, calendar: Calendar = .current) throws
        -> (items: [PlanDraft], notice: String) {
        let drafts = plans ?? []
        guard drafts.count <= 30 else { throw AIError.invalidDraft }
        var items: [PlanDraft] = []
        var skipped: [String] = []
        for draft in drafts {
            let scope = draft.scope
            guard !draft.text.isEmpty, draft.text.unicodeScalars.count <= 60,
                  ParcelData.planLine(draft.text) == draft.text else { throw AIError.invalidDraft }
            let used = data.planItems(scope, at: date, calendar: calendar).count
            if used + items.filter({ $0.scope == scope }).count >= scope.limit {
                skipped.append("\(scope.label)已满，未加入「\(draft.text)」。")
            } else {
                items.append(draft)
            }
        }
        return (items, skipped.joined(separator: "\n"))
    }

    var taskVersion: Int? = nil
    let tasks: [Draft]
    /// Missing from gateways that predate meal plans.
    var meals: [MealDraft]? = nil
    let reply: String
    var needsClarification: Bool? = nil
    var contextVersion: Int? = nil

    func validatedTasks(in data: ParcelData = ParcelData(), now: Date = .now) throws -> [WorkTask] {
        guard tasks.count <= 8, reply.count <= 2000 else { throw AIError.invalidDraft }
        var batch = try tasks.map { try $0.materialize(in: data, now: now) }
        let ids = Set(batch.map(\.id))
        guard ids.count == batch.count else { throw DataError.invalid("同一任务有多项修改，请合并描述。") }
        // Resolve both forward and backward references, keeping UUIDs on the device.
        let candidates = data.tasks.filter { !ids.contains($0.id) } + batch
        for (i, draft) in tasks.enumerated() {
            if let parent = draft.parent ?? draft.project {
                batch[i].parentTaskID = try ParcelData.resolve(parent, in: candidates).id
            }
            for ref in draft.removeDependencies ?? [] {
                let id = try ParcelData.resolve(ref, in: candidates).id
                guard batch[i].dependencies.remove(id) != nil else { throw DataError.invalid("「\(ref)」不在原有前置任务中。") }
            }
            for ref in draft.dependencies ?? [] {
                let id = try ParcelData.resolve(ref, in: candidates).id
                guard id != batch[i].id else { throw DataError.invalid("任务不能依赖自己，请核对任务名。") }
                batch[i].dependencies.insert(id)
            }
        }
        var trial = data
        trial.confirmDrafts(tasks: batch, meals: [], at: now)
        for task in trial.tasks where ids.contains(task.id) || task.parentTaskID.map(ids.contains) == true {
            if let parent = task.parentTaskID {
                if parent == data.active?.taskID { throw DataError.invalid("请先结束一级任务的计时。") }
                if !task.dependencies.isEmpty && task.dependencies.contains(parent) {
                    throw DataError.invalid("请指定具体的前置子任务。")
                }
                if trial.tasks.contains(where: { $0.id == parent && !$0.dependencies.isEmpty }) {
                    throw DataError.invalid("一级任务拆分后不单独排程，请把前置条件设在子任务上。")
                }
            }
        }
        try trial.validate()
        return batch
    }

    func validatedMeals(_ settings: Settings, calendar: Calendar = .current) throws -> [MealChange] {
        let drafts = meals ?? []
        guard drafts.count <= 8 else { throw AIError.invalidDraft }
        return try drafts.map { try MealChange($0, settings: settings, calendar: calendar) }
    }
}

/// A meal plan the assistant proposes, resolved against the user's meals. Nothing is saved until confirmed.
struct MealChange: Equatable, Identifiable {
    let slot: MealSlot
    let day: Date
    /// Nil: take the plan away.
    let dish: String?
    let note: String?
    var id: String { "\(slot.id)|\(day.timeIntervalSince1970)" }

    init(slot: MealSlot, day: Date, dish: String?, note: String?) {
        self.slot = slot
        self.day = day
        self.dish = dish
        self.note = note
    }

    init(_ draft: TaskParseResponse.MealDraft, settings: Settings, calendar: Calendar) throws {
        let parts = draft.date.split(separator: "-").compactMap { Int($0) }
        let dish = draft.dish?.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = draft.note?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard parts.count == 3,
              let day = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              let slot = settings.meals.first(where: { $0.name == draft.meal.trimmingCharacters(in: .whitespaces) }),
              (dish ?? "x").count <= MealPlan.dishLimit, (note ?? "").count <= MealPlan.noteLimit
        else { throw AIError.invalidDraft }
        self.init(slot: slot, day: day, dish: dish?.isEmpty == true ? nil : dish, note: note?.isEmpty == true ? nil : note)
    }

    /// What the gateway gets back as a pending draft.
    func draft(calendar: Calendar) -> TaskParseResponse.MealDraft {
        TaskParseResponse.MealDraft(date: Self.dateString(day, calendar: calendar), meal: slot.name, dish: dish, note: note)
    }

    static func dateString(_ day: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Meal names and the plans from today on, so 「明天中午不吃海鲜了」 can find its meal.
    static func context(_ data: ParcelData, now: Date, calendar: Calendar) -> MealContext {
        let today = Meals.day(of: now, calendar: calendar)
        let plans = (data.mealPlans ?? []).filter { $0.day >= today }.sorted { $0.day < $1.day }.prefix(21)
            .compactMap { plan -> TaskParseResponse.MealDraft? in
                guard let slot = data.settings.meals.first(where: { $0.id == plan.slotID }) else { return nil }
                return TaskParseResponse.MealDraft(date: dateString(plan.day, calendar: calendar), meal: slot.name,
                                                   dish: plan.dish, note: plan.note)
            }
        return MealContext(slots: data.settings.meals.map(\.name), plans: Array(plans))
    }
}

struct MealContext: Codable, Equatable {
    let slots: [String]
    let plans: [TaskParseResponse.MealDraft]
}

enum AIError: LocalizedError {
    case gateway, provider, timeout, rejected
    case login, link, wait, storage, quota
    case invalidDraft, unavailable, tooLong, outdatedGateway
    var errorDescription: String? {
        switch self {
        case .gateway: return "云端解析失败（502），输入已保留，请稍后再试。"
        case .provider: return "AI 服务暂时无法返回结果，输入已保留。"
        case .timeout: return "解析超时，输入已保留，请稍后重试。"
        case .rejected: return "请求格式或大小超出限制，请精简内容后重试。"
        case .login: return "登录已过期，请重新登录。"
        case .link: return "登录失败，请检查受邀邮箱或重新获取登录链接。"
        case .wait: return "邮件发送过于频繁，请稍后再试。"
        case .storage: return "无法保存登录信息，请解锁设备后重试。"
        case .quota: return "今日解析次数已用完，明天再试。你仍可以手动添加任务。"
        case .invalidDraft: return "AI 返回的任务格式不正确，请重新描述。"
        case .unavailable: return "暂时连接不到 AI 服务，请稍后重试。"
        case .tooLong: return "每次输入最多 2000 字。"
        case .outdatedGateway: return "解析服务版本不匹配。已保留你的输入和任务草稿。"
        }
    }
}

protocol AIService {
    func parse(_ text: String, focusMinutes: Int, now: Date, history: [ConversationTurn], pending: [TaskParseResponse.Draft],
               meals: MealContext?, pendingMeals: [TaskParseResponse.MealDraft]) async throws -> TaskParseResponse
}

struct GatewayAIService: AIService {
    private struct Request: Encodable {
        let text: String
        let taskVersion = 4
        let utcOffsetMinutes: Int
        let goalContext: GoalContext?
        let userManual: String?
        let pendingPlans: [TaskParseResponse.PlanDraft]
        let focusMinutes: Int
        let now: String
        let recentConversation: [ConversationTurn]
        let pendingTasks: [TaskParseResponse.Draft]
        let mealContext: MealContext?
        let pendingMeals: [TaskParseResponse.MealDraft]
        let tone: AssistantTone?
    }
    var goals = GoalContext()
    /// 我的说明书, nil unless the user allows sharing it.
    var manual: String? = nil
    var pendingPlans: [TaskParseResponse.PlanDraft] = []
    var accessToken: String? = nil
    var tone: AssistantTone? = nil
    func parse(_ text: String, focusMinutes: Int, now: Date = .now, history: [ConversationTurn], pending: [TaskParseResponse.Draft],
               meals: MealContext? = nil, pendingMeals: [TaskParseResponse.MealDraft] = []) async throws -> TaskParseResponse {
        guard text.unicodeScalars.count <= 2000 else { throw AIError.tooLong }
        let format = ISO8601DateFormatter()
        format.timeZone = TimeZone(secondsFromGMT: 0)
        let data = try await send(Request(text: text, utcOffsetMinutes: TimeZone.current.secondsFromGMT(for: now) / 60, goalContext: goals.isEmpty ? nil : goals, userManual: manual, pendingPlans: pendingPlans, focusMinutes: focusMinutes, now: format.string(from: now), recentConversation: ConversationTurn.recent(history), pendingTasks: pending, mealContext: meals, pendingMeals: pendingMeals, tone: tone), timeout: 55)
        let result = try JSONDecoder().decode(TaskParseResponse.self, from: data)
        guard result.taskVersion == 4, result.contextVersion == 2 else { throw AIError.outdatedGateway }
        return result
    }

    private struct ListRequest: Encodable {
        let mode = "list"
        let text: String
    }

    /// 临时列表: the things to do in what was said. Only these words are sent.
    func list(_ text: String) async throws -> [String] {
        guard text.unicodeScalars.count <= 2000 else { throw AIError.tooLong }
        return try QuickItem.lines(fromAI: await send(ListRequest(text: text), timeout: 20))
    }

    static let tripLimit = 6000
    private struct TripRequest: Encodable {
        let mode = "trip"
        let text: String
    }

    /// 行程单: the stops in what was said or in a pasted travel guide. Only this text is sent.
    func trip(_ text: String) async throws -> [TripStop] {
        guard text.unicodeScalars.count <= Self.tripLimit else { throw AIError.tooLong }
        return try TripStop.stops(fromAI: await send(TripRequest(text: text), timeout: 50))
    }

    private func send(_ body: some Encodable, timeout: TimeInterval) async throws -> Data {
        var request: URLRequest
        if let accessToken {
            request = URLRequest(url: URL(string: ParcelAuth.base + "/functions/v1/parse")!)
            request.setValue("Bearer " + accessToken, forHTTPHeaderField:"Authorization")
            request.setValue(ParcelAuth.publishable, forHTTPHeaderField:"apikey")
        } else {
            #if DEBUG && targetEnvironment(simulator)
            request = URLRequest(url: URL(string: "http://127.0.0.1:8765/parse")!)
            #else
            throw AIError.login
            #endif
        }
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AIError.unavailable }
        if http.statusCode == 401 { throw AIError.login }
        if http.statusCode == 429 { throw AIError.quota }
        if [400,413].contains(http.statusCode) { throw AIError.rejected }
        if http.statusCode == 502 {
            let code = (try? JSONSerialization.jsonObject(with: data) as? [String:Any])?["code"] as? String
            if code == "invalid_output" { throw AIError.invalidDraft }
            if code == "provider" { throw AIError.provider }
            throw AIError.gateway
        }
        if http.statusCode == 504 { throw AIError.timeout }
        guard http.statusCode == 200 else { throw AIError.unavailable }
        return data
    }
}

import CryptoKit
import Security

enum MailThrottle: Error {
    case retry(Int), hourly

    static func reason(_ data: Data, retryAfter: String?) -> Self {
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String:Any]
        let message = (body?["msg"] as? String ?? body?["message"] as? String ?? "").lowercased()
        if message.contains("email rate limit exceeded") { return .hourly }
        if let seconds = retryAfter.flatMap(Int.init), (1...3600).contains(seconds) { return .retry(seconds) }
        if let match = message.range(of: #"[0-9]+(?= seconds?)"#,options:.regularExpression),
           let seconds = Int(message[match]), (1...3600).contains(seconds) { return .retry(seconds) }
        return .retry(30)
    }
}

enum ParcelAuth {
    static func mailURL(_ raw: String) -> URL? {
        guard let u = URLComponents(string:raw.trimmingCharacters(in:.whitespacesAndNewlines)),
              u.scheme == "https", u.host == URL(string:base)?.host,
              u.user == nil, u.password == nil, u.port == nil, u.fragment == nil,
              u.percentEncodedPath == "/auth/v1/verify", let items = u.queryItems,
              Set(items.map(\.name)).count == items.count,
              items.contains(where: { $0.name == "token" && !($0.value ?? "").isEmpty }),
              items.contains(where: { $0.name == "type" && $0.value == "magiclink" }),
              items.contains(where: { $0.name == "redirect_to" && $0.value == callback })
        else { return nil }
        return u.url
    }

    static func nextSend(_ sends: [Double], now: Double) -> Double {
        let recent = sends.filter { $0 > now - 3600 && $0 <= now }.sorted()
        guard let last = recent.last else { return 0 }
        return max(last + 30, recent.count >= 10 ? recent[recent.count-10] + 3600 : 0)
    }

    static let base = "https://eqrwymylblbcehfeseka.supabase.co"
    static let publishable = "sb_publishable_Z9HemUNuJFZqxl_M-vWXiA_ccq3UOs7"
    static let callback = "com.pilecarrot.parcel.mobile://auth/callback"

    struct Session: Codable {
        let access_token: String
        let refresh_token: String
        let expires_in: Int
    }

    struct Account: Equatable {
        let id: UUID
        let email: String?
    }

    /// Whose access token it is. Only read to tell accounts apart on this phone; the server checks the signature.
    static func account(_ token: String) -> Account? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var body = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        body += String(repeating: "=", count: (4 - body.count % 4) % 4)
        guard let data = Data(base64Encoded: body),
              let claims = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = (claims["sub"] as? String).flatMap(UUID.init(uuidString:)) else { return nil }
        return Account(id: id, email: claims["email"] as? String)
    }

    static func request(_ path: String, body: [String: Any]) async throws -> Data {
        var req = URLRequest(url: URL(string: base + "/auth/v1/" + path)!)
        req.httpMethod = "POST"
        req.setValue(publishable, forHTTPHeaderField: "apikey")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: req)
        guard let http = response as? HTTPURLResponse else { throw AIError.unavailable }
        if http.statusCode == 429 {
            if path.hasPrefix("otp?") { throw MailThrottle.reason(data,retryAfter:http.value(forHTTPHeaderField:"Retry-After")) }
            throw AIError.wait
        }
        guard (200..<300).contains(http.statusCode) else {
            if path.contains("refresh_token"), [400,401,403].contains(http.statusCode) { throw AIError.login }
            throw AIError.link
        }
        return data
    }

    static func query(_ name: String) -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:"com.pilecarrot.parcel.staging",
         kSecAttrAccount as String:name]
    }
    static func stored(_ name: String) -> String? {
        var q = query(name)
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data:data, encoding:.utf8)
    }
    static func save(_ name: String, _ value: String) throws {
        let q = query(name)
        let attrs: [String:Any] = [kSecValueData as String:Data(value.utf8),
            kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(q.merging(attrs) { _,new in new } as CFDictionary,nil)
        }
        guard status == errSecSuccess else { throw AIError.storage }
    }
    static func clear(_ name: String) {
        SecItemDelete(query(name) as CFDictionary)
    }
}

struct AssistantTone: Codable, Equatable {
    enum Style: String, Codable, CaseIterable {
        case companion, cat, butler, secretary, mentor, standard

        var label: String {
            switch self {
            case .companion: "陪伴型（实验）"
            case .cat: "喵喵"
            case .butler: "管家"
            case .secretary: "秘书"
            case .mentor: "导师"
            case .standard: "标准"
            }
        }

        var sample: String {
            switch self {
            case .companion: "卡住了也没关系咪，你已经把资料找齐了。"
            case .cat: "资料到齐啦喵！"
            case .butler: "资料已备齐，辛苦了。"
            case .secretary: "资料齐全，下一步是拟标题。"
            case .mentor: "找齐资料是第一步，标题能帮你理清思路。"
            case .standard: "资料已齐。"
            }
        }
    }

    enum Emoji: String, Codable { case off, rare, moderate }
    enum Nudge: String, Codable { case gentle, normal, direct }

    var style: Style = .standard
    var emoji: Emoji = .off
    var nudge: Nudge = .normal

    var sample: String {
        let step = switch nudge {
        case .gentle: "要不要先写个临时标题？"
        case .normal: "接下来可以写个临时标题。"
        case .direct: "现在先写一个标题。"
        }
        return style.sample + (emoji == .moderate ? "🥺" : "") + step + (emoji == .off ? "" : "🐾")
    }
}

struct AssistantPreferences: Codable, Equatable {
    static let key = "parcel.assistant.v1"
    var tone = AssistantTone()
    var name = ""

    static func load(_ defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: key),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }

    func save(_ defaults: UserDefaults = .standard) throws {
        defaults.set(try JSONEncoder().encode(self), forKey: Self.key)
    }

    // Personalize only the displayed message. Keep the name out of model history.
    func addressed(_ reply: String) -> String {
        let prefix = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix.isEmpty ? reply : prefix + "，" + reply
    }

    /// Under 「2 分钟启动」, before the first pomodoro. Light on purpose: no promises, no pressure.
    var launchLine: String {
        switch tone.style {
        case .companion: "先照顾一下自己咪，慢慢来就好。"
        case .cat: "先舔舔毛，再出发喵～"
        case .butler: "请先进行今日的机体护理，祝您任务顺利。"
        case .secretary: "开始前有几项准备，请逐一确认。"
        case .mentor: "先把环境理顺，开始会轻松一点。"
        case .standard: "先做几件小事，再开始。"
        }
    }

    /// What 小P says when the chat opens: written here, not by the AI. `next` is something starting soon.
    func greeting(now: Date = .now, doneToday: Int, next: (title: String, start: Date)?,
                  calendar: Calendar = .current) -> String {
        let clock = calendar.dateComponents([.hour, .minute], from: now)
        let who = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let call = (who.isEmpty ? "指挥官" : who) + "，"
        let hello: String
        switch clock.hour ?? 12 {
        case 23, 0..<5:
            let line = switch tone.style {
            case .companion: "夜深了，先去睡觉吧咪。放不下的事说一句，我帮你记着。"
            case .cat: "夜深啦，先去睡觉喵！要记的说一句就好。"
            case .butler: "夜深了，请早些歇息。要记的事交给我就好。"
            case .secretary: "已经是深夜，建议先休息。要记的事可以现在说。"
            case .mentor: "夜深了，睡够了明天才想得清楚。放不下的先写给我。"
            case .standard: "夜深了，先去睡觉吧。要记的事说一句就好。"
            }
            return call + line
        case 5..<11: hello = "早上好"
        case 11..<14: hello = "中午好"
        case 14..<18: hello = "下午好"
        default: hello = doneToday > 0 ? "今天辛苦了" : "晚上好"
        }
        var soon = ""
        if let next {
            let at = calendar.dateComponents([.hour, .minute], from: next.start)
            soon = String(format: "%02d:%02d 有「", at.hour ?? 0, at.minute ?? 0) + next.title + "」。"
        }
        let (end, ask) = switch tone.style {
        case .companion: ("咪～", "有什么想让我帮你记下来的吗？")
        case .cat: ("喵！", "有什么要记的喵？")
        case .butler: ("。", "您有什么任务需要记录吗？")
        case .secretary: ("。", "有需要安排的任务吗？")
        case .mentor: ("。", "现在最想推进哪一件？")
        case .standard: ("！", "有什么任务需要记录吗？")
        }
        return call + hello + end + soon + ask
    }
}

extension ParcelData {
    static func nameKey(_ text: String) -> String {
        text.lowercased().filter { !$0.isWhitespace }
    }

    static func resolve(_ reference: String, in tasks: [WorkTask]) throws -> WorkTask {
        let key = nameKey(reference)
        guard !key.isEmpty else { throw AIError.invalidDraft }
        let exact = tasks.filter { nameKey($0.title) == key || nameKey($0.displayTitle) == key }
        let matches = exact.isEmpty && key.count >= 3 ? tasks.filter { nameKey($0.title).hasPrefix(key) } : exact
        guard !matches.isEmpty else { throw DataError.invalid("没找到「\(reference)」。请核对名称，或明确说要一起新建。") }
        guard matches.count == 1 else { throw DataError.invalid("「\(reference)」匹配了多项，请用「[大类]完整任务名」区分。") }
        return matches[0]
    }

    mutating func confirmDrafts(tasks additions: [WorkTask], meals: [MealChange], at now: Date = .now) {
        for task in additions {
            if let parent = task.parentTaskID {
                plan.removeAll { $0.taskID == parent && $0.start >= now }
                previousPlan = nil
            }
            if let index = tasks.firstIndex(where: { $0.id == task.id }) {
                let old = tasks[index]
                tasks[index] = task
                if let node = nodes.firstIndex(where: { $0.taskID == task.id }) {
                    nodes[node].title = task.title
                    if old.parentTaskID != task.parentTaskID {
                        nodes[node].parentID = task.parentTaskID.flatMap { id in nodes.first { $0.taskID == id }?.id }
                    }
                }
                if task.trip != nil, task.status == .done { settleStops(of: task.id, done: true, at: now) }
                if task.status == .done { plan.removeAll { $0.taskID == task.id && $0.end > now } }
                previousPlan = nil
            } else { addTask(task) }
        }
        for change in meals {
            setMealPlan(change.slot.id, day: change.day, dish: change.dish ?? "", note: change.note, at: now)
        }
    }
}

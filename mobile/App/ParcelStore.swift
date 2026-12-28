import SwiftUI
import UserNotifications

@MainActor
final class ParcelStore: ObservableObject {
    /// One store for the app and for Siri and Shortcuts, so an intent's change shows at once.
    static let shared = ParcelStore()

    @Published private(set) var data = ParcelData()
    @Published var error: String?
    @Published private(set) var canEdit = true
    /// A short message shown at the bottom for a moment, then gone on its own.
    @Published var notice: String?
    /// The data as the last sync left it, so automatic sync can skip the save that sync itself made.
    private(set) var lastSynced: ParcelData?
    private var newerFile = false
    /// A new phone, still on the welcome pages. A phone that already has data never sees them.
    @Published private(set) var welcoming = false
    private static let welcomedKey = "parcel.welcomed"
    private let file = URL.applicationSupportDirectory.appending(path: "ParcelMobile/state.json")
    private let center = UNUserNotificationCenter.current()
    private var notificationTask: Task<Void, Never>?
    private var mealTask: Task<Void, Never>?
    private var eventTask: Task<Void, Never>?

    init() {
        do {
            let bytes = try Data(contentsOf: file)
            let header = try JSONDecoder().decode(VersionHeader.self, from: bytes)
            if header.version > 2 {
                newerFile = true
                canEdit = false
                error = "本机数据来自新版 Parcel，请更新后再打开。原文件已保留。"
                return
            }
            data = try ParcelData.decode(bytes)
            if header.version == 1 {
                let recovery = file.deletingLastPathComponent().appending(path: "before-v2-\(UUID()).json")
                try FileManager.default.copyItem(at: file, to: recovery)
                try data.encoded().write(to: file, options: .atomic)
            }
        } catch let failure as CocoaError where failure.code == .fileReadNoSuchFile {
            welcoming = Onboarding.enabled && !UserDefaults.standard.bool(forKey: Self.welcomedKey)
            return
        } catch {
            canEdit = false
            self.error = "本地数据读取失败。原文件已保留，可通过备份恢复。"
        }
    }

    /// The welcome pages are done or skipped. Reminders are set up now, so the system asks about them only here.
    func finishWelcome() {
        UserDefaults.standard.set(true, forKey: Self.welcomedKey)
        // They were just asked about their mornings: the wake-up page waits until tomorrow.
        let calendar = Calendar.current
        let today = Meals.day(of: .now, calendar: calendar)
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) {
            UserDefaults.standard.set(tomorrow.addingTimeInterval(Double(Meals.dayStart * 60)).timeIntervalSince1970,
                                      forKey: "parcel.wakeSkippedUntil")
        }
        change(source: .system) { $0.skipEarlierMeals() }
        withAnimation { welcoming = false }
        tidy()
    }

    /// Plans again from now and applies it at once; the old plan stays as `previousPlan`.
    func reschedule() {
        let preview = Scheduler.generate(data)
        if change({ $0.previousPlan = $0.plan; $0.plan = preview.blocks }) { notice = "已自动安排" }
    }

    /// 状态条 moved: today is planned again to match.
    func setMood(_ level: Int) {
        let changed = change {
            $0.setMood(level)
            let preview = Scheduler.generate($0)
            $0.previousPlan = $0.plan
            $0.plan = preview.blocks
        }
        if changed { notice = "\(MoodLog.labels[level] ?? "正常") · 已重新安排今天" }
    }

    @discardableResult
    func change(_ edit: (inout ParcelData) -> Void) -> Bool {
        guard canEdit else { error = "请先从备份恢复数据"; return false }
        return change(source: .user, edit)
    }

    @discardableResult
    func change(source: RecordSource, _ edit: (inout ParcelData) -> Void) -> Bool {
        guard canEdit else { return false }
        var copy = data
        edit(&copy)
        copy.fileCategories()
        copy.tidyTrips()
        copy.advanceRepeats()
        do { try copy.recordChanges(from: data, source: source) }
        catch { self.error = error.localizedDescription; return false }
        return save(copy)
    }

    private func save(_ copy: ParcelData) -> Bool {
        do {
            try copy.validate()
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try copy.encoded().write(to: file, options: .atomic)
            let oldSession = data.active
            let oldEvents = data.allEvents
            data = copy
            canEdit = true
            if oldSession != copy.active { updateNotification(oldID: oldSession?.id) }
            updateMealNotifications()
            if oldEvents != copy.allEvents { updateEventAlerts() }
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func readBackup(_ url: URL) -> ParcelData? {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do { return try ParcelData.decode(Data(contentsOf: url)) }
        catch { self.error = error.localizedDescription; return nil }
    }

    func restore(_ backup: ParcelData) {
        guard !newerFile else { return }
        do {
            if FileManager.default.fileExists(atPath: file.path) {
                let recovery = file.deletingLastPathComponent().appending(path: "before-restore-\(UUID()).json")
                try FileManager.default.copyItem(at: file, to: recovery)
            }
            _ = save(backup)
        } catch { self.error = error.localizedDescription }
    }

    func start(_ mode: FocusMode, task: WorkTask? = nil) {
        // A rest gives way to the next piece of work.
        guard data.active == nil || data.active?.mode != .work else { error = "请先处理当前计时"; return }
        if let task, !data.subtasks(of: task).isEmpty || data.remaining(task) == 0 || isBlocked(task) {
            error = "请先完成前置任务，或检查剩余工作量"
            return
        }
        let now = Date()
        let minutes = task.map { min(data.segment(for: $0), data.remaining($0)) } ?? data.settings.minutes(for: mode)
        change {
            $0.active = FocusSession(taskID: task?.id, projectID: data.projectID(of: task?.id),
                                     title: task?.displayTitle ?? mode.rawValue, mode: mode,
                                     created: now, total: minutes * 60, runningSince: now)
            if mode == .work, UserDefaults.standard.object(forKey: ConfessionRoom.showKey) as? Bool ?? true {
                let line = $0.drawConfession(for: task?.id, now: now)
                $0.active?.confessionID = line
            }
            if let task, let index = $0.tasks.firstIndex(where: { $0.id == task.id }) {
                $0.tasks[index].status = .active
            }
        }
    }

    /// Daily upkeep: deletes 想做 past their expiry, moves missed repeating tasks on, and refreshes meal and event reminders.
    func tidy(now: Date = .now) {
        // Filing would save a file, and a phone with a file counts as set up: the welcome pages would not come back.
        guard !welcoming else { return }
        updateEventAlerts()
        let expired = data.expiredWishes(now: now)
        if canEdit, !expired.isEmpty || data.deletions?.contains(where: { $0.archived != nil && now.timeIntervalSince($0.deletedAt) >= 30 * 86400 }) == true {
            change(source: .system) { data in for id in expired { data.removeTask(id, withSubtasks: true) } }
        } else if canEdit, data.needsFiling || data.repeatsAreBehind(now: now) {
            // Every change files 大类 and moves repeating tasks on.
            change(source: .system) { _ in }
        } else {
            updateMealNotifications()
        }
    }

    /// Marks a meal. One marked after its time had pushed work back: plan the rest of the day again.
    func markMeal(_ item: Meals.Item, _ status: MealStatus?) {
        let now = Date()
        let wasLate = item.holdsTime(at: now) && item.isLate(at: now)
        change { data in
            data.setMeal(item.slot.id, day: item.day, status, at: now)
            if wasLate && status != nil && data.active == nil {
                let preview = Scheduler.generate(data, now: now)
                data.previousPlan = data.plan
                data.plan = preview.blocks
            }
        }
    }

    func goodnight() { change { $0.sayGoodnight(at: .now) } }

    func undoGoodnight() { change { $0.undoGoodnight(at: .now) } }

    /// 先收个尾: the next piece of work first, then bedtime again.
    func deferSleep() { change { $0.deferSleep(at: .now) } }

    func recordWake(_ at: Date, day: Date) { change { $0.recordWake(at, day: day) } }

    /// One reminder at each meal's time, and one more an hour later if it isn't marked, for the next day and a half.
    /// Reminders before fixed events (default 15 and 5 minutes) and their alarms, for the next 7 days.
    /// Runs on every change to events and once at launch, so the window moves forward.
    func updateEventAlerts() {
        guard !welcoming else { return }
        eventTask?.cancel()
        let now = Date()
        let reminders = EventAlerts.reminders(data, now: now)
        let alarms = EventAlerts.alarms(data, now: now)
        eventTask = Task {
            let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("event-") }
            center.removePendingNotificationRequests(withIdentifiers: pending)
            // Without AlarmKit, or if alarms are not allowed, the alarm becomes a notification at the start.
            var fallback: [FixedEvent] = []
            if EventAlarms.available {
                if !(await EventAlarms.sync(alarms)) { fallback = alarms }
            } else { fallback = alarms }
            guard !Task.isCancelled, !reminders.isEmpty || !fallback.isEmpty,
                  (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            let atStart = fallback.map {
                EventAlerts.Reminder(id: "event-\($0.id)-alarm", eventID: $0.id, fire: $0.start, title: $0.title, body: "现在开始")
            }
            for item in reminders + atStart where item.fire > .now && !Task.isCancelled {
                let content = UNMutableNotificationContent()
                content.title = item.title
                content.body = item.body
                content.sound = .default
                if item.id.hasSuffix("-alarm") { content.interruptionLevel = .timeSensitive }
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: item.fire.timeIntervalSinceNow, repeats: false)
                try? await center.add(UNNotificationRequest(identifier: item.id, content: content, trigger: trigger))
            }
        }
    }

    private func updateMealNotifications() {
        guard !welcoming else { return }
        mealTask?.cancel()
        let now = Date()
        let end = now.addingTimeInterval(36 * 3600)
        let items = Meals.items(data, from: now.addingTimeInterval(-3600), to: end, now: now, calendar: .current)
            .filter { $0.status == nil }
        let calendar = Calendar.current
        let tonight = Meals.day(of: now, calendar: calendar)
        let bedtimes = [tonight, calendar.date(byAdding: .day, value: 1, to: tonight) ?? tonight].compactMap { day -> Date? in
            guard !(data.nights ?? []).contains(where: { $0.day == day }),
                  let start = Sleep.slot(data.settings, day: day, calendar: calendar)?.start, start > now, start < end
            else { return nil }
            return start
        }
        let deadlinesFit = Scheduler.deadlinesFit(data, factor: data.settings.sleepSafetyFactor, now: now, calendar: calendar)
        mealTask = Task {
            let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("meal-") }
            center.removePendingNotificationRequests(withIdentifiers: pending)
            guard !Task.isCancelled, !items.isEmpty || !bedtimes.isEmpty,
                  (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            for item in items {
                for (offset, body) in [(0.0, "\(item.slot.name)时间到了。吃完点一下「吃完了」。"),
                                       (3600.0, "\(item.slot.name)还没吃吗？先吃点东西再继续。")] {
                    let time = item.scheduled.addingTimeInterval(offset)
                    guard time > now, !Task.isCancelled else { continue }
                    let content = UNMutableNotificationContent()
                    content.title = item.slot.name
                    content.body = body
                    content.sound = .default
                    let trigger = UNTimeIntervalNotificationTrigger(timeInterval: time.timeIntervalSince(now), repeats: false)
                    try? await center.add(UNNotificationRequest(identifier: "meal-\(item.id)-\(Int(offset))",
                                                                content: content, trigger: trigger))
                }
            }
            // Bedtime, unless deadlines are tight right now.
            for start in bedtimes where deadlinesFit && !Task.isCancelled {
                let content = UNMutableNotificationContent()
                content.title = "睡觉时间"
                content.body = "今天到这里。点「晚安」，没做完的明天再排。"
                content.sound = .default
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: start.timeIntervalSince(now), repeats: false)
                try? await center.add(UNNotificationRequest(identifier: "meal-sleep-\(Int(start.timeIntervalSince1970))",
                                                            content: content, trigger: trigger))
            }
        }
    }

    func isBlocked(_ task: WorkTask) -> Bool {
        data.isBlocked(task)
    }

    func togglePause() {
        guard let session = data.active, session.elapsed(at: .now) < Double(session.total) else { return }
        change {
            if session.runningSince == nil { $0.active?.runningSince = .now }
            else { $0.active?.pause(at: .now) }
        }
    }

    func finish(source: RecordSource = .user) {
        guard let session = data.active else { return }
        let now = Date()
        let seconds = Int(session.elapsed(at: now))
        change(source: source) {
            $0.active = nil
            // A pomodoro done (most of it) moves 状态 one step towards normal.
            if session.mode == .work && seconds * 5 >= session.total * 4 {
                $0.easeMood(now: now)
                $0.creditConfession(session.confessionID)
            }
            if session.mode == .work && seconds >= 60 {
                let end = min(now, session.deadline ?? now)
                $0.records.append(FocusRecord(id: session.id, taskID: session.taskID, projectID: session.projectID,
                                              title: session.title, date: session.created, seconds: seconds,
                                              endedAt: end))
                // Then a rest, with room to leave a note for next time.
                $0.active = $0.rest(after: session, endedAt: end, now: now)
            }
        }
    }

    func setNextStep(_ text: String, project id: UUID) {
        guard data.tasks.first(where: { $0.id == id }).map({ ($0.nextStep ?? "") != text.trimmingCharacters(in: .whitespacesAndNewlines) }) == true
        else { return }
        change { $0.setNextStep(text, project: id) }
    }

    private func updateNotification(oldID: UUID?) {
        notificationTask?.cancel()
        if let oldID {
            center.removePendingNotificationRequests(withIdentifiers: [oldID.uuidString])
            center.removeDeliveredNotifications(withIdentifiers: [oldID.uuidString])
        }
        guard let session = data.active, let deadline = session.deadline, deadline > .now else { return }
        notificationTask = Task {
            do {
                guard try await center.requestAuthorization(options: [.alert, .sound]), !Task.isCancelled,
                      data.active == session, deadline > .now else { return }
                let content = UNMutableNotificationContent()
                content.title = "\(session.mode.rawValue)结束"
                content.body = session.title
                // The chime picked in Settings, made by Tools/make_sounds.swift.
                content.sound = FocusChime.current.notificationSound
                // In the foreground the app rings it itself, with the celebration.
                content.userInfo = ["focusWork": session.mode == .work]
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, deadline.timeIntervalSinceNow), repeats: false)
                try await center.add(UNNotificationRequest(identifier: session.id.uuidString, content: content, trigger: trigger))
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

final class ParcelNotifications: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        notification.request.content.userInfo["focusWork"] as? Bool == true ? [.banner] : [.banner, .sound]
    }
}

/// Whose data is on this phone. It only ever syncs with that account.
extension ParcelStore {
    private static let ownerKey = "parcel.account.owner"
    /// Private to a person but kept outside `ParcelData`.
    private static let personalKeys = [InboxNote.key, "shareMealPlansAI", ManualView.shareKey, "syncLifeRecords", AIConsent.key,
                                       AssistantPreferences.key, FocusGoal.key, ConfessionRoom.nameKey, ConfessionRoom.iconKey,
                                       "parcel.tasks.scope", "parcel.tasks.hidden", HomeTool.key, HomeTool.listKey]

    var owner: UUID? { UserDefaults.standard.string(forKey: Self.ownerKey).flatMap(UUID.init(uuidString:)) }

    /// Data made before signing in goes to the first account that signs in.
    func claim(for account: UUID) {
        if owner == nil { UserDefaults.standard.set(account.uuidString, forKey: Self.ownerKey) }
    }

    private func shelf(_ account: UUID) -> URL {
        file.deletingLastPathComponent().appending(path: "account-\(account.uuidString).json")
    }

    /// Puts the current account's data away on this phone and brings out the other's, or starts it empty.
    func switchAccount(to account: UUID) throws {
        guard let owner, owner != account else { return claim(for: account) }
        guard canEdit else { throw DataError.invalid("请先从备份恢复数据") }
        guard data.active == nil else { throw DataError.invalid("请先结束正在进行的计时，再换账号。") }
        let next = FileManager.default.fileExists(atPath: shelf(account).path)
            ? try ParcelData.decode(Data(contentsOf: shelf(account))) : ParcelData()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.encoded().write(to: shelf(owner), options: .atomic)
        guard save(next) else { throw DataError.invalid("换账号没有成功，数据没有变。") }
        let defaults = UserDefaults.standard
        defaults.set(account.uuidString, forKey: Self.ownerKey)
        lastSynced = nil
        let kept = defaults.dictionary(forKey: "parcel.account.\(account.uuidString)") ?? [:]
        defaults.set(defaults.dictionaryRepresentation().filter { Self.personalKeys.contains($0.key) },
                     forKey: "parcel.account.\(owner.uuidString)")
        for key in Self.personalKeys {
            if let value = kept[key] { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
    }
}

extension ParcelStore {
    private struct SyncRequest: Encodable {
        let include_life: Bool
        var expected: Int?
        var payload: ParcelSnapshot?
    }
    private struct SyncReply: Decodable {
        let revision: Int
        let payload: ParcelSnapshot
    }

    func sync(token: String, includeLife: Bool) async throws {
        guard canEdit else { throw DataError.invalid("请先检查本机数据。") }
        guard let account = ParcelAuth.account(token)?.id else { throw AIError.login }
        claim(for: account)
        guard owner == account else { throw DataError.invalid("这台手机上是另一个账号的数据，请退出后重新登录。") }
        func rpc(_ body: SyncRequest) async throws -> SyncReply? {
            var request = URLRequest(url: URL(string: ParcelAuth.base + "/rest/v1/rpc/parcel_sync_v2")!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(ParcelAuth.publishable, forHTTPHeaderField: "apikey")
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            request.httpBody = try ParcelCodec.encoder().encode(body)
            let (bytes,response) = try await URLSession.shared.data(for: request)
            // The account was switched meanwhile: this reply is not for the data now on the phone.
            guard owner == account else { throw CancellationError() }
            let status = (response as? HTTPURLResponse)?.statusCode
            if status == 426 { throw DataError.invalid("请更新 Parcel 后再同步。") }
            if status == 409 { return nil }
            guard status == 200 else { throw DataError.invalid("云同步失败，请检查登录、版本或快照大小。") }
            struct Header: Decodable { let payload: VersionHeader }
            guard try JSONDecoder().decode(Header.self, from: bytes).payload.version == 2 else {
                throw DataError.invalid("请更新 Parcel 后再同步。")
            }
            return try ParcelCodec.decoder().decode(SyncReply.self, from: bytes)
        }
        for _ in 0..<3 {
            guard let remote = try await rpc(SyncRequest(include_life: includeLife)) else { continue }
            guard !includeLife || UserDefaults.standard.bool(forKey: "syncLifeRecords") else { throw CancellationError() }
            let baseline = data
            let merged = try data.merging(remote.payload.state(includeLife: includeLife))
            // Nothing new for the cloud: keep its revision and only save what arrived.
            if ParcelSnapshot(merged, includeLife: includeLife).holdsSameRecords(as: remote.payload) {
                guard merged == data || save(merged) else { throw DataError.invalid("本机保存失败，请重试同步。") }
                lastSynced = data
                return
            }
            let write = SyncRequest(include_life: includeLife, expected: remote.revision,
                                    payload: ParcelSnapshot(merged, includeLife: includeLife))
            guard let saved = try await rpc(write) else { continue }
            guard baseline == data else { continue }
            guard !includeLife || UserDefaults.standard.bool(forKey: "syncLifeRecords") else { throw CancellationError() }
            let result = try data.merging(saved.payload.state(includeLife: includeLife))
            guard save(result) else { throw DataError.invalid("本机保存失败，请重试同步。") }
            lastSynced = data
            return
        }
        throw DataError.invalid("同步期间数据发生变化，请稍后重试。")
    }
}

/// Syncs on its own while signed in: when the app opens or goes to the background, and a few seconds after a change.
@MainActor
final class AutoSync: ObservableObject {
    static let key = "autoSync"
    @Published private(set) var running = false
    @Published private(set) var status = ""
    private var pending: Task<Void, Never>?
    private var again = false

    static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    func request(_ store: ParcelStore, _ login: CloudLogin, after delay: Duration = .zero, manual: Bool = false) {
        guard manual || Self.enabled, login.signedIn, store.canEdit else { return }
        // A sync under way reads again afterwards instead of being cut off mid-write.
        guard !running else { again = true; return }
        pending?.cancel()
        pending = Task { [weak self] in
            if delay > .zero {
                do { try await Task.sleep(for: delay) } catch { return }
            }
            await self?.run(store, login)
        }
    }

    private func run(_ store: ParcelStore, _ login: CloudLogin) async {
        guard !running else { again = true; return }
        running = true
        // Leaving the app gives the last upload time to finish.
        let background = UIApplication.shared.beginBackgroundTask(withName: "Parcel sync")
        do {
            let token = try await login.access()
            try await store.sync(token: token, includeLife: UserDefaults.standard.bool(forKey: "syncLifeRecords"))
            status = "已同步 " + Date.now.formatted(date: .omitted, time: .shortened)
        } catch AIError.login {
            status = "登录已失效，请在设置里重新登录"
        } catch is CancellationError {
            status = ""
        } catch {
            status = error.localizedDescription
        }
        running = false
        if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
        if again {
            again = false
            request(store, login, after: .seconds(1))
        }
    }
}

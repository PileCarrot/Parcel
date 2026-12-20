import SwiftUI
import UserNotifications

@MainActor
final class ParcelStore: ObservableObject {
    @Published private(set) var data = ParcelData()
    @Published var error: String?
    @Published private(set) var canEdit = true
    private let file = URL.applicationSupportDirectory.appending(path: "ParcelMobile/state.json")
    private let center = UNUserNotificationCenter.current()
    private var notificationTask: Task<Void, Never>?
    private var mealTask: Task<Void, Never>?

    init() {
        do {
            data = try ParcelData.decode(Data(contentsOf: file))
        } catch let failure as CocoaError where failure.code == .fileReadNoSuchFile {
            return
        } catch {
            canEdit = false
            self.error = "本地数据读取失败。原文件已保留，可通过备份恢复。"
        }
    }

    @discardableResult
    func change(_ edit: (inout ParcelData) -> Void) -> Bool {
        guard canEdit else { error = "请先从备份恢复数据"; return false }
        var copy = data
        edit(&copy)
        return save(copy)
    }

    private func save(_ copy: ParcelData) -> Bool {
        do {
            try copy.validate()
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try copy.encoded().write(to: file, options: .atomic)
            let oldSession = data.active
            data = copy
            canEdit = true
            if oldSession != copy.active { updateNotification(oldID: oldSession?.id) }
            updateMealNotifications()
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
            if let task, let index = $0.tasks.firstIndex(where: { $0.id == task.id }) {
                $0.tasks[index].status = .active
            }
        }
    }

    /// Daily upkeep: deletes 想做 past their expiry and refreshes meal reminders.
    func tidy(now: Date = .now) {
        let expired = data.expiredWishes(now: now)
        if canEdit, !expired.isEmpty {
            change { data in for id in expired { data.removeTask(id, withSubtasks: true) } }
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
    private func updateMealNotifications() {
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

    func finish() {
        guard let session = data.active else { return }
        let now = Date()
        let seconds = Int(session.elapsed(at: now))
        change {
            $0.active = nil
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
                // A soft bowl, made by Tools/make_sounds.swift.
                content.sound = UNNotificationSound(named: UNNotificationSoundName("focus-end.caf"))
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
        [.banner, .sound]
    }
}

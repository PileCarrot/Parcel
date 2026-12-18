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
        guard data.active == nil else { error = "请先处理当前计时"; return }
        if let task, !data.subtasks(of: task).isEmpty || data.remaining(task) == 0 || isBlocked(task) {
            error = "请先完成前置任务，或检查剩余工作量"
            return
        }
        let now = Date()
        let minutes = task.map { min($0.segment, data.remaining($0)) } ?? data.settings.minutes(for: mode)
        change {
            $0.active = FocusSession(taskID: task?.id, projectID: task?.projectID,
                                     title: task?.displayTitle ?? mode.rawValue, mode: mode,
                                     created: now, total: minutes * 60, runningSince: now)
            if let task, let index = $0.tasks.firstIndex(where: { $0.id == task.id }) {
                $0.tasks[index].status = .active
            }
        }
    }

    func isBlocked(_ task: WorkTask) -> Bool {
        task.dependencies.contains { id in
            data.tasks.first(where: { $0.id == id }).map { data.remaining($0) > 0 } ?? true
        }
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
            if session.mode == .work && seconds >= 60 {
                $0.records.append(FocusRecord(id: session.id, taskID: session.taskID, projectID: session.projectID,
                                              title: session.title, date: session.created, seconds: seconds,
                                              endedAt: min(now, session.deadline ?? now)))
            }
            $0.active = nil
        }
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
                content.sound = .default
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

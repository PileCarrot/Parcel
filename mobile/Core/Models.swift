import Foundation

enum TaskStatus: String, Codable, CaseIterable { case pending = "未开始", active = "进行中", done = "已完成" }
enum Energy: String, Codable, CaseIterable { case low = "低", medium = "中", high = "高" }
/// `chore`: errands and housework. Planned at face value and not counted as focus.
enum TaskKind: String, Codable, CaseIterable { case input = "输入", output = "输出", other = "其他", chore = "生活" }

/// Optional labels for when a task can be picked up. They filter the task list; the scheduler ignores them.
/// A task can have several, but only one place (`home` or `school`).
enum TaskTag: String, Codable, CaseIterable {
    case vibeCoding, commute, tokenHeavy, home, school

    var label: String {
        switch self {
        case .vibeCoding: "Vibe coding 时可做"
        case .commute: "通勤可做"
        case .tokenHeavy: "Token 消耗大"
        case .home: "在家做"
        case .school: "在学校做"
        }
    }
    var isPlace: Bool { self == .home || self == .school }
    static let special: [TaskTag] = [.vibeCoding, .commute, .tokenHeavy]
    static let places: [TaskTag] = [.home, .school]
}

enum TaskCategory {
    static let coursework = "课内作业和复习"
    static let software = "软件和基础知识学习"
    static let work = "作业和实习"
    static let selfManagement = "时间和自我管理"
    /// For tasks the assistant added; the user can move them later.
    static let unsorted = "待分类"
    static let defaults = [coursework, software, work, selfManagement]
}

/// A category's colour in the calendar and task list. Blue and yellow are left to sleep and meals.
enum CategoryColor: String, Codable, CaseIterable {
    case orange, green, mint, purple, gray

    var label: String {
        switch self {
        case .orange: "橙色"
        case .green: "浅绿"
        case .mint: "薄荷绿"
        case .purple: "紫色"
        case .gray: "灰色"
        }
    }

    private static let work = ["学业", "科研", "课", "作业", "复习", "考试", "论文", "项目", "职业", "求职", "实习", "工作", "软件", "学习"]
    private static let leisure = ["社交", "旅行", "旅游", "文化", "玩", "娱乐", "朋友", "聚会", "约", "兴趣", "爱好"]

    /// Until the user picks one: study, projects and career in orange; going out, friends and travel in light green.
    static func suggested(for category: String) -> CategoryColor {
        if work.contains(where: { category.contains($0) }) { return .orange }
        if leisure.contains(where: { category.contains($0) }) { return .green }
        return .mint
    }
}

/// How close a deadline is, in calendar days; the task list colours the date by it.
enum DueUrgency: Equatable {
    /// More than a week away, within a week, within three days, past.
    case far, week, soon, overdue

    init(due: Date, now: Date = .now, calendar: Calendar = .current) {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: due)).day ?? 0
        if due < now { self = .overdue }
        else if days <= 3 { self = .soon }
        else if days <= 7 { self = .week }
        else { self = .far }
    }
}

struct WorkTask: ParcelRecord {
    var createdAt = Date()
    var updatedAt = Date()
    var deletedAt: Date?
    var source = RecordSource.user
    private(set) var id = UUID()
    var title = ""
    var category: String?
    var parentTaskID: UUID?

    var displayTitle: String { category.map { "[\($0)]\(title)" } ?? title }

    var status = TaskStatus.pending
    var completedAt: Date?
    var estimate = 125
    /// Pomodoros of `work` minutes (`Settings.work`) the estimate takes, rounded up.
    func plannedPomodoros(work: Int) -> Int { (estimate + max(1, work) - 1) / max(1, work) }
    /// Unused: blocks are one pomodoro of `Settings.work`. Kept so older backups still decode.
    var segment = 30
    var priority = 2
    var isOptional: Bool?
    /// Set by the assistant when the user says it is new to them. Otherwise `ParcelData.isUnfamiliar` decides.
    var unfamiliar: Bool?
    var energy = Energy.medium
    var kind = TaskKind.other
    var earliest: Date?
    var due: Date?
    var dependencies: Set<UUID> = []
    /// Old 项目 node. Projects are now first-level tasks (`parentTaskID`); `ParcelData.decode` moves these over.
    var projectID: UUID?
    var notes = ""
    /// Missing from older backups; nil when there are none.
    var tags: Set<TaskTag>?
    /// 给下一次的自己: where to pick up next time, written during a rest. Kept on first-level tasks.
    var nextStep: String?
    var nextStepAt: Date?
    /// Place among its siblings (steps of a project, or first-level tasks of a 大类), set by dragging; nil until then.
    var order: Int?
    /// 这次真的要去: scheduled even though its 大类 isn't (`CategoryInfo.planned`).
    var pinned: Bool?
    /// When a 打卡 or 记次数 task was done, oldest first.
    var checks: [Date]?
    /// Set on first-level tasks with a deadline, which is this occurrence's day.
    var repeats: Repeat?
    /// Focus before this was for an occurrence that was missed or skipped, and doesn't count for this one.
    var countFrom: Date?
    /// 行程单: this task is a day out with stops (see `Trip`), never timed or scheduled as work.
    var trip: Trip?

    /// A fresh task like this one, for the next occurrence.
    func copy(id: UUID, now: Date) -> WorkTask {
        var new = self
        new.id = id
        (new.createdAt, new.updatedAt) = (now, now)
        new.status = .pending
        (new.completedAt, new.nextStep, new.nextStepAt, new.checks, new.repeats, new.countFrom) = (nil, nil, nil, nil, nil, nil)
        return new
    }

    static let nextStepLimit = 300

    /// 23:59 of the day, the deadline a new task starts out with.
    static func endOfDay(_ now: Date = .now, calendar: Calendar = .current) -> Date {
        calendar.date(bySettingHour: 23, minute: 59, second: 0, of: now) ?? now
    }

    func has(_ tag: TaskTag) -> Bool { tags?.contains(tag) ?? false }

    /// Adds or removes a tag. A place replaces the other place.
    mutating func setTag(_ tag: TaskTag, _ on: Bool) {
        var set = tags ?? []
        if on {
            if tag.isPlace { set.subtract(TaskTag.places) }
            set.insert(tag)
        } else {
            set.remove(tag)
        }
        tags = set.isEmpty ? nil : set
    }

    /// Tags in display order.
    var sortedTags: [TaskTag] { TaskTag.allCases.filter(has) }
}

struct BranchNode: ParcelRecord {
    var createdAt = Date()
    var updatedAt = Date()
    var deletedAt: Date?
    var source = RecordSource.user
    private(set) var id = UUID()
    var title = ""
    var parentID: UUID?
    var taskID: UUID?
    var x = 100.0
    var y = 70.0
    var collapsed = false
}

struct FixedEvent: ParcelRecord {
    var createdAt = Date()
    var updatedAt = Date()
    var deletedAt: Date?
    var source = RecordSource.user
    private(set) var id = UUID()
    var title = ""
    var start = Date()
    var end = Date().addingTimeInterval(3600)
    /// Minutes before the start to send a reminder. Nil (older events) means `defaultReminders`; [] means none.
    var reminders: [Int]?
    /// Ring an alarm at the start (AlarmKit on iOS 26 and later, a notification before that).
    var alarm: Bool?
    var location: String?
    var notes: String?

    static let defaultReminders = [15, 5]
    /// What the editor offers, in minutes before the start.
    static let reminderChoices = [0, 5, 10, 15, 30, 60, 120, 1440]
    var activeReminders: [Int] { Array(Set(reminders ?? Self.defaultReminders)).filter { $0 >= 0 }.sorted(by: >) }

    static func reminderLabel(_ minutes: Int) -> String {
        switch minutes {
        case 0: "开始时"
        case 1440: "提前 1 天"
        case let m where m >= 60 && m % 60 == 0: "提前 \(m / 60) 小时"
        default: "提前 \(minutes) 分钟"
        }
    }
}

/// Notifications and alarms for fixed events, for the next `horizon`. iOS keeps at most 64 pending
/// notifications and meals and bedtime use some, so the soonest `limit` reminders are kept.
enum EventAlerts {
    struct Reminder: Equatable {
        var id: String
        var eventID: UUID
        var fire: Date
        var title: String
        var body: String
    }

    static func reminders(_ data: ParcelData, now: Date, horizon: TimeInterval = 7 * 86400, limit: Int = 40) -> [Reminder] {
        data.allEvents.flatMap { event -> [Reminder] in
            event.activeReminders.compactMap { minutes in
                let fire = event.start.addingTimeInterval(Double(-minutes * 60))
                guard fire > now, fire <= now.addingTimeInterval(horizon) else { return nil }
                // The alarm already rings at the start.
                if minutes == 0 && event.alarm == true { return nil }
                var body = minutes == 0 ? "现在开始" : "\(minutes >= 60 && minutes % 60 == 0 ? "\(minutes / 60) 小时" : "\(minutes) 分钟")后开始"
                if minutes == 1440 { body = "明天这个时候开始" }
                if let place = event.location?.trimmingCharacters(in: .whitespacesAndNewlines), !place.isEmpty { body += " · " + place }
                return Reminder(id: "event-\(event.id)-\(minutes)", eventID: event.id, fire: fire, title: event.title, body: body)
            }
        }
        .sorted { $0.fire < $1.fire }
        .prefix(limit).map { $0 }
    }

    /// Events whose alarm rings within the horizon.
    static func alarms(_ data: ParcelData, now: Date, horizon: TimeInterval = 7 * 86400) -> [FixedEvent] {
        data.events.filter { $0.alarm == true && $0.start > now && $0.start <= now.addingTimeInterval(horizon) }
            .sorted { $0.start < $1.start }
    }
}

struct PlanBlock: Codable, Identifiable, Equatable {
    var id = UUID()
    var taskID: UUID
    var start: Date
    var end: Date
}

enum FocusMode: String, Codable, CaseIterable { case work = "专注", rest = "短休", longRest = "长休" }

struct FocusSession: Codable, Identifiable, Equatable {
    var id = UUID()
    var taskID: UUID?
    var projectID: UUID?
    var title: String
    var mode: FocusMode
    var created: Date
    var total: Int
    var elapsedBeforeRun: Double = 0
    var runningSince: Date?
    /// The 忏悔室 line shown during this session.
    var confessionID: UUID?

    var deadline: Date? { runningSince?.addingTimeInterval(Double(total) - elapsedBeforeRun) }

    /// How far down the timer's background has come, 0–1. The first two minutes are the hardest to sit through,
    /// so they move faster (a twentieth by 0:30, a tenth by 2:00) and the rest evens it out. Never behind the clock.
    static func shownProgress(elapsed: Double, total: Double) -> Double {
        guard total > 0 else { return 1 }
        let t = min(max(0, elapsed), total), even = t / total
        guard total > 120 else { return even }
        let quick = t < 30 ? t / 30 * 0.05 : t < 120 ? 0.05 + (t - 30) / 90 * 0.05 : 0.1 + (t - 120) / (total - 120) * 0.9
        return min(1, max(even, quick))
    }

    func elapsed(at now: Date) -> Double {
        min(Double(total), elapsedBeforeRun + (runningSince.map { max(0, now.timeIntervalSince($0)) } ?? 0))
    }

    mutating func pause(at now: Date) {
        elapsedBeforeRun = elapsed(at: now)
        runningSince = nil
    }
}

struct FocusRecord: ParcelRecord {
    var createdAt = Date()
    var updatedAt = Date()
    var deletedAt: Date?
    var source = RecordSource.user
    private(set) var id = UUID()
    var taskID: UUID?
    var projectID: UUID?
    var title = "自由专注"
    var date = Date()
    var seconds = 1500
    var endedAt: Date?
    var notes: String?
}

/// One daily stretch of schedulable time, in minutes since midnight.
struct TimeWindow: Codable, Equatable {
    var start: Int
    var end: Int
}

struct Settings: Codable, Equatable {
    var work = 25
    var rest = 5
    var longRest = 15
    var breakMinutes = 5
    var availableFrom = 9 * 60
    var availableUntil = 22 * 60
    var preferredEnergy = Energy.medium

    /// Daily windows. Empty means the single range availableFrom–availableUntil.
    var windows: [TimeWindow] = []
    /// Most focus per day, in pomodoros of `work` minutes. 0 means no cap.
    var dailyPomodoroCap = 6
    /// Share of the free time in a day that may be planned; the rest is buffer.
    var fillRatio = 0.6
    /// Colours the user picked, by category name. Others follow `CategoryColor.suggested`.
    var categoryColors: [String: CategoryColor] = [:]
    /// Hours when demanding tasks (high energy or output) are preferred.
    var peakFrom = 15 * 60
    var peakUntil = 19 * 60 + 30
    /// Nothing is planned after this time of day.
    var windDown = 22 * 60 + 30
    /// Today's cap is multiplied by this after focus between 01:00 and 05:00.
    var lateNightFactor = 0.7
    /// Estimates are minimums: plan this many times the estimate, unless past tasks in the
    /// same category show the real ratio.
    var estimateFactor = 1.5
    /// Factor for unfamiliar work (`WorkTask.unfamiliar`).
    var unfamiliarFactor = 2.5

    /// Meals shown in the plan every day.
    var meals = MealSlot.defaults
    /// Daily time for optional tasks (想做), in minutes since midnight.
    var wishFrom = 19 * 60 + 30
    var wishUntil = 21 * 60
    /// Optional tasks get their time only while every deadline still has this many times its
    /// remaining estimate available before it.
    var wishSafetyFactor = 3.0
    /// An unfinished optional task is deleted this many days after its deadline day ends
    /// (0: when that day ends). -1: never.
    var wishExpiryDays = 90
    /// Nightly sleep, in minutes since midnight; it may run past midnight.
    var sleepFrom = 22 * 60
    var sleepUntil = 6 * 60
    /// Bedtime is shown only while every deadline still has this many times its remaining estimate
    /// available before it.
    var sleepSafetyFactor = 1.5

    func minutes(for mode: FocusMode) -> Int {
        switch mode {
        case .work: return work
        case .rest: return rest
        case .longRest: return longRest
        }
    }

    /// Windows to schedule in, clipped to the wind-down time.
    var effectiveWindows: [TimeWindow] {
        let base = windows.isEmpty ? [TimeWindow(start: availableFrom, end: availableUntil)] : windows
        return base.compactMap { window in
            let end = min(window.end, windDown)
            return window.start < end ? TimeWindow(start: window.start, end: end) : nil
        }
    }

    func color(for category: String?) -> CategoryColor {
        guard let category else { return .mint }
        return categoryColors[category] ?? CategoryColor.suggested(for: category)
    }

    func isPeak(minute: Int) -> Bool { (peakFrom..<peakUntil).contains(minute) }

    var isValid: Bool {
        let sorted = windows.sorted { $0.start < $1.start }
        return (1...180).contains(work) && (1...180).contains(rest) && (1...180).contains(longRest) &&
            (0...120).contains(breakMinutes) && (0..<1440).contains(availableFrom) &&
            (1...1440).contains(availableUntil) && availableFrom < availableUntil &&
            windows.allSatisfy { (0..<1440).contains($0.start) && (1...1440).contains($0.end) && $0.start < $0.end } &&
            zip(sorted, sorted.dropFirst()).allSatisfy { $0.end <= $1.start } &&
            (0...40).contains(dailyPomodoroCap) && (0.1...1).contains(fillRatio) &&
            (0..<1440).contains(peakFrom) && (1...1440).contains(peakUntil) && peakFrom < peakUntil &&
            (1...1440).contains(windDown) && (0.1...1).contains(lateNightFactor) &&
            (1...4).contains(estimateFactor) && (1...5).contains(unfamiliarFactor) &&
            meals.count <= 8 && Set(meals.map(\.id)).count == meals.count &&
            meals.allSatisfy { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.name.count <= MealSlot.nameLimit &&
                (0..<1440).contains($0.start) && (5...180).contains($0.minutes) } &&
            (0..<1440).contains(wishFrom) && (1...1440).contains(wishUntil) && wishFrom < wishUntil &&
            (1...6).contains(wishSafetyFactor) && (-1...90).contains(wishExpiryDays) &&
            (0..<1440).contains(sleepFrom) && (0..<1440).contains(sleepUntil) && sleepFrom != sleepUntil &&
            (1...4).contains(sleepSafetyFactor) && categoryColors.count <= 100
    }
}

extension Settings {
    // Backups made before a field existed decode with that field's default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        work = try c.decodeIfPresent(Int.self, forKey: .work) ?? d.work
        rest = try c.decodeIfPresent(Int.self, forKey: .rest) ?? d.rest
        longRest = try c.decodeIfPresent(Int.self, forKey: .longRest) ?? d.longRest
        breakMinutes = try c.decodeIfPresent(Int.self, forKey: .breakMinutes) ?? d.breakMinutes
        availableFrom = try c.decodeIfPresent(Int.self, forKey: .availableFrom) ?? d.availableFrom
        availableUntil = try c.decodeIfPresent(Int.self, forKey: .availableUntil) ?? d.availableUntil
        preferredEnergy = try c.decodeIfPresent(Energy.self, forKey: .preferredEnergy) ?? d.preferredEnergy
        windows = try c.decodeIfPresent([TimeWindow].self, forKey: .windows) ?? d.windows
        dailyPomodoroCap = try c.decodeIfPresent(Int.self, forKey: .dailyPomodoroCap) ?? d.dailyPomodoroCap
        fillRatio = try c.decodeIfPresent(Double.self, forKey: .fillRatio) ?? d.fillRatio
        categoryColors = try c.decodeIfPresent([String: CategoryColor].self, forKey: .categoryColors) ?? d.categoryColors
        peakFrom = try c.decodeIfPresent(Int.self, forKey: .peakFrom) ?? d.peakFrom
        peakUntil = try c.decodeIfPresent(Int.self, forKey: .peakUntil) ?? d.peakUntil
        windDown = try c.decodeIfPresent(Int.self, forKey: .windDown) ?? d.windDown
        lateNightFactor = try c.decodeIfPresent(Double.self, forKey: .lateNightFactor) ?? d.lateNightFactor
        estimateFactor = try c.decodeIfPresent(Double.self, forKey: .estimateFactor) ?? d.estimateFactor
        unfamiliarFactor = try c.decodeIfPresent(Double.self, forKey: .unfamiliarFactor) ?? d.unfamiliarFactor
        meals = try c.decodeIfPresent([MealSlot].self, forKey: .meals) ?? d.meals
        wishFrom = try c.decodeIfPresent(Int.self, forKey: .wishFrom) ?? d.wishFrom
        wishUntil = try c.decodeIfPresent(Int.self, forKey: .wishUntil) ?? d.wishUntil
        wishSafetyFactor = try c.decodeIfPresent(Double.self, forKey: .wishSafetyFactor) ?? d.wishSafetyFactor
        wishExpiryDays = try c.decodeIfPresent(Int.self, forKey: .wishExpiryDays) ?? d.wishExpiryDays
        // It used to be a week by default, which was too soon.
        if wishExpiryDays == 7 { wishExpiryDays = d.wishExpiryDays }
        sleepFrom = try c.decodeIfPresent(Int.self, forKey: .sleepFrom) ?? d.sleepFrom
        sleepUntil = try c.decodeIfPresent(Int.self, forKey: .sleepUntil) ?? d.sleepUntil
        sleepSafetyFactor = try c.decodeIfPresent(Double.self, forKey: .sleepSafetyFactor) ?? d.sleepSafetyFactor
    }
}

struct ParcelData: Codable, Equatable {
    var version = 2
    var deletions: [Deletion]?
    var tasks: [WorkTask] = []
    var nodes: [BranchNode] = []
    var events: [FixedEvent] = []
    var records: [FocusRecord] = []
    var plan: [PlanBlock] = []
    var previousPlan: [PlanBlock]?
    var active: FocusSession?
    var settings = Settings()
    /// Meals marked eaten or skipped. Nil in backups made before meals existed.
    var mealLogs: [MealLog]?
    /// What to eat at a meal, one per meal and day. Kept apart from `mealLogs`: skipping keeps the plan.
    var mealPlans: [MealPlan]?
    /// 晚安 taps, one per day (see `Meals.day(of:calendar:)`).
    var nights: [NightLog]?
    /// Wake-up times, one per day.
    var wakes: [WakeLog]?
    /// 先收个尾: bedtime waits until this work is done.
    var sleepDeferral: SleepDeferral?
    /// 我的说明书: the user's own notes on what helps them, at most `manualLimit` characters.
    var manual: String?
    /// Week and month plans, this year's goals and 3–5 year goals. Nil in backups made before plans existed.
    var planItems: [PlanItem]?
    /// How the user feels today (状态条). Another day's counts as normal.
    var mood: MoodLog?
    /// 忏悔室: short lines from the user's lower and bolder moments. On this device and in backups only, never synced or sent to AI.
    var confessions: [Confession]?
    /// 临时列表. On this device and in backups only.
    var quickList: [QuickItem]?
    /// 常用列表; nil until the user changes one. Also only here and in backups.
    var quickRoutines: [QuickRoutine]?
    /// The task page's lists, and every 大类 with its settings, both in display order. On this device and in backups
    /// only. Nil until `fileCategories` first runs.
    var lists: [CategoryList]?
    var categories: [CategoryInfo]?

    static let manualLimit = 800

    func subtasks(of task: WorkTask) -> [WorkTask] {
        tasks.filter { $0.parentTaskID == task.id }
    }

    /// For the task list's tag filter: the task itself or one of its subtasks has the tag.
    func matches(_ task: WorkTask, tag: TaskTag) -> Bool {
        task.has(tag) || subtasks(of: task).contains { $0.has(tag) }
    }

    /// A step without its own category takes its parent's.
    func category(of task: WorkTask) -> String? {
        task.category ?? task.parentTaskID.flatMap { id in tasks.first { $0.id == id }?.category }
    }

    /// A subtask without its own deadline works to its parent's.
    func due(of task: WorkTask) -> Date? {
        task.due ?? task.parentTaskID.flatMap { id in tasks.first { $0.id == id }?.due }
    }

    /// Length of one block: a pomodoro of `settings.work` minutes. A chore is done in one go.
    func segment(for task: WorkTask) -> Int {
        task.kind == .chore ? max(1, min(180, remaining(task))) : settings.work
    }

    /// Waiting on a prerequisite that still has work left.
    func isBlocked(_ task: WorkTask) -> Bool {
        task.dependencies.contains { id in tasks.first { $0.id == id }.map { remaining($0) > 0 } ?? true }
    }

    /// Done, or a parent whose subtasks are all done.
    func isDone(_ task: WorkTask) -> Bool {
        let steps = subtasks(of: task)
        return task.status == .done || (!steps.isEmpty && steps.allSatisfy { $0.status == .done })
    }

    /// When a task was finished: for a parent, when its last subtask was.
    func doneAt(_ task: WorkTask) -> Date? {
        guard isDone(task) else { return nil }
        let times = ([task] + subtasks(of: task)).compactMap(\.completedAt)
        return task.status == .done ? task.completedAt ?? times.max() : times.max()
    }

    /// Marks a task done or not done; a parent takes its subtasks with it. Done work leaves the plan.
    mutating func setDone(_ id: UUID, _ done: Bool, at now: Date = .now) {
        let ids = Set([id] + tasks.filter { $0.parentTaskID == id }.map(\.id))
        for index in tasks.indices where ids.contains(tasks[index].id) {
            if done {
                if tasks[index].status != .done { tasks[index].completedAt = now }
                tasks[index].status = .done
            } else {
                tasks[index].status = .pending
                tasks[index].completedAt = nil
            }
        }
        // Finished work leaves the plan.
        if done { plan.removeAll { ids.contains($0.taskID) && $0.end > now } }
        // Un-finishing a subtask reopens its parent.
        if !done, let parent = tasks.first(where: { $0.id == id })?.parentTaskID,
           let index = tasks.firstIndex(where: { $0.id == parent }) {
            tasks[index].status = .pending
            tasks[index].completedAt = nil
        }
        settleStops(of: id, done: done, at: now)
    }

    /// Pomodoros planned for a task; a parent's are its subtasks' together.
    func plannedPomodoros(for task: WorkTask) -> Int {
        let steps = subtasks(of: task)
        let work = settings.work
        return steps.isEmpty ? task.plannedPomodoros(work: work) : steps.reduce(0) { $0 + $1.plannedPomodoros(work: work) }
    }

    /// Share of a task done, 0–1: pomodoros worked over pomodoros planned. A finished task or
    /// step counts in full, so a parent moves forward with each step ticked off.
    func progress(of task: WorkTask) -> Double {
        let steps = subtasks(of: task)
        if isDone(task) { return 1 }
        let planned = Double(plannedPomodoros(for: task) * settings.work * 60)
        guard !steps.isEmpty else { return min(1, Double(workedSeconds(for: task)) / planned) }
        let done = steps.reduce(0.0) { sum, step in
            let full = Double(step.plannedPomodoros(work: settings.work) * settings.work * 60)
            return sum + (step.status == .done ? full : min(full, Double(workedSeconds(for: step))))
        }
        return min(1, done / planned)
    }

    /// Subtasks in the order set by dragging, else as added, but each after the siblings it depends on.
    func steps(of task: WorkTask) -> [WorkTask] {
        var result: [WorkTask] = []
        var left = subtasks(of: task).enumerated().sorted {
            ($0.element.order ?? .max, $0.offset) < ($1.element.order ?? .max, $1.offset)
        }.map(\.element)
        while !left.isEmpty {
            let open = Set(left.map(\.id))
            let index = left.firstIndex { $0.dependencies.isDisjoint(with: open) } ?? 0
            result.append(left.remove(at: index))
        }
        return result
    }

    /// Drags steps to a new place (offsets as in SwiftUI's `onMove`). A step can't go before one it depends on:
    /// returns false when that kept the steps from ending up as asked.
    @discardableResult
    mutating func moveSteps(of task: WorkTask, from source: IndexSet, to destination: Int) -> Bool {
        let ids = steps(of: task).map(\.id)
        guard source.allSatisfy(ids.indices.contains), (0...ids.count).contains(destination) else { return false }
        let moving = source.map { ids[$0] }
        let wanted = ids[..<destination].filter { !moving.contains($0) } + moving + ids[destination...].filter { !moving.contains($0) }
        for index in tasks.indices {
            if let place = wanted.firstIndex(of: tasks[index].id) { tasks[index].order = place }
        }
        return steps(of: task).map(\.id) == wanted
    }

    /// A step's 大类 is always its project's. Nil when the project is gone or has none.
    func lockedCategory(project id: UUID?) -> String? {
        id.flatMap { id in tasks.first { $0.id == id }?.category }
    }

    /// A planned block whose time has gone by without any focus on its task in it.
    func isMissed(_ block: PlanBlock, now: Date) -> Bool {
        block.end <= now && !records.contains { record in
            record.taskID == block.taskID && record.date < block.end &&
                (record.endedAt ?? record.date.addingTimeInterval(Double(record.seconds))) > block.start
        }
    }

    /// The subtask to work on when a parent is started: the one planned soonest from now,
    /// else the first one that can be done, in step order.
    func currentStep(of task: WorkTask, now: Date = .now) -> WorkTask? {
        let ready = steps(of: task).filter { remaining($0) > 0 && !isBlocked($0) && ($0.earliest ?? now) <= now }
        let ids = Set(ready.map(\.id))
        if let block = plan.filter({ ids.contains($0.taskID) && $0.end > now }).min(by: { $0.start < $1.start }) {
            return ready.first { $0.id == block.taskID }
        }
        return ready.first
    }

    /// Minutes still planned for a task: the estimate with its buffer, minus work done.
    func remaining(_ task: WorkTask) -> Int {
        if task.status == .done { return 0 }
        return max(0, plannedMinutes(task) - workedSeconds(for: task) / 60)
    }

    /// The estimate is the least it could take; plan for what it usually takes.
    func plannedMinutes(_ task: WorkTask) -> Int {
        if task.kind == .chore { return task.estimate }
        return Int((Double(task.estimate) * estimateFactor(for: task)).rounded(.up))
    }

    func estimateFactor(for task: WorkTask) -> Double {
        if isUnfamiliar(task) { return settings.unfamiliarFactor }
        return learnedFactor(category: task.category) ?? settings.estimateFactor
    }

    /// New kind of work: the assistant marked it, or its category has a history of at least two finished
    /// tasks and none of them has a similar title (「项目一 moodboard」 is like 「项目二 moodboard」).
    /// A category without that much history gives no grounds to call anything new. Chores never are.
    func isUnfamiliar(_ task: WorkTask) -> Bool {
        if task.unfamiliar == true { return true }
        if task.kind == .chore { return false }
        let done = tasks.filter { other in
            other.id != task.id && other.status == .done && other.category == task.category && subtasks(of: other).isEmpty
        }
        guard done.count >= 2 else { return false }
        return !done.contains { Self.similar($0.title, task.title) }
    }

    /// Titles share most of their two-character pieces (Dice coefficient at least 0.5),
    /// ignoring case, spaces and punctuation.
    static func similar(_ a: String, _ b: String) -> Bool {
        func pieces(_ text: String) -> Set<String> {
            let chars = Array(text.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains).map(Character.init))
            guard chars.count > 1 else { return Set(chars.map(String.init)) }
            return Set((0..<chars.count - 1).map { String(chars[$0...$0 + 1]) })
        }
        let x = pieces(a), y = pieces(b)
        guard !x.isEmpty, !y.isEmpty else { return false }
        return Double(2 * x.intersection(y).count) / Double(x.count + y.count) >= 0.5
    }

    /// The note left for the next session on this task's project, if any.
    func nextStep(for taskID: UUID?) -> (text: String, at: Date?)? { nextStep(project: projectID(of: taskID)) }

    func nextStep(project id: UUID?) -> (text: String, at: Date?)? {
        guard let project = tasks.first(where: { $0.id == id }),
              let text = project.nextStep else { return nil }
        return (text, project.nextStepAt)
    }

    /// Saves (or, when empty, clears) the note for the next session on a first-level task.
    mutating func setNextStep(_ text: String, project id: UUID, at now: Date = .now) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        let text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(WorkTask.nextStepLimit))
        guard text != (tasks[index].nextStep ?? "") else { return }
        tasks[index].nextStep = text.isEmpty ? nil : text
        tasks[index].nextStepAt = text.isEmpty ? nil : now
    }

    /// Pomodoros per long rest.
    static let longRestEvery = 4

    /// The rest after a work session that ended at `end`: a long one after every fourth pomodoro of the day.
    /// It belongs to the session's project (taskID stays nil, so the task is free to edit). Nil once it would be over.
    func rest(after session: FocusSession, endedAt end: Date, now: Date = .now, calendar: Calendar = .current) -> FocusSession? {
        let today = records.filter { $0.seconds >= 60 && calendar.isDate($0.date, inSameDayAs: end) }.count
        let mode: FocusMode = today > 0 && today % Self.longRestEvery == 0 ? .longRest : .rest
        let total = settings.minutes(for: mode) * 60
        guard end.addingTimeInterval(Double(total)) > now else { return nil }
        return FocusSession(projectID: session.projectID ?? projectID(of: session.taskID), title: mode.rawValue,
                            mode: mode, created: end, total: total, runningSince: end)
    }

    /// The task a focus record or session counts toward: its first-level task.
    func projectID(of taskID: UUID?) -> UUID? {
        guard let task = tasks.first(where: { $0.id == taskID }) else { return nil }
        return task.parentTaskID ?? task.id
    }

    /// Median of worked ÷ estimated time over finished, familiar tasks in a category,
    /// once there are at least two of them. Kept between 1 and 3.
    func learnedFactor(category: String?) -> Double? {
        let ratios = tasks.filter { task in
            task.status == .done && task.unfamiliar != true && task.category == category && subtasks(of: task).isEmpty
        }.map { Double(workedSeconds(for: $0)) / 60 / Double($0.estimate) }.filter { $0 > 0 }.sorted()
        guard ratios.count >= 2 else { return nil }
        let mid = ratios.count / 2
        let median = ratios.count % 2 == 0 ? (ratios[mid - 1] + ratios[mid]) / 2 : ratios[mid]
        return min(3, max(1, median))
    }

    /// Deletes a task. Its subtasks become first-level tasks, or go with it when `withSubtasks`.
    mutating func removeTask(_ id: UUID, withSubtasks: Bool = false) {
        let steps = tasks.filter { $0.parentTaskID == id }.map(\.id)
        let ids = Set([id] + (withSubtasks ? steps : []))
        tasks.removeAll { ids.contains($0.id) }
        for index in tasks.indices {
            if tasks[index].parentTaskID == id { tasks[index].parentTaskID = nil }
            tasks[index].dependencies.subtract(ids)
        }
        plan.removeAll { ids.contains($0.taskID) }
        previousPlan = nil
        for node in nodes.filter({ $0.taskID.map(ids.contains) == true }) {
            for index in nodes.indices where nodes[index].parentID == node.id {
                nodes[index].parentID = node.parentID
            }
            nodes.removeAll { $0.id == node.id }
        }
    }

    /// For 导入 › 清空未开始的任务: top-level tasks that neither they nor any of their steps were started, with
    /// those steps. Started means marked in progress or done, focused on (a record or the running session),
    /// or given a 给下一次的自己 note. A project with one started step stays whole.
    func unstartedTasks() -> [UUID] {
        var touched = Set<UUID>()
        for task in tasks where task.status != .pending || task.trip != nil || task.nextStep != nil || task.checks?.isEmpty == false { touched.insert(task.id) }
        for record in records {
            if let id = record.taskID { touched.insert(id) }
            if let id = record.projectID { touched.insert(id) }
        }
        if let id = active?.taskID { touched.insert(id) }
        if let id = active?.projectID { touched.insert(id) }
        let ids = Set(tasks.map(\.id))
        // A step whose parent is gone counts on its own.
        let roots = tasks.filter { $0.parentTaskID.map { !ids.contains($0) } ?? true }
        return roots.flatMap { root -> [UUID] in
            let group = [root.id] + subtasks(of: root).map(\.id)
            return group.contains(where: touched.contains) ? [] : group
        }
    }

    /// Removes `unstartedTasks()`, and with `plans` every unchecked plan and goal. Returns how many of each went.
    @discardableResult
    mutating func clearUnstarted(plans: Bool) -> (tasks: Int, plans: Int) {
        let gone = unstartedTasks()
        for id in gone where tasks.contains(where: { $0.id == id }) { removeTask(id, withSubtasks: true) }
        var removedPlans = 0
        if plans, let items = planItems {
            removedPlans = items.filter { !$0.done }.count
            planItems = items.filter(\.done)
        }
        return (gone.count, removedPlans)
    }

    /// Unfinished optional tasks whose deadline day ended more than `settings.wishExpiryDays` days ago.
    /// Days change at 04:00 (`Meals.dayStart`). A task being timed stays.
    func expiredWishes(now: Date, calendar: Calendar = .current) -> [UUID] {
        guard settings.wishExpiryDays >= 0 else { return [] }
        return tasks.filter { task in
            guard task.isOptional == true, task.parentTaskID == nil, task.repeats == nil, !isDone(task), active?.taskID != task.id,
                  // 种草 and habits are kept until the user removes them.
                  isPlanned(task), task.pinned != true,
                  !subtasks(of: task).contains(where: { $0.id == active?.taskID }), let due = task.due,
                  let cutoff = calendar.date(byAdding: .day, value: settings.wishExpiryDays + 1,
                                             to: Meals.day(of: due, calendar: calendar))
            else { return false }
            return now >= cutoff.addingTimeInterval(Double(Meals.dayStart * 60))
        }.map(\.id)
    }

    /// Marks a meal eaten or skipped for its day; nil clears the mark.
    mutating func setMeal(_ slotID: UUID, day: Date, _ status: MealStatus?, at now: Date = .now) {
        var logs = mealLogs ?? []
        let existingID = logs.first { $0.slotID == slotID && $0.day == day }?.id
        logs.removeAll { $0.slotID == slotID && $0.day == day }
        if let status { logs.append(MealLog(id: existingID ?? UUID(), slotID: slotID, day: day, status: status, at: now)) }
        // Only the last few weeks matter.
        logs.removeAll { now.timeIntervalSince($0.day) > 60 * 86400 }
        mealLogs = logs
    }

    /// 撤销重排: back to the plan before the last reschedule. False if there is none.
    @discardableResult
    mutating func undoReschedule() -> Bool {
        guard let previous = previousPlan else { return false }
        plan = previous
        previousPlan = nil
        return true
    }

    /// Adds a task the way the task editor does: with a category (「待分类」 if it has none) and its node on
    /// the branch map.
    mutating func addTask(_ task: WorkTask) {
        var task = task
        if task.category == nil { task.category = TaskCategory.unsorted }
        tasks.append(task)
        guard !nodes.contains(where: { $0.taskID == task.id }) else { return }
        let index = nodes.count
        let parentNode = task.parentTaskID.flatMap { id in nodes.first { $0.taskID == id }?.id }
        nodes.append(BranchNode(title: task.title, parentID: parentNode, taskID: task.id,
                                x: 100 + Double(index % 3) * 170, y: 60 + Double(index / 3) * 100))
    }

    /// Plans what to eat at a meal; an empty dish removes the plan.
    mutating func setMealPlan(_ slotID: UUID, day: Date, dish: String, note: String? = nil, at now: Date = .now) {
        var plans = mealPlans ?? []
        let existingID = plans.first { $0.slotID == slotID && $0.day == day }?.id
        plans.removeAll { ($0.slotID == slotID && $0.day == day) || now.timeIntervalSince($0.day) > 60 * 86400 }
        let dish = dish.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        if !dish.isEmpty {
            plans.append(MealPlan(id: existingID ?? UUID(), slotID: slotID, day: day, dish: dish, note: note?.isEmpty == false ? note : nil))
        }
        mealPlans = plans
    }

    /// 我的说明书 as the AI gets it, only when the user allows it. The gateway takes 2000 code points;
    /// `manualLimit` counts characters, and one emoji can be several code points.
    var manualContext: String? {
        let text = (manual ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return String(String.UnicodeScalarView(text.unicodeScalars.prefix(2000)))
    }

    /// Adds a line to 我的说明书. False when it would go over the limit.
    mutating func appendToManual(_ text: String) -> Bool {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return true }
        let current = manual ?? ""
        let joined = current.isEmpty ? line : current + "\n" + line
        guard joined.count <= Self.manualLimit else { return false }
        manual = joined
        return true
    }

    func workedSeconds(for task: WorkTask) -> Int {
        let from = Dictionary(uniqueKeysWithValues: ([task] + subtasks(of: task)).map { ($0.id, $0.countFrom ?? .distantPast) })
        return records.filter { record in
            record.taskID.flatMap { from[$0] }.map { record.date >= $0 } ?? false
        }.reduce(0) { $0 + $1.seconds }
    }

    func pomodoroCount(for task: WorkTask) -> String {
        let tenths = workedSeconds(for: task) / max(1, settings.work * 6)
        let whole = tenths / 10
        let fraction = tenths % 10
        return fraction == 0 ? "\(whole)" : "\(whole).\(fraction)"
    }

    static func decode(_ data: Data, zone: TimeZone = .current) throws -> Self {
        let header = try JSONDecoder().decode(VersionHeader.self, from: data)
        guard (1...2).contains(header.version) else { throw DataError.invalid("数据版本不受支持，请更新 Parcel。") }
        var state = try ParcelCodec.decoder(zone: zone).decode(Self.self, from: header.version == 1 ? migrateV1(data) : data)
        try state.partitionDeleted()
        for index in state.tasks.indices {
            let category = state.tasks[index].category?.trimmingCharacters(in: .whitespacesAndNewlines)
            state.tasks[index].category = category.flatMap { $0.isEmpty ? nil : $0 } ?? TaskCategory.selfManagement
        }
        // Meal names longer than the limit were allowed before; shorten them rather than refuse the file.
        for index in state.settings.meals.indices where state.settings.meals[index].name.count > MealSlot.nameLimit {
            state.settings.meals[index].name = String(state.settings.meals[index].name.prefix(MealSlot.nameLimit))
        }
        if header.version == 1 {
            state.mergeProjects()
            state.version = 2
        }
        try state.validate()
        return state
    }

    /// Projects used to be branch-map nodes of their own. A project is now a first-level task:
    /// each old project node becomes a task holding the tasks that were in it as its steps.
    /// Tasks that already had steps cannot go one level deeper and simply leave the project.
    mutating func mergeProjects() {
        var converted: [UUID: UUID] = [:]
        for node in nodes where node.taskID == nil {
            let members = tasks.indices.filter { tasks[$0].projectID == node.id }
            let movable = members.filter { tasks[$0].parentTaskID == nil && subtasks(of: tasks[$0]).isEmpty }
            guard !movable.isEmpty else { continue }
            let categories = Dictionary(grouping: movable.compactMap { tasks[$0].category }, by: { $0 })
            let category = categories.keys.sorted().max { categories[$0]!.count < categories[$1]!.count }
            // Keep the conversion stable when the same v1 backup is opened on two devices.
            var bytes = node.id.uuid
            bytes.0 ^= 0x80
            var project = WorkTask(createdAt: node.createdAt, updatedAt: node.updatedAt, source: .system,
                               id: UUID(uuid: bytes), title: node.title, category: category ?? TaskCategory.unsorted)
            project.estimate = min(10100, movable.reduce(0) { $0 + tasks[$1].estimate })
            project.isOptional = movable.allSatisfy { tasks[$0].isOptional == true } ? true : nil
            if movable.allSatisfy({ tasks[$0].status == .done }) {
                project.status = .done
                project.completedAt = movable.compactMap { tasks[$0].completedAt }.max()
            }
            for index in movable { tasks[index].parentTaskID = project.id }
            tasks.append(project)
            converted[node.id] = project.id
            if let index = nodes.firstIndex(where: { $0.id == node.id }) { nodes[index].taskID = project.id }
        }
        for index in tasks.indices { tasks[index].projectID = nil }
        for project in nodes.filter({ $0.taskID == nil }) {
            for index in nodes.indices where nodes[index].parentID == project.id {
                nodes[index].parentID = project.parentID
            }
            nodes.removeAll { $0.id == project.id }
        }
        for index in records.indices {
            if let old = records[index].projectID, let id = converted[old] { records[index].projectID = id }
            else if let id = projectID(of: records[index].taskID) { records[index].projectID = id }
        }
        if var session = active {
            if let old = session.projectID, let id = converted[old] { session.projectID = id }
            else if let id = projectID(of: session.taskID) { session.projectID = id }
            active = session
        }
    }

    func encoded(zone: TimeZone = .current) throws -> Data {
        let encoder = ParcelCodec.encoder(zone: zone)
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    func validate() throws {
        try validateIdentities()
        guard version == 2 else { throw DataError.invalid("备份版本不受支持") }
        let groups = [tasks.map(\.id), nodes.map(\.id), events.map(\.id), records.map(\.id),
                      plan.map(\.id), previousPlan?.map(\.id) ?? []]
        guard groups.allSatisfy({ Set($0).count == $0.count }) else { throw DataError.invalid("存在重复编号") }
        let taskIDs = Set(tasks.map(\.id))
        let rootIDs = Set(tasks.filter { $0.parentTaskID == nil }.map(\.id))
        let groupIDs = Set(tasks.compactMap(\.parentTaskID))
        guard tasks.allSatisfy({ task in
            task.parentTaskID.map { $0 != task.id && rootIDs.contains($0) } ?? true
        }), tasks.allSatisfy({ $0.dependencies.isDisjoint(with: groupIDs) }) else {
            throw DataError.invalid("二级任务需要有效的一级任务，依赖请选择可执行的任务")
        }
        let nodeIDs = Set(nodes.map(\.id))
        let nodeByTask = nodes.compactMap(\.taskID)
        guard settings.isValid,
              tasks.allSatisfy({ task in
                  !task.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                  (1...10100).contains(task.estimate) && (1...180).contains(task.segment) &&
                  (1...3).contains(task.priority) && task.dependencies.isSubset(of: taskIDs) &&
                  (task.nextStep?.count ?? 0) <= WorkTask.nextStepLimit &&
                  (task.earliest == nil || task.due == nil || task.earliest! < task.due!)
              }),
              Set(nodeByTask).count == nodeByTask.count,
              nodes.allSatisfy({ node in
                  !node.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                  abs(node.x) <= 1_000_000 && abs(node.y) <= 1_000_000 &&
                  node.parentID.map(nodeIDs.contains) != false && node.taskID.map(taskIDs.contains) != false
              }),
              events.allSatisfy({ !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.start < $0.end }),
              records.allSatisfy({ (0...86400).contains($0.seconds) }),
              (plan + (previousPlan ?? [])).allSatisfy({ $0.start < $0.end && taskIDs.contains($0.taskID) })
        else { throw DataError.invalid("请检查时长和日期") }
        guard tripsAreValid else { throw DataError.invalid("行程单里有一站的名字或时间不对") }
        guard (manual ?? "").count <= Self.manualLimit else {
            throw DataError.invalid("我的说明书最多 \(Self.manualLimit) 字，请先精简")
        }
        let logs = mealLogs ?? []
        guard Set(logs.map(\.id)).count == logs.count,
              Set(logs.map { "\($0.slotID)|\($0.day.timeIntervalSince1970)" }).count == logs.count
        else { throw DataError.invalid("饭点记录重复") }
        let plans = mealPlans ?? []
        guard Set(plans.map { "\($0.slotID)|\($0.day.timeIntervalSince1970)" }).count == plans.count,
              plans.allSatisfy({ (1...MealPlan.dishLimit).contains($0.dish.count) && ($0.note?.count ?? 0) <= MealPlan.noteLimit })
        else { throw DataError.invalid("饮食计划重复或太长") }
        let items = planItems ?? []
        guard Set(items.map(\.id)).count == items.count,
              items.allSatisfy({ (1...PlanItem.textLimit).contains($0.text.count) })
        else { throw DataError.invalid("计划条目重复或太长") }
        let nightDays = (nights ?? []).map(\.day), wakeDays = (wakes ?? []).map(\.day)
        guard Set(nightDays).count == nightDays.count, Set(wakeDays).count == wakeDays.count else {
            throw DataError.invalid("睡眠记录重复")
        }

        if let active {
            guard (1...10800).contains(active.total), (0...Double(active.total)).contains(active.elapsedBeforeRun),
                  active.taskID.map(taskIDs.contains) != false,
                  !records.contains(where: { $0.id == active.id })
            else { throw DataError.invalid("计时状态无效") }
        }
        let dependencies = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0.dependencies) })
        let parents = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, Set([$0.parentID].compactMap { $0 })) })
        guard Self.isAcyclic(dependencies), Self.isAcyclic(parents) else {
            throw DataError.invalid("任务依赖或 Branch 层级形成循环")
        }
    }

    private static func isAcyclic(_ graph: [UUID: Set<UUID>]) -> Bool {
        var remaining = graph.mapValues(\.count)
        var dependents: [UUID: [UUID]] = [:]
        for (id, edges) in graph {
            for edge in edges { dependents[edge, default: []].append(id) }
        }
        var ready = remaining.filter { $0.value == 0 }.map(\.key)
        var processed = 0
        while let id = ready.popLast() {
            processed += 1
            for dependent in dependents[id, default: []] {
                remaining[dependent, default: 0] -= 1
                if remaining[dependent] == 0 { ready.append(dependent) }
            }
        }
        return processed == graph.count
    }
}

enum DataError: LocalizedError {
    case invalid(String)
    var errorDescription: String? {
        switch self { case .invalid(let message): return message }
    }
}

/// A daily meal, at `start` minutes after midnight for `minutes` minutes.
struct MealSlot: Codable, Identifiable, Equatable {
    /// The AI gateways accept meal names up to this length.
    static let nameLimit = 20
    var id = UUID()
    var name: String
    var start: Int
    var minutes: Int

    // Fixed ids, so default settings compare equal.
    static let defaults = [
        MealSlot(id: UUID(uuidString: "00000000-0000-4000-8000-0000000000B1")!, name: "早饭", start: 8 * 60 + 30, minutes: 30),
        MealSlot(id: UUID(uuidString: "00000000-0000-4000-8000-0000000000B2")!, name: "午饭", start: 12 * 60, minutes: 60),
        MealSlot(id: UUID(uuidString: "00000000-0000-4000-8000-0000000000B3")!, name: "晚饭", start: 18 * 60, minutes: 60),
    ]
}

enum MealStatus: String, Codable { case eaten = "吃完了", skipped = "跳过" }

/// 吃什么: a dish planned for a meal, with an optional short reason (「海鲜今天要吃掉」).
struct MealPlan: ParcelRecord {
    static let dishLimit = 60
    static let noteLimit = 100
    var createdAt = Date()
    var updatedAt = Date()
    var deletedAt: Date?
    var source = RecordSource.user
    private(set) var id = UUID()
    var slotID: UUID
    var day: Date
    var dish: String
    var note: String?
}

struct MealLog: ParcelRecord {
    var createdAt = Date()
    var updatedAt = Date()
    var deletedAt: Date?
    var source = RecordSource.user
    private(set) var id = UUID()
    var slotID: UUID
    /// The day the meal belongs to (see `Meals.day(of:calendar:)`).
    var day: Date
    var status: MealStatus
    var at: Date
}

/// Meals in the plan. A meal is not timed: it is marked eaten or skipped. One not marked yet moves to
/// the present and holds that time (pushing work behind it) for up to `grace` minutes past its start;
/// after that it stops holding time but stays on the plan until marked or the day changes.
enum Meals {
    static let grace = 120
    /// Days change at 04:00, so a late lunch is still that day's lunch.
    static let dayStart = 4 * 60

    struct Item: Identifiable, Equatable {
        var slot: MealSlot
        var day: Date
        /// Where it sits now: its own time, or moved to the present while it waits.
        var start: Date
        var end: Date
        /// Its own time.
        var scheduled: Date
        var status: MealStatus?
        var plan: MealPlan?
        var id: String { "\(slot.id)|\(day.timeIntervalSince1970)" }

        /// Waiting past its own time.
        func isLate(at now: Date) -> Bool { status == nil && now > scheduled }
        /// Still holds time in the plan.
        func holdsTime(at now: Date) -> Bool {
            status == nil && end > now && now < scheduled.addingTimeInterval(Double(Meals.grace * 60))
        }
    }

    /// The start of the day a moment belongs to, counting days from 04:00 as midnight.
    static func day(of date: Date, calendar: Calendar) -> Date {
        let midnight = calendar.startOfDay(for: date)
        return calendar.component(.hour, from: date) < dayStart / 60
            ? calendar.date(byAdding: .day, value: -1, to: midnight) ?? midnight : midnight
    }

    /// Every meal of the day that starts at `day` (a calendar midnight). A meal set before 04:00 is that night's.
    static func items(_ data: ParcelData, day: Date, now: Date, calendar: Calendar) -> [Item] {
        data.settings.meals.compactMap { slot in
            let offset = slot.start < dayStart ? 1440 + slot.start : slot.start
            guard let scheduled = calendar.date(byAdding: .minute, value: offset, to: day) else { return nil }
            let status = data.mealLogs?.first { $0.slotID == slot.id && $0.day == day }?.status
            let length = Double(slot.minutes * 60)
            var start = scheduled
            if status == nil && now > scheduled && now < scheduled.addingTimeInterval(Double(grace * 60)) { start = now }
            let plan = data.mealPlans?.first { $0.slotID == slot.id && $0.day == day }
            return Item(slot: slot, day: day, start: start, end: start.addingTimeInterval(length),
                        scheduled: scheduled, status: status, plan: plan)
        }.sorted { $0.scheduled < $1.scheduled }
    }

    /// Meals of the days touching `from`..<`to`.
    static func items(_ data: ParcelData, from: Date, to: Date, now: Date, calendar: Calendar) -> [Item] {
        var result: [Item] = []
        var day = Meals.day(of: from, calendar: calendar)
        while day < to {
            result += items(data, day: day, now: now, calendar: calendar).filter { $0.end > from && $0.start < to }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return result
    }

    /// Time that meals hold in the plan between `from` and `to`.
    static func busy(_ data: ParcelData, from: Date, to: Date, now: Date, calendar: Calendar) -> [DateInterval] {
        items(data, from: from, to: to, now: now, calendar: calendar)
            .filter { $0.holdsTime(at: now) }
            .map { DateInterval(start: $0.start, end: $0.end) }
    }
}

struct NightLog: ParcelRecord {
    var createdAt = Date()
    var updatedAt = Date()
    var deletedAt: Date?
    var source = RecordSource.user
    private(set) var id = UUID()
    var day: Date
    var bedtime: Date
}

struct WakeLog: ParcelRecord {
    var createdAt = Date()
    var updatedAt = Date()
    var deletedAt: Date?
    var source = RecordSource.user
    private(set) var id = UUID()
    var day: Date
    var at: Date
}

/// 状态条: five levels, set on Today, that shape only today's plan.
/// -2 非常不想做, -1 有点累, 0 正常, 1 想做事, 2 把挑战给我.
struct MoodLog: Codable, Equatable {
    var day: Date
    var level: Int

    static let range = -2...2
    static let labels = [-2: "非常不想做", -1: "有点累", 0: "正常", 1: "想做事", 2: "把挑战给我"]

    /// Today's focus budget is multiplied by this.
    static func budgetFactor(_ level: Int) -> Double {
        [-2: 0.5, -1: 0.75, 0: 1, 1: 1.15, 2: 1.3][level] ?? 1
    }
}

extension ParcelData {
    /// Today's level, 0 when it was set on another day or never.
    func mood(now: Date = .now, calendar: Calendar = .current) -> Int {
        guard let mood, mood.day == calendar.startOfDay(for: now) else { return 0 }
        return mood.level
    }

    mutating func setMood(_ level: Int, now: Date = .now, calendar: Calendar = .current) {
        mood = MoodLog(day: calendar.startOfDay(for: now), level: min(max(level, MoodLog.range.lowerBound), MoodLog.range.upperBound))
    }

    /// After a pomodoro the level moves one step towards normal: done is done, however it started.
    mutating func easeMood(now: Date = .now, calendar: Calendar = .current) {
        let level = mood(now: now, calendar: calendar)
        guard level != 0 else { return }
        setMood(level - level.signum(), now: now, calendar: calendar)
    }
}

/// What a line or a task is roughly about, from plain keywords on the device. Empty when nothing matches.
enum Topic: CaseIterable {
    case pursuit, social, health, home

    private var words: [String] {
        switch self {
        case .pursuit: ["学习", "想学", "学会", "学业", "科研", "课程", "上课", "作业", "复习", "考试", "论文", "读书", "看书", "背单词", "英语",
                        "设计", "画画", "作品", "写作", "编程", "代码", "软件", "开发", "工作", "实习", "求职", "职业", "简历", "面试", "上班"]
        case .social: ["社交", "朋友", "聚会", "聚餐", "约会", "约饭", "聊天", "见面", "派对", "打电话", "恋爱"]
        case .health: ["运动", "健身", "跑步", "减肥", "瑜伽", "锻炼", "游泳", "看病", "医院"]
        case .home: ["家务", "打扫", "洗衣", "洗碗", "收拾", "做饭", "买菜", "倒垃圾"]
        }
    }

    static func of(_ text: String) -> Set<Topic> {
        Set(allCases.filter { topic in topic.words.contains { text.contains($0) } })
    }
}

/// One line in 忏悔室, written by the user and shown back to them during a later pomodoro.
struct Confession: Codable, Identifiable, Equatable {
    static let limit = 30
    var id = UUID()
    var text: String
    var at = Date()
    /// Pomodoros finished while it was on screen.
    var finished = 0
    var lastShown: Date?
    /// Kept in 忏悔室 but never shown on the timer.
    var hidden: Bool?

    /// Newer lines come up more often (three times as likely when fresh, fading over weeks), and ones that saw
    /// pomodoros through a little more (at most half again). Every line keeps a chance.
    func weight(now: Date) -> Double {
        let days = max(0, now.timeIntervalSince(at) / 86400)
        return (1 + 2 * pow(0.5, days / 14)) * (1 + 0.1 * Double(min(max(0, finished), 5)))
    }

    /// 「12月3日的夜晚，你曾经说过：」, with the year when it was another year.
    func intro(now: Date = .now, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour], from: at)
        let part = switch c.hour ?? 12 {
        case 5..<11: "早上"
        case 11..<14: "中午"
        case 14..<18: "下午"
        case 18...23: "夜晚"
        default: "深夜"
        }
        let year = c.year == calendar.component(.year, from: now) ? "" : "\(c.year ?? 0)年"
        return "\(year)\(c.month ?? 0)月\(c.day ?? 0)日的\(part)，你曾经说过："
    }
}

extension ParcelData {
    /// False when there is nothing to keep or it is over the limit.
    @discardableResult
    mutating func confess(_ text: String, at now: Date = .now) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= Confession.limit else { return false }
        confessions = (confessions ?? []) + [Confession(text: text, at: now)]
        return true
    }

    /// What a task is about: its title, its project's and its category.
    func topics(of taskID: UUID?) -> Set<Topic> {
        guard let task = tasks.first(where: { $0.id == taskID }) else { return [] }
        let project = task.parentTaskID.flatMap { id in tasks.first { $0.id == id }?.title }
        return Topic.of([task.title, project, category(of: task)].compactMap { $0 }.joined(separator: " "))
    }

    /// Draws the line for a new pomodoro and notes that it was shown. The last few shown sit out, so it always changes.
    /// A line about something else than the task (「想学设计」 while seeing friends) isn't drawn; when either
    /// isn't clearly about anything, it may be.
    mutating func drawConfession(for taskID: UUID? = nil, now: Date = .now, using random: inout some RandomNumberGenerator) -> UUID? {
        let about = topics(of: taskID)
        let shown = (confessions ?? []).filter { line in
            guard line.hidden != true else { return false }
            let topics = Topic.of(line.text)
            return about.isEmpty || topics.isEmpty || !about.isDisjoint(with: topics)
        }
        let resting = Set(shown.filter { $0.lastShown != nil }.sorted { $0.lastShown! > $1.lastShown! }
            .prefix(max(0, min(3, shown.count - 1))).map(\.id))
        let pool = shown.filter { !resting.contains($0.id) }
        guard !pool.isEmpty else { return nil }
        var mark = Double.random(in: 0..<pool.reduce(0) { $0 + $1.weight(now: now) }, using: &random)
        let pick = pool.first { mark -= $0.weight(now: now); return mark < 0 } ?? pool[pool.count - 1]
        if let index = confessions?.firstIndex(where: { $0.id == pick.id }) { confessions?[index].lastShown = now }
        return pick.id
    }

    /// Same hour and same history, same draw: the line on the Today card is the one the next pomodoro shows.
    mutating func drawConfession(for taskID: UUID? = nil, now: Date = .now) -> UUID? {
        let last = (confessions ?? []).compactMap(\.lastShown).max()?.timeIntervalSince1970 ?? 0
        var random = SeededRandom(state: UInt64(max(0, now.timeIntervalSince1970 / 3600)) &* 1_000_003 &+ UInt64(max(0, last)))
        return drawConfession(for: taskID, now: now, using: &random)
    }

    /// The line the next pomodoro would show, without noting it as shown.
    func nextConfession(for taskID: UUID? = nil, now: Date = .now) -> Confession? {
        var copy = self
        return confession(copy.drawConfession(for: taskID, now: now))
    }

    mutating func creditConfession(_ id: UUID?) {
        guard let index = confessions?.firstIndex(where: { $0.id == id }) else { return }
        confessions?[index].finished += 1
    }

    func confession(_ id: UUID?) -> Confession? {
        confessions?.first { $0.id == id && $0.hidden != true }
    }
}

/// SplitMix64.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

struct SleepDeferral: Codable, Equatable {
    var day: Date
    var until: Date
}

/// Bedtime. Like a meal it isn't timed: from `sleepFrom` it takes the Today card until 晚安 is tapped,
/// unless deadlines are too tight (`Settings.sleepSafetyFactor`). 先收个尾 lets the next piece of work go
/// first, then bedtime comes back. The first open of each day asks for the wake-up time.
enum Sleep {
    /// A night without a recorded wake-up counts as this long.
    static let defaultHours = 8

    /// The night that belongs to `day` (a calendar midnight); one set before 04:00 starts after midnight.
    static func slot(_ settings: Settings, day: Date, calendar: Calendar) -> DateInterval? {
        let offset = settings.sleepFrom < Meals.dayStart ? 1440 + settings.sleepFrom : settings.sleepFrom
        let length = (settings.sleepUntil - settings.sleepFrom + 1440) % 1440
        guard let start = calendar.date(byAdding: .minute, value: offset, to: day) else { return nil }
        return DateInterval(start: start, duration: Double(length * 60))
    }

    /// Whether the Today card should show bedtime now.
    static func isDue(_ data: ParcelData, now: Date, calendar: Calendar) -> Bool {
        let day = Meals.day(of: now, calendar: calendar)
        guard let slot = slot(data.settings, day: day, calendar: calendar), slot.start <= now,
              !(data.nights ?? []).contains(where: { $0.day == day }) else { return false }
        if let deferral = data.sleepDeferral, deferral.day == day, now < deferral.until { return false }
        return Scheduler.deadlinesFit(data, factor: data.settings.sleepSafetyFactor, now: now, calendar: calendar)
    }

    /// Tonight's 晚安, if it was tapped: the Today card says goodnight until the day changes at 04:00.
    static func tonight(_ data: ParcelData, now: Date, calendar: Calendar) -> NightLog? {
        let day = Meals.day(of: now, calendar: calendar)
        return data.nights?.first { $0.day == day }
    }

    /// The next 5-minute mark, or `date` itself if it is on one.
    static func roundedUp(_ date: Date, calendar: Calendar) -> Date {
        let parts = calendar.dateComponents([.minute, .second, .nanosecond], from: date)
        let past = Double((parts.minute ?? 0) % 5 * 60 + (parts.second ?? 0)) + Double(parts.nanosecond ?? 0) / 1e9
        guard past > 0 else { return date }
        return date.addingTimeInterval(300 - past)
    }

    /// Whether today's wake-up time still has to be asked.
    static func needsWake(_ data: ParcelData, now: Date, calendar: Calendar) -> Bool {
        let day = Meals.day(of: now, calendar: calendar)
        return !(data.wakes ?? []).contains { $0.day == day }
    }

    /// How a night shows on the calendar.
    struct Entry: Identifiable, Equatable {
        var day: Date
        var start: Date
        var end: Date
        /// 晚安 was tapped: these are real times (the end is the wake-up time, or `defaultHours` later).
        var recorded: Bool
        var id: String { "sleep|\(day.timeIntervalSince1970)" }
    }

    /// Recorded nights, and planned ones from today on.
    static func entries(_ data: ParcelData, from: Date, to: Date, now: Date, calendar: Calendar) -> [Entry] {
        let today = Meals.day(of: now, calendar: calendar)
        var result: [Entry] = []
        var day = calendar.date(byAdding: .day, value: -1, to: Meals.day(of: from, calendar: calendar)) ?? from
        while day < to {
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            if let night = data.nights?.first(where: { $0.day == day }) {
                let longest = night.bedtime.addingTimeInterval(16 * 3600)
                let wake = data.wakes?.first { $0.day == next && $0.at > night.bedtime && $0.at < longest }?.at
                result.append(Entry(day: day, start: night.bedtime,
                                    end: wake ?? night.bedtime.addingTimeInterval(Double(defaultHours * 3600)), recorded: true))
            } else if day >= today, let slot = slot(data.settings, day: day, calendar: calendar) {
                result.append(Entry(day: day, start: slot.start, end: slot.end, recorded: false))
            }
            day = next
        }
        return result.filter { $0.end > from && $0.start < to }
    }
}

extension ParcelData {
    /// 晚安: records bedtime for the day, rounded up to the next 5 minutes (01:32 → 01:35).
    mutating func sayGoodnight(at now: Date, calendar: Calendar = .current) {
        let day = Meals.day(of: now, calendar: calendar)
        var logs = nights ?? []
        let existingID = logs.first { $0.day == day }?.id
        logs.removeAll { $0.day == day || now.timeIntervalSince($0.day) > 400 * 86400 }
        logs.append(NightLog(id: existingID ?? UUID(), day: day, bedtime: Sleep.roundedUp(now, calendar: calendar)))
        nights = logs
        sleepDeferral = nil
    }

    /// 点错了: takes back tonight's 晚安.
    mutating func undoGoodnight(at now: Date, calendar: Calendar = .current) {
        let day = Meals.day(of: now, calendar: calendar)
        nights?.removeAll { $0.day == day }
    }

    /// 先收个尾: the next piece of work comes first (pulled forward to now if it is later), and bedtime
    /// comes back when it ends. With nothing planned, bedtime comes back after one pomodoro.
    mutating func deferSleep(at now: Date, calendar: Calendar = .current) {
        let day = Meals.day(of: now, calendar: calendar)
        var until = now.addingTimeInterval(Double(settings.work * 60))
        let open = plan.indices.filter { index in
            plan[index].end > now && tasks.first { $0.id == plan[index].taskID }.map { remaining($0) > 0 } == true
        }.sorted { plan[$0].start < plan[$1].start }
        if let index = open.first {
            if plan[index].start > now {
                let length = plan[index].end.timeIntervalSince(plan[index].start)
                plan[index].start = now
                plan[index].end = now.addingTimeInterval(length)
                previousPlan = nil
            }
            until = plan[index].end
        }
        sleepDeferral = SleepDeferral(day: day, until: until)
    }

    /// The wake-up time asked on the first open of a day.
    mutating func recordWake(_ at: Date, day: Date) {
        var logs = wakes ?? []
        let existingID = logs.first { $0.day == day }?.id
        logs.removeAll { $0.day == day || at.timeIntervalSince($0.day) > 400 * 86400 }
        logs.append(WakeLog(id: existingID ?? UUID(), day: day, at: at))
        wakes = logs
    }
}

/// How far a plan item looks ahead. Week and month items belong to one week or month; a year goal to one
/// year; a 3–5 year goal to no period at all.
enum PlanScope: String, Codable, CaseIterable, Identifiable {
    case week, month, year, longTerm
    var id: Self { self }

    var label: String {
        switch self {
        case .week: "周计划"
        case .month: "月计划"
        case .year: "年度目标"
        case .longTerm: "三到五年"
        }
    }

    /// Most items one week, month or year can hold. Plans are a few lines each, not a task list.
    var limit: Int {
        switch self {
        case .week, .month: 10
        case .year, .longTerm: 5
        }
    }

    var component: Calendar.Component? {
        switch self {
        case .week: .weekOfYear
        case .month: .month
        case .year: .year
        case .longTerm: nil
        }
    }
}

/// One line of a plan or goal, written by the user (or, later, added by the assistant after confirmation).
struct PlanItem: ParcelRecord {
    var createdAt = Date()
    var updatedAt = Date()
    var deletedAt: Date?
    var source = RecordSource.user
    private(set) var id = UUID()
    var scope: PlanScope
    /// Any moment in the item's week, month or year (stored as its start). Nil for a 3–5 year goal.
    var period: Date?
    var text: String
    var done = false
    var created = Date()

    static let textLimit = 60
}

/// Plans and goals in a compact form for the assistant: what the user is working toward, longest first.
/// Finished items are left out. See docs/DEVLOG.md for how the assistant should use it.
struct GoalContext: Codable, Equatable {
    var longTerm: [String] = []
    var year: [String] = []
    var month: [String] = []
    var week: [String] = []
    var isEmpty: Bool { longTerm.isEmpty && year.isEmpty && month.isEmpty && week.isEmpty }
}

extension ParcelData {
    /// The start of the week, month or year `date` falls in; nil for 3–5 year goals.
    static func period(_ scope: PlanScope, of date: Date, calendar: Calendar = .current) -> Date? {
        scope.component.flatMap { calendar.dateInterval(of: $0, for: date)?.start }
    }

    /// Items of one scope in the period around `date`, oldest first. Matched by period, not by the
    /// stored moment, so a change of time zone does not hide them.
    func planItems(_ scope: PlanScope, at date: Date, calendar: Calendar = .current) -> [PlanItem] {
        (planItems ?? []).filter { item in
            guard item.scope == scope else { return false }
            guard let component = scope.component else { return true }
            return item.period.map { calendar.isDate($0, equalTo: date, toGranularity: component) } ?? false
        }
        .sorted { $0.created < $1.created }
    }

    /// Adds one line. Returns false when it is empty or the period is full; long text is cut to the limit.
    @discardableResult
    mutating func addPlanItem(_ text: String, scope: PlanScope, at date: Date, now: Date = .now,
                              calendar: Calendar = .current) -> Bool {
        let line = Self.planLine(text)
        guard !line.isEmpty, planItems(scope, at: date, calendar: calendar).count < scope.limit else { return false }
        var items = planItems ?? []
        items.append(PlanItem(scope: scope, period: Self.period(scope, of: date, calendar: calendar), text: line, created: now))
        planItems = items
        return true
    }

    /// Rewrites a line; an empty text removes it.
    mutating func editPlanItem(_ id: UUID, text: String) {
        let line = Self.planLine(text)
        guard let index = planItems?.firstIndex(where: { $0.id == id }) else { return }
        if line.isEmpty { planItems?.remove(at: index) } else { planItems?[index].text = line }
    }

    mutating func togglePlanItem(_ id: UUID) {
        guard let index = planItems?.firstIndex(where: { $0.id == id }) else { return }
        planItems?[index].done.toggle()
    }

    mutating func removePlanItem(_ id: UUID) {
        planItems?.removeAll { $0.id == id }
    }

    /// One line: line breaks become spaces, surrounding space is dropped, the rest is cut to the limit.
    static func planLine(_ text: String) -> String {
        String(text.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces).prefix(PlanItem.textLimit))
    }

    /// What the user is working toward right now, for the assistant's replies and suggestions.
    func goalContext(now: Date = .now, calendar: Calendar = .current) -> GoalContext {
        func open(_ scope: PlanScope) -> [String] {
            planItems(scope, at: now, calendar: calendar).filter { !$0.done }.prefix(scope.limit).map {
                String($0.text.unicodeScalars.prefix(PlanItem.textLimit))
            }
        }
        return GoalContext(longTerm: open(.longTerm), year: open(.year), month: open(.month), week: open(.week))
    }
}

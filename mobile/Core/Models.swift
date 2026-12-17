import Foundation

enum TaskStatus: String, Codable, CaseIterable { case pending = "未开始", active = "进行中", done = "已完成" }
enum Energy: String, Codable, CaseIterable { case low = "低", medium = "中", high = "高" }
/// `chore`: errands and housework. Planned at face value and not counted as focus.
enum TaskKind: String, Codable, CaseIterable { case input = "输入", output = "输出", other = "其他", chore = "生活" }

enum TaskCategory {
    static let coursework = "课内作业和复习"
    static let software = "软件和基础知识学习"
    static let work = "作业和实习"
    static let selfManagement = "时间和自我管理"
    static let defaults = [coursework, software, work, selfManagement]
}

struct WorkTask: Codable, Identifiable, Equatable {
    var id = UUID()
    var title = ""
    var category: String?
    var parentTaskID: UUID?

    var displayTitle: String { category.map { "[\($0)]\(title)" } ?? title }

    var status = TaskStatus.pending
    var completedAt: Date?
    var estimate = 125
    var plannedPomodoros: Int { (estimate + 24) / 25 }
    /// Unused: blocks are one pomodoro of `Settings.work`. Kept so older backups still decode.
    var segment = 30
    var priority = 2
    var isOptional: Bool?
    /// Never done this kind of work before: plan with `Settings.unfamiliarFactor` instead of the usual factor.
    var unfamiliar: Bool?
    var energy = Energy.medium
    var kind = TaskKind.other
    var earliest: Date?
    var due: Date?
    var dependencies: Set<UUID> = []
    var projectID: UUID?
    var notes = ""
}

struct BranchNode: Codable, Identifiable, Equatable {
    var id = UUID()
    var title = ""
    var parentID: UUID?
    var taskID: UUID?
    var x = 100.0
    var y = 70.0
    var collapsed = false
}

struct FixedEvent: Codable, Identifiable, Equatable {
    var id = UUID()
    var title = ""
    var start = Date()
    var end = Date().addingTimeInterval(3600)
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

    var deadline: Date? { runningSince?.addingTimeInterval(Double(total) - elapsedBeforeRun) }

    func elapsed(at now: Date) -> Double {
        min(Double(total), elapsedBeforeRun + (runningSince.map { max(0, now.timeIntervalSince($0)) } ?? 0))
    }

    mutating func pause(at now: Date) {
        elapsedBeforeRun = elapsed(at: now)
        runningSince = nil
    }
}

struct FocusRecord: Codable, Identifiable, Equatable {
    var id = UUID()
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
    var availableUntil = 21 * 60
    var preferredEnergy = Energy.medium

    /// Daily windows. Empty means the single range availableFrom–availableUntil.
    var windows: [TimeWindow] = []
    /// Most focus per day, in pomodoros of `work` minutes. 0 means no cap.
    var dailyPomodoroCap = 6
    /// Share of the free time in a day that may be planned; the rest is buffer.
    var fillRatio = 0.6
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
            (1...4).contains(estimateFactor) && (1...5).contains(unfamiliarFactor)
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
        peakFrom = try c.decodeIfPresent(Int.self, forKey: .peakFrom) ?? d.peakFrom
        peakUntil = try c.decodeIfPresent(Int.self, forKey: .peakUntil) ?? d.peakUntil
        windDown = try c.decodeIfPresent(Int.self, forKey: .windDown) ?? d.windDown
        lateNightFactor = try c.decodeIfPresent(Double.self, forKey: .lateNightFactor) ?? d.lateNightFactor
        estimateFactor = try c.decodeIfPresent(Double.self, forKey: .estimateFactor) ?? d.estimateFactor
        unfamiliarFactor = try c.decodeIfPresent(Double.self, forKey: .unfamiliarFactor) ?? d.unfamiliarFactor
    }
}

struct ParcelData: Codable, Equatable {
    var version = 1
    var tasks: [WorkTask] = []
    var nodes: [BranchNode] = []
    var events: [FixedEvent] = []
    var records: [FocusRecord] = []
    var plan: [PlanBlock] = []
    var previousPlan: [PlanBlock]?
    var active: FocusSession?
    var settings = Settings()

    func subtasks(of task: WorkTask) -> [WorkTask] {
        tasks.filter { $0.parentTaskID == task.id }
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
    }

    /// Pomodoros planned for a task; a parent's are its subtasks' together.
    func plannedPomodoros(for task: WorkTask) -> Int {
        let steps = subtasks(of: task)
        return steps.isEmpty ? task.plannedPomodoros : steps.reduce(0) { $0 + $1.plannedPomodoros }
    }

    /// Share of a task done, 0–1: pomodoros worked over pomodoros planned. A finished task or
    /// step counts in full, so a parent moves forward with each step ticked off.
    func progress(of task: WorkTask) -> Double {
        let steps = subtasks(of: task)
        if isDone(task) { return 1 }
        let planned = Double(plannedPomodoros(for: task) * 25 * 60)
        guard !steps.isEmpty else { return min(1, Double(workedSeconds(for: task)) / planned) }
        let done = steps.reduce(0.0) { sum, step in
            let full = Double(step.plannedPomodoros * 25 * 60)
            return sum + (step.status == .done ? full : min(full, Double(workedSeconds(for: step))))
        }
        return min(1, done / planned)
    }

    /// Subtasks in the order they can be done: each after the siblings it depends on.
    func steps(of task: WorkTask) -> [WorkTask] {
        var result: [WorkTask] = []
        var left = subtasks(of: task)
        while !left.isEmpty {
            let open = Set(left.map(\.id))
            let index = left.firstIndex { $0.dependencies.isDisjoint(with: open) } ?? 0
            result.append(left.remove(at: index))
        }
        return result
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
        if task.unfamiliar == true { return settings.unfamiliarFactor }
        return learnedFactor(category: task.category) ?? settings.estimateFactor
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

    func workedSeconds(for task: WorkTask) -> Int {
        let ids = Set([task.id] + subtasks(of: task).map(\.id))
        return records.filter { $0.taskID.map(ids.contains) == true }.reduce(0) { $0 + $1.seconds }
    }

    func pomodoroCount(for task: WorkTask) -> String {
        let tenths = workedSeconds(for: task) / 150
        let whole = tenths / 10
        let fraction = tenths % 10
        return fraction == 0 ? "\(whole)" : "\(whole).\(fraction)"
    }

    static func decode(_ data: Data) throws -> Self {
        var state = try JSONDecoder().decode(Self.self, from: data)
        for index in state.tasks.indices {
            let category = state.tasks[index].category?.trimmingCharacters(in: .whitespacesAndNewlines)
            state.tasks[index].category = category.flatMap { $0.isEmpty ? nil : $0 } ?? TaskCategory.selfManagement
        }
        try state.validate()
        return state
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    func validate() throws {
        guard version == 1 else { throw DataError.invalid("备份版本不受支持") }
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
        let projectIDs = Set(nodes.filter { $0.taskID == nil }.map(\.id))
        let nodeByTask = nodes.compactMap(\.taskID)
        guard settings.isValid,
              tasks.allSatisfy({ task in
                  !task.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                  (1...10100).contains(task.estimate) && (1...180).contains(task.segment) &&
                  (1...3).contains(task.priority) && task.dependencies.isSubset(of: taskIDs) &&
                  task.projectID.map(projectIDs.contains) != false &&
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
        else { throw DataError.invalid("请检查时长、日期与关联项目") }

        if let active {
            guard (1...10800).contains(active.total), (0...Double(active.total)).contains(active.elapsedBeforeRun),
                  active.taskID.map(taskIDs.contains) != false, active.projectID.map(projectIDs.contains) != false,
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

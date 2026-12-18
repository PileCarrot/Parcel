import Foundation

enum TaskStatus: String, Codable, CaseIterable { case pending = "未开始", active = "进行中", done = "已完成" }
enum Energy: String, Codable, CaseIterable { case low = "低", medium = "中", high = "高" }
enum TaskKind: String, Codable, CaseIterable { case input = "输入", output = "输出", other = "其他" }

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
    var segment = 30
    var priority = 2
    var isOptional: Bool?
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

struct Settings: Codable, Equatable {
    var work = 25
    var rest = 5
    var longRest = 15
    var breakMinutes = 5
    var availableFrom = 9 * 60
    var availableUntil = 21 * 60
    var preferredEnergy = Energy.medium

    func minutes(for mode: FocusMode) -> Int {
        switch mode {
        case .work: return work
        case .rest: return rest
        case .longRest: return longRest
        }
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

    func remaining(_ task: WorkTask) -> Int {
        if task.status == .done { return 0 }
        return max(0, task.estimate - workedSeconds(for: task) / 60)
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
        let s = settings
        guard (1...180).contains(s.work), (1...180).contains(s.rest), (1...180).contains(s.longRest),
              (0...120).contains(s.breakMinutes), (0..<1440).contains(s.availableFrom),
              (1...1440).contains(s.availableUntil), s.availableFrom < s.availableUntil,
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

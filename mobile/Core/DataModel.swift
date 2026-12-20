import Foundation

enum RecordSource: String, Codable { case user, ai, `import`, system }
protocol ParcelRecord: Codable, Identifiable, Equatable where ID == UUID {
    var createdAt: Date { get set }
    var updatedAt: Date { get set }
    var deletedAt: Date? { get set }
    var source: RecordSource { get set }
}

struct VersionHeader: Decodable { let version: Int }

enum RecordGroup: String, Codable, CaseIterable {
    case tasks, nodes, events, records, planItems, mealLogs, mealPlans, nights, wakes
    var sensitive: Bool { [.mealLogs, .mealPlans, .nights, .wakes].contains(self) }
}

struct Deletion: Codable, Equatable {
    let group: RecordGroup
    let id: UUID
    let createdAt: Date
    let updatedAt: Date
    let deletedAt: Date
    let source: RecordSource
    var archived: Data? // local recovery only, never sent
}

// Calendar labels float with the device. Instants retain fractional seconds across backups.
enum ParcelCodec {
    static func labelFormatter(_ zone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = zone
        f.dateFormat = "yyyy-MM-dd"
        return f
    }

    static func encoder(zone: TimeZone = .current) -> JSONEncoder {
        let encoder = JSONEncoder()
        let labels = labelFormatter(zone)
        let iso = ISO8601DateFormatter()
        encoder.dateEncodingStrategy = .custom { date, output in
            var c = output.singleValueContainer()
            if ["day", "period"].contains(output.codingPath.last?.stringValue ?? "") {
                try c.encode(labels.string(from: date))
            } else {
                let t = date.timeIntervalSinceReferenceDate
                let whole = (t - floor(t)) >= 0.9999999995 ? ceil(t) : floor(t)
                let base = iso.string(from: Date(timeIntervalSinceReferenceDate: whole))
                let fraction = String(format: "%.9f", locale: Locale(identifier: "en_US_POSIX"), max(0, t - whole)).dropFirst()
                try c.encode(String(base.dropLast()) + fraction + "Z")
            }
        }
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    static func decoder(zone: TimeZone = .current) -> JSONDecoder {
        let decoder = JSONDecoder()
        let labels = labelFormatter(zone)
        let iso = ISO8601DateFormatter()
        decoder.dateDecodingStrategy = .custom { input in
            let c = try input.singleValueContainer()
            if let old = try? c.decode(Double.self), old.isFinite, (-63113904000..<252423993600).contains(old) {
                return Date(timeIntervalSinceReferenceDate: old)
            }
            let text = try c.decode(String.self)
            if ["day", "period"].contains(input.codingPath.last?.stringValue ?? ""),
               let date = labels.date(from: text), labels.string(from: date) == text { return date }
            guard text.hasSuffix("Z"), let start = iso.date(from: String(text.prefix(19)) + "Z"),
                  iso.string(from: start).dropLast() == text.prefix(19) else { throw DataError.invalid("时间格式无效") }
            if text.count == 20 { return start }
            let digits = text.dropFirst(20).dropLast()
            guard text.dropFirst(19).first == ".", (1...9).contains(digits.count),
                  digits.allSatisfy({ $0.isNumber }), let part = Double("0." + digits) else {
                throw DataError.invalid("时间精度无效")
            }
            return start.addingTimeInterval(part)
        }
        return decoder
    }
}

extension ParcelData {
    static func migrateV1(_ bytes: Data) throws -> Data {
        guard var json = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
            throw DataError.invalid("备份格式无效")
        }
        // Fixed baseline prevents an old backup opened today from overriding later edits.
        for key in RecordGroup.allCases.map(\.rawValue) {
            guard var rows = json[key] as? [[String: Any]] else { continue }
            for i in rows.indices {
                rows[i]["createdAt"] = rows[i]["createdAt"] ?? 0
                rows[i]["updatedAt"] = rows[i]["updatedAt"] ?? 0
                rows[i]["source"] = rows[i]["source"] ?? "user"
            }
            json[key] = rows
        }
        return try JSONSerialization.data(withJSONObject: json)
    }
}

// Active arrays are the only projection seen by views, the scheduler and AI.
extension ParcelData {
    func validateIdentities() throws {
        var ids = Set<UUID>()
        func check<T: ParcelRecord>(_ rows: [T]) throws {
            for row in rows {
                guard ids.insert(row.id).inserted, row.deletedAt == nil, row.createdAt <= row.updatedAt
                else { throw DataError.invalid("记录编号重复或时间无效") }
            }
        }
        try check(tasks); try check(nodes); try check(events); try check(records); try check(planItems ?? [])
        try check(mealLogs ?? []); try check(mealPlans ?? []); try check(nights ?? []); try check(wakes ?? [])
        for mark in deletions ?? [] {
            guard ids.insert(mark.id).inserted, mark.deletedAt == mark.updatedAt, mark.createdAt <= mark.updatedAt
            else { throw DataError.invalid("删除标记冲突") }
        }
    }

    mutating func partitionDeleted() throws {
        try reconcile(with: ParcelData(), source: nil)
    }

    mutating func recordChanges(from before: ParcelData, source: RecordSource, now: Date = .now) throws {
        try reconcile(with: before, source: source, now: now)
    }

    // A local transaction compares before and after. A merge interprets absence as unknown.
    private mutating func reconcile(with other: ParcelData, source: RecordSource?, now: Date = .now) throws {
        var marks: [UUID: Deletion] = [:]
        for mark in (deletions ?? []) + (other.deletions ?? []) {
            if let existing = marks[mark.id], existing.updatedAt >= mark.updatedAt { continue }
            marks[mark.id] = mark
        }
        func resolve<T: ParcelRecord>(_ current: [T], _ incoming: [T], _ group: RecordGroup) throws -> [T] {
            var prior: [UUID: T] = [:]
            for item in incoming {
                guard prior.updateValue(item, forKey: item.id) == nil else { throw DataError.invalid("重复记录") }
            }
            var result: [T] = []
            var seen = Set<UUID>()
            func delete(_ item: T, at date: Date, by origin: RecordSource) throws {
                if let mark = marks[item.id], mark.updatedAt >= date { return }
                var copy = item
                copy.deletedAt = date
                copy.updatedAt = date
                copy.source = origin
                marks[item.id] = Deletion(group: group, id: item.id, createdAt: item.createdAt,
                    updatedAt: date, deletedAt: date, source: origin, archived: try ParcelCodec.encoder().encode(copy))
            }
            for var row in current {
                guard seen.insert(row.id).inserted else { throw DataError.invalid("重复记录") }
                let old = prior.removeValue(forKey: row.id)
                if let source {
                    if old != row {
                        row.createdAt = old?.createdAt ?? now
                        row.updatedAt = max(now, old?.updatedAt.addingTimeInterval(0.000001) ?? now)
                        row.source = source
                    }
                } else if let old, old.updatedAt >= row.updatedAt {
                    // On equal live timestamps the already committed server copy wins.
                    row = old
                }
                if let deleted = row.deletedAt {
                    try delete(row, at: max(deleted, row.updatedAt), by: row.source)
                } else { result.append(row) }
            }
            for row in incoming where prior[row.id] != nil {
                if let source {
                    try delete(row, at: max(now, row.updatedAt.addingTimeInterval(0.000001)), by: source)
                } else { result.append(row) }
            }
            return try result.filter { item in
                guard let mark = marks[item.id] else { return true }
                guard mark.group == group else { throw DataError.invalid("记录类型冲突") }
                if mark.updatedAt >= item.updatedAt { return false }
                marks.removeValue(forKey: item.id)
                return true
            }
        }
        tasks = try resolve(tasks, other.tasks, .tasks)
        nodes = try resolve(nodes, other.nodes, .nodes)
        events = try resolve(events, other.events, .events)
        records = try resolve(records, other.records, .records)
        if planItems != nil || other.planItems != nil { planItems = try resolve(planItems ?? [], other.planItems ?? [], .planItems) }
        if mealLogs != nil || other.mealLogs != nil { mealLogs = try resolve(mealLogs ?? [], other.mealLogs ?? [], .mealLogs) }
        if mealPlans != nil || other.mealPlans != nil { mealPlans = try resolve(mealPlans ?? [], other.mealPlans ?? [], .mealPlans) }
        if nights != nil || other.nights != nil { nights = try resolve(nights ?? [], other.nights ?? [], .nights) }
        if wakes != nil || other.wakes != nil { wakes = try resolve(wakes ?? [], other.wakes ?? [], .wakes) }
        // Two devices can each write the one row a meal or a night allows. The newest stays; the other
        // becomes a deletion, so the server still sees every row it holds accounted for.
        func single<T: ParcelRecord>(_ rows: [T]?, _ group: RecordGroup, _ key: (T) -> String) throws -> [T]? {
            guard let rows else { return nil }
            var best: [String: T] = [:]
            for row in rows {
                if let kept = best[key(row)], (kept.updatedAt, kept.id.uuidString) >= (row.updatedAt, row.id.uuidString) { continue }
                best[key(row)] = row
            }
            return try rows.filter { row in
                guard best[key(row)]?.id != row.id else { return true }
                var copy = row
                copy.deletedAt = row.updatedAt
                marks[row.id] = Deletion(group: group, id: row.id, createdAt: row.createdAt, updatedAt: row.updatedAt,
                                         deletedAt: row.updatedAt, source: .system, archived: try ParcelCodec.encoder().encode(copy))
                return false
            }
        }
        mealLogs = try single(mealLogs, .mealLogs) { "\($0.slotID)|\($0.day.timeIntervalSince1970)" }
        mealPlans = try single(mealPlans, .mealPlans) { "\($0.slotID)|\($0.day.timeIntervalSince1970)" }
        nights = try single(nights, .nights) { "\($0.day.timeIntervalSince1970)" }
        wakes = try single(wakes, .wakes) { "\($0.day.timeIntervalSince1970)" }
        deletions = marks.isEmpty ? nil : marks.values.sorted { $0.id.uuidString < $1.id.uuidString }.map {
            var mark = $0
            if now.timeIntervalSince(mark.deletedAt) >= 30 * 86400 { mark.archived = nil }
            return mark
        }
        repairReferences()
    }

    /// Edits that are each valid can clash once merged: a node moved on one phone while its task was deleted
    /// on the other, a step added under a task that became a step elsewhere, two dependencies that now loop.
    /// Every device makes the same repair from the same rows, without new timestamps, so they converge
    /// instead of refusing every later sync.
    mutating func repairReferences() {
        let taskIDs = Set(tasks.map(\.id))
        var parent = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0.parentTaskID) })
        for (id, up) in parent where up == id || up.map(taskIDs.contains) == false { parent[id] = .some(nil) }
        // Two levels only: a step hangs from the top of its chain. A loop loses its smallest link.
        func top(_ id: UUID) -> UUID? {
            var seen = [id], current = id
            while let up = parent[current] ?? nil {
                if let start = seen.firstIndex(of: up) {
                    let loop = seen[start...].min { $0.uuidString < $1.uuidString }!
                    parent[loop] = .some(nil)
                    return top(id)
                }
                seen.append(up)
                current = up
            }
            return current == id ? nil : current
        }
        for id in parent.keys.sorted(by: { $0.uuidString < $1.uuidString }) { _ = top(id) }
        let resolved = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, top($0.id)) })
        let groups = Set(resolved.values.compactMap { $0 })
        for i in tasks.indices {
            tasks[i].parentTaskID = resolved[tasks[i].id] ?? nil
            tasks[i].dependencies = tasks[i].dependencies.filter { $0 != tasks[i].id && taskIDs.contains($0) && !groups.contains($0) }
        }
        var edges = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0.dependencies) })
        while let (from, to) = Self.cycleEdge(edges) { edges[from]?.remove(to) }
        for i in tasks.indices { tasks[i].dependencies = edges[tasks[i].id] ?? [] }

        let nodeIDs = Set(nodes.map(\.id))
        var linked = Set<UUID>()
        for i in nodes.indices.sorted(by: { nodes[$0].id.uuidString < nodes[$1].id.uuidString }) {
            if nodes[i].parentID == nodes[i].id || nodes[i].parentID.map(nodeIDs.contains) == false { nodes[i].parentID = nil }
            if let task = nodes[i].taskID, !taskIDs.contains(task) || !linked.insert(task).inserted { nodes[i].taskID = nil }
        }
        var ups = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, Set([$0.parentID].compactMap { $0 })) })
        while let (from, to) = Self.cycleEdge(ups) {
            ups[from]?.remove(to)
            if let i = nodes.firstIndex(where: { $0.id == from }) { nodes[i].parentID = nil }
        }

        plan.removeAll { !taskIDs.contains($0.taskID) }
        previousPlan?.removeAll { !taskIDs.contains($0.taskID) }
        if let id = active?.taskID, !taskIDs.contains(id) { active?.taskID = nil }
    }

    /// The first edge, by ID order, that lies on a cycle; nil when the graph has none.
    static func cycleEdge(_ graph: [UUID: Set<UUID>]) -> (UUID, UUID)? {
        func reaches(_ start: UUID, _ goal: UUID) -> Bool {
            var stack = [start], seen = Set<UUID>()
            while let id = stack.popLast() {
                if id == goal { return true }
                guard seen.insert(id).inserted else { continue }
                stack += graph[id] ?? []
            }
            return false
        }
        for id in graph.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            for edge in (graph[id] ?? []).sorted(by: { $0.uuidString < $1.uuidString }) where reaches(edge, id) {
                return (id, edge)
            }
        }
        return nil
    }

    func merging(_ other: ParcelData) throws -> ParcelData {
        guard version == 2, other.version == 2 else { throw DataError.invalid("请更新 Parcel 后再同步。") }
        try other.validateIdentities()
        var merged = self
        try merged.reconcile(with: other, source: nil)
        try merged.validate()
        return merged
    }
}

// An explicit allowlist keeps settings, the manual, timers and local archives out of cloud requests.
struct ParcelSnapshot: Codable {
    var version = 2
    let tasks: [WorkTask]
    let nodes: [BranchNode]
    let events: [FixedEvent]
    let records: [FocusRecord]
    let planItems: [PlanItem]
    let deletions: [Deletion]
    let mealLogs: [MealLog]?
    let mealPlans: [MealPlan]?
    let nights: [NightLog]?
    let wakes: [WakeLog]?
    init(_ data: ParcelData, includeLife: Bool = false) {
        mealLogs = includeLife ? data.mealLogs ?? [] : nil
        mealPlans = includeLife ? data.mealPlans ?? [] : nil
        nights = includeLife ? data.nights ?? [] : nil
        wakes = includeLife ? data.wakes ?? [] : nil
        tasks = data.tasks
        nodes = data.nodes
        events = data.events
        records = data.records
        planItems = data.planItems ?? []
        deletions = (data.deletions ?? []).filter { includeLife || !$0.group.sensitive }.map {
            var mark = $0
            mark.archived = nil
            return mark
        }
    }

    /// Same rows and deletions, in any order: syncing then has nothing to upload.
    func holdsSameRecords(as other: ParcelSnapshot) -> Bool {
        func same<T: ParcelRecord>(_ a: [T]?, _ b: [T]?) -> Bool {
            a.map { $0.sorted { $0.id.uuidString < $1.id.uuidString } } == b.map { $0.sorted { $0.id.uuidString < $1.id.uuidString } }
        }
        let marks = { (d: [Deletion]) in d.sorted { $0.id.uuidString < $1.id.uuidString } }
        return version == other.version && same(tasks, other.tasks) && same(nodes, other.nodes) && same(events, other.events)
            && same(records, other.records) && same(planItems, other.planItems) && marks(deletions) == marks(other.deletions)
            && same(mealLogs, other.mealLogs) && same(mealPlans, other.mealPlans) && same(nights, other.nights) && same(wakes, other.wakes)
    }

    func state(includeLife: Bool = false) throws -> ParcelData {
        guard version == 2 else { throw DataError.invalid("请先更新 Parcel，再同步。") }
        guard deletions.allSatisfy({ (includeLife || !$0.group.sensitive) && $0.archived == nil }) else {
            throw DataError.invalid("云端包含不支持的记录")
        }
        var state = ParcelData(tasks: tasks, nodes: nodes, events: events, records: records, planItems: planItems)
        if includeLife {
            state.mealLogs = mealLogs
            state.mealPlans = mealPlans
            state.nights = nights
            state.wakes = wakes
        }
        state.deletions = deletions.isEmpty ? nil : deletions
        try state.validate()
        return state
    }
}

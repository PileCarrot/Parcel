import Foundation

/// What a 大类's tasks look like and what tapping one does. Tasks take it from their 大类.
enum CategoryType: String, Codable, CaseIterable {
    case pomodoro, checkIn, count, saved

    var label: String {
        switch self {
        case .pomodoro: "番茄钟"
        case .checkIn: "打卡"
        case .count: "记次数"
        case .saved: "收藏"
        }
    }
    var detail: String {
        switch self {
        case .pomodoro: "有步骤和进度，点「开始」计时"
        case .checkIn: "重复的习惯，每天点一下，没有进度条"
        case .count: "做一次记一次，看得到上次是哪天"
        case .saved: "点开看描述和攻略，不计时"
        }
    }
    /// Repeating things have no single amount of work, so the scheduler can't place them yet.
    var repeats: Bool { self == .checkIn || self == .count }
}

/// A 大类's settings. Its name is what tasks refer to it by (`WorkTask.category`).
struct CategoryInfo: Codable, Equatable, Identifiable {
    var name: String
    /// The list it is in; nil stands on its own.
    var listID: UUID?
    var type = CategoryType.pomodoro
    /// 计入安排. Off: its tasks are only kept, never scheduled (but see `WorkTask.pinned`).
    var planned = true
    var id: String { name }
}

/// A list of 大类, the one level above them.
struct CategoryList: Codable, Equatable, Identifiable {
    private(set) var id = UUID()
    var name: String
    /// 想做: everything in it is optional, and optional tasks from other 大类 show in it too.
    var isWish: Bool?
}

/// What the task page shows.
enum TaskScope: Hashable {
    case today, due, all
    case list(UUID)
    case category(String)
}

struct TaskSection: Equatable {
    /// Nil when the tasks come from many 大类.
    var category: String?
    var tasks: [WorkTask]
}

/// A line of the sidebar: a list, or a 大类 on its own or under the list before it.
enum SidebarRow: Hashable {
    case list(UUID)
    case category(String)
}

extension String {
    /// Two characters, or three letters for a name that starts with a Latin letter.
    var railLabel: String {
        let name = trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = name.first, first.isASCII, first.isLetter else { return String(name.prefix(2)) }
        return String(name.filter { $0.isASCII && $0.isLetter }.prefix(3))
    }
}

extension WorkTask {
    /// 打卡 and 记次数 keep this many times at most.
    static let checkLimit = 500

    func isChecked(on day: Date, calendar: Calendar = .current) -> Bool {
        (checks ?? []).contains { Meals.day(of: $0, calendar: calendar) == day }
    }

    /// Times checked in the week or month `now` is in. Days change at 04:00, like everything else.
    func checkCount(in unit: Calendar.Component, now: Date = .now, calendar: Calendar = .current) -> Int {
        guard let span = calendar.dateInterval(of: unit, for: Meals.day(of: now, calendar: calendar)) else { return 0 }
        return (checks ?? []).filter {
            let day = Meals.day(of: $0, calendar: calendar)
            return span.start <= day && day < span.end
        }.count
    }
}

extension ParcelData {
    var wishList: CategoryList? { lists?.first { $0.isWish == true } }

    func info(_ category: String?) -> CategoryInfo {
        let name = category ?? TaskCategory.unsorted
        return categories?.first { $0.name == name } ?? CategoryInfo(name: name)
    }

    func isInWishList(_ category: String?) -> Bool {
        guard let wish = wishList else { return false }
        return info(category).listID == wish.id
    }

    private func root(of task: WorkTask) -> WorkTask {
        task.parentTaskID.flatMap { id in tasks.first { $0.id == id } } ?? task
    }

    /// How a task is shown. An optional task kept in a pomodoro 大类 outside 想做 shows as 收藏: nobody has to time a film.
    func type(of task: WorkTask) -> CategoryType {
        let task = root(of: task)
        let type = info(task.category).type
        if !subtasks(of: task).isEmpty { return .pomodoro }
        return type == .pomodoro && task.isOptional == true && !isInWishList(task.category) ? .saved : type
    }

    /// Whether the scheduler may place a task: its 大类 counts (计入安排), or the user pinned this one.
    func isPlanned(_ task: WorkTask) -> Bool {
        let task = root(of: task)
        let info = info(task.category)
        // A project with steps is work to plan whatever its 大类 usually holds.
        if info.type.repeats && subtasks(of: task).isEmpty { return false }
        return info.planned || task.pinned == true
    }

    /// Puts every 大类 on record and keeps 想做 consistent. The first time it also makes the starting lists:
    /// study and work, life, and 想做, each 大类 going by its suggested colour. Runs on every change.
    mutating func fileCategories() {
        var known = categories ?? []
        let first = lists == nil
        if first {
            lists = [CategoryList(name: "学习工作"), CategoryList(name: "生活"), CategoryList(name: "想做", isWish: true)]
        }
        if wishList == nil { lists?.append(CategoryList(name: "想做", isWish: true)) }
        let used = tasks.compactMap(\.category)
        var names = used.isEmpty && known.isEmpty ? TaskCategory.defaults : used
        if first { names.sort { $0.localizedStandardCompare($1) == .orderedAscending } }
        for name in names where !known.contains(where: { $0.name == name }) {
            var info = CategoryInfo(name: name)
            if first && name != TaskCategory.unsorted {
                let own = tasks.filter { $0.category == name && $0.parentTaskID == nil }
                if !own.isEmpty && own.allSatisfy({ $0.isOptional == true }) {
                    info.listID = lists?[2].id
                    info.type = .saved
                } else {
                    info.listID = lists?[CategoryColor.suggested(for: name) == .orange ? 0 : 1].id
                }
            }
            known.append(info)
        }
        let ids = Set((lists ?? []).map(\.id))
        for index in known.indices where known[index].listID.map({ !ids.contains($0) }) == true { known[index].listID = nil }
        if categories != known { categories = known }
        // Everything in 想做 is optional, steps included.
        let wishes = Set(known.filter { $0.listID == wishList?.id }.map(\.name))
        for index in tasks.indices where tasks[index].isOptional != true && wishes.contains(category(of: tasks[index]) ?? "") {
            tasks[index].isOptional = true
        }
    }

    /// A 大类 that came in from outside (sync, a restored backup), or no lists yet.
    var needsFiling: Bool {
        guard lists != nil else { return true }
        let known = Set((categories ?? []).map(\.name))
        return tasks.contains { $0.category.map { !known.contains($0) } == true }
    }

    /// 想做 or not after an edit: a task that leaves a 大类 in 想做 stops being optional.
    func optional(for task: WorkTask, was old: WorkTask?) -> Bool? {
        if isInWishList(task.category) { return true }
        if let old, isInWishList(old.category) { return nil }
        return task.isOptional
    }

    // MARK: What the page shows

    /// The nearest deadline of a task or its unfinished steps.
    func nextDue(of task: WorkTask) -> Date? {
        ([task.due] + subtasks(of: task).filter { $0.status != .done }.map(\.due)).compactMap { $0 }.min()
    }

    /// First-level tasks of a scope, by 大类 for a list. Finished ones sink to the bottom and leave a day later.
    func sections(_ scope: TaskScope, now: Date = .now, calendar: Calendar = .current) -> [TaskSection] {
        let roots = tasks.filter { task in
            task.parentTaskID == nil && (doneAt(task).map { now.timeIntervalSince($0) < 86400 } ?? !isDone(task))
        }
        func byDue(_ a: WorkTask, _ b: WorkTask) -> Bool {
            let dayA = nextDue(of: a).map { calendar.startOfDay(for: $0) } ?? .distantFuture
            let dayB = nextDue(of: b).map { calendar.startOfDay(for: $0) } ?? .distantFuture
            return dayA != dayB ? dayA < dayB : a.estimate > b.estimate
        }
        /// Dragged into place first, then by deadline.
        func section(_ category: String?, _ tasks: [WorkTask], dragged: Bool) -> TaskSection {
            let open = tasks.filter { !isDone($0) }.sorted { a, b in
                let placeA = dragged ? a.order ?? .max : 0, placeB = dragged ? b.order ?? .max : 0
                return placeA != placeB ? placeA < placeB : byDue(a, b)
            }
            let done = tasks.filter { isDone($0) }.sorted { (doneAt($0) ?? .distantPast) > (doneAt($1) ?? .distantPast) }
            return TaskSection(category: category, tasks: open + done)
        }
        switch scope {
        case .all:
            return [section(nil, roots, dragged: false)]
        case .due:
            return [section(nil, roots.filter { $0.isOptional != true && nextDue(of: $0) != nil && isPlanned($0) }, dragged: false)]
        case .today:
            let day = calendar.startOfDay(for: now)
            guard let end = calendar.date(byAdding: .day, value: 1, to: day) else { return [] }
            let planned = Set(plan.filter { $0.start < end && $0.end > day }.map { projectID(of: $0.taskID) ?? $0.taskID })
            return [section(nil, roots.filter { task in
                type(of: task) == .checkIn || planned.contains(task.id) || task.pinned == true ||
                    isPlanned(task) && nextDue(of: task).map { $0 < end } == true
            }, dragged: false)]
        case .category(let name):
            return [section(name, roots.filter { ($0.category ?? TaskCategory.unsorted) == name }, dragged: true)]
        case .list(let id):
            let wish = wishList?.id == id
            return (categories ?? []).compactMap { info in
                let own = info.listID == id
                let mine = roots.filter { ($0.category ?? TaskCategory.unsorted) == info.name }
                    .filter { task in
                        // Optional tasks of other 大类 belong here and not in their own list.
                        if own && wish { return true }
                        return own ? task.isOptional != true : wish && task.isOptional == true
                    }
                return own || (wish && !mine.isEmpty) ? section(info.name, mine, dragged: true) : nil
            }
        }
    }

    // MARK: Order

    /// 大类 on their own first, then each list with its 大类; `folded` leaves out the 大类 in lists.
    func sidebarRows(folded: Bool) -> [SidebarRow] {
        let known = categories ?? []
        return known.filter { $0.listID == nil }.map { .category($0.name) } + (lists ?? []).flatMap { list in
            [SidebarRow.list(list.id)] + (folded ? [] : known.filter { $0.listID == list.id }.map { .category($0.name) })
        }
    }

    /// Drags a sidebar line (offsets as in SwiftUI's `onMove`). A list takes its 大类 along. A 大类 joins the list
    /// it lands under; in the folded sidebar, where those aren't seen, it only moves among the ones on their own.
    mutating func moveSidebar(folded: Bool, from source: Int, to destination: Int) {
        let rows = sidebarRows(folded: folded)
        guard rows.indices.contains(source), (0...rows.count).contains(destination) else { return }
        let moving = rows[source]
        let before = rows[..<destination].filter { $0 != moving }, after = rows[destination...].filter { $0 != moving }
        switch moving {
        case .list:
            let ids = (before + [moving] + after).compactMap { row -> UUID? in if case .list(let id) = row { id } else { nil } }
            lists = ids.compactMap { id in lists?.first { $0.id == id } }
        case .category(let name):
            guard var info = categories?.first(where: { $0.name == name }) else { return }
            let target = folded ? nil : before.reversed().compactMap { row -> UUID? in if case .list(let id) = row { id } else { nil } }.first
            // It goes in front of the next 大类 in the same list, else at the end.
            var next: String?
            for row in after {
                guard case .category(let other) = row else { break }
                next = other
                break
            }
            categories?.removeAll { $0.name == name }
            let old = info.listID
            info.listID = target
            let place = next.flatMap { next in categories?.firstIndex { $0.name == next } } ?? categories?.count ?? 0
            categories?.insert(info, at: place)
            if old != target { changedList(of: name, from: old) }
        }
    }

    /// Drags a task inside its section (`ids`: the section's tasks as shown).
    mutating func moveTask(_ id: UUID, in ids: [UUID], to destination: Int) {
        guard ids.contains(id), (0...ids.count).contains(destination) else { return }
        let wanted = ids[..<destination].filter { $0 != id } + [id] + ids[destination...].filter { $0 != id }
        for index in tasks.indices {
            if let place = wanted.firstIndex(of: tasks[index].id) { tasks[index].order = place }
        }
    }

    // MARK: Changing 大类 and lists

    /// A 大类 moved into or out of 想做 takes its tasks along.
    private mutating func changedList(of name: String, from old: UUID?, now: Date = .now) {
        guard let wish = wishList?.id else { return }
        let new = info(name).listID
        guard (old == wish) != (new == wish) else { return }
        let ids = Set(tasks.filter { category(of: $0) == name }.map(\.id))
        for index in tasks.indices where ids.contains(tasks[index].id) {
            tasks[index].isOptional = new == wish ? true : nil
            // 想做 past its deadline gets deleted: one already past must not vanish because its 大类 was dragged.
            if new == wish, let due = tasks[index].due, due < now, !isDone(tasks[index]) { tasks[index].due = nil }
        }
    }

    /// Saves a 大类's settings, under a new name if it changed. False when the name is empty or taken.
    @discardableResult
    mutating func saveCategory(_ info: CategoryInfo, replacing old: String?, now: Date = .now) -> Bool {
        var info = info
        info.name = info.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !info.name.isEmpty, info.name == old || categories?.contains(where: { $0.name == info.name }) != true else { return false }
        var known = categories ?? []
        guard let old, let index = known.firstIndex(where: { $0.name == old }) else {
            categories = known + [info]
            return true
        }
        let from = known[index].listID
        known[index] = info
        categories = known
        if old != info.name {
            for index in tasks.indices where tasks[index].category == old { tasks[index].category = info.name }
            settings.categoryColors[info.name] = settings.color(for: old)
            settings.categoryColors[old] = nil
        }
        changedList(of: info.name, from: from, now: now)
        unplan(now: now)
        return true
    }

    /// Removes a 大类. Its tasks go to 待分类, which itself stays.
    mutating func removeCategory(_ name: String) {
        guard name != TaskCategory.unsorted else { return }
        for index in tasks.indices where tasks[index].category == name { tasks[index].category = TaskCategory.unsorted }
        categories?.removeAll { $0.name == name }
        settings.categoryColors[name] = nil
    }

    /// Removes a list. Its 大类 stand on their own again. 想做 stays.
    mutating func removeList(_ id: UUID) {
        guard wishList?.id != id else { return }
        lists?.removeAll { $0.id == id }
        for index in (categories ?? []).indices where categories?[index].listID == id { categories?[index].listID = nil }
    }

    /// Takes what no longer counts out of the plan ahead.
    mutating func unplan(now: Date = .now) {
        let gone = Set(tasks.filter { !isPlanned($0) }.map(\.id))
        plan.removeAll { gone.contains($0.taskID) && $0.start > now }
    }

    // MARK: 打卡 and 记次数

    /// 打卡: today on or off.
    mutating func toggleCheck(_ id: UUID, at now: Date = .now, calendar: Calendar = .current) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        let day = Meals.day(of: now, calendar: calendar)
        if tasks[index].isChecked(on: day, calendar: calendar) {
            tasks[index].checks?.removeAll { Meals.day(of: $0, calendar: calendar) == day }
        } else {
            addCheck(id, at: now)
        }
    }

    mutating func addCheck(_ id: UUID, at now: Date = .now) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[index].checks = Array(((tasks[index].checks ?? []) + [now]).suffix(WorkTask.checkLimit))
    }

    /// Takes the last one back.
    mutating func removeLastCheck(_ id: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == id }), tasks[index].checks?.isEmpty == false else { return }
        tasks[index].checks?.removeLast()
    }
}

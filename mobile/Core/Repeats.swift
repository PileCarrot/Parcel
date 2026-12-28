import Foundation

/// How a 番茄钟 task repeats. Its deadline is the day of this occurrence. Only first-level tasks repeat, and only the
/// current occurrence exists: finishing it adds the next one (`ParcelData.advanceRepeats`).
struct Repeat: Codable, Equatable {
    enum Unit: String, Codable, CaseIterable {
        case day, week, month, year
        var label: String {
            switch self {
            case .day: "天"
            case .week: "周"
            case .month: "个月"
            case .year: "年"
            }
        }
    }

    var unit: Unit
    /// Every so many units.
    var every = 1
    /// 1 is Sunday, as in `Calendar`. The days of a weekly repeat, or the one day of a monthly one with `week`.
    var weekdays: [Int]?
    /// Monthly by weekday: the first to fourth of the month, or -1 for the last.
    var week: Int?
    /// Day of the month, kept so that the 31st comes back after a shorter month.
    var date: Int?
    /// Nothing is due after this.
    var until: Date?
    /// Occurrences left, this one included.
    var left: Int?
    /// The occurrence this one followed, and what was `left` then, to take a finish back.
    var from: UUID?
    var fromLeft: Int?

    static let limit = 99
    static let names = ["日", "一", "二", "三", "四", "五", "六"]
    static let workdays = [2, 3, 4, 5, 6]

    static func daily() -> Repeat { Repeat(unit: .day) }
    static func weekly(_ days: [Int]) -> Repeat { Repeat(unit: .week, weekdays: days.sorted()) }
    static func monthly(_ due: Date, calendar: Calendar = .current) -> Repeat {
        Repeat(unit: .month, date: calendar.component(.day, from: due))
    }
    static func monthlyByWeekday(_ due: Date, calendar: Calendar = .current) -> Repeat {
        Repeat(unit: .month, weekdays: [calendar.component(.weekday, from: due)], week: place(of: due, calendar: calendar))
    }
    static func yearly(_ due: Date, calendar: Calendar = .current) -> Repeat {
        Repeat(unit: .year, date: calendar.component(.day, from: due))
    }

    /// Without when it ends and where it came from, to compare two rules.
    var pattern: Repeat { Repeat(unit: unit, every: every, weekdays: weekdays, week: week, date: date) }

    /// Which one of its weekday in the month a day is; a fifth one is the last.
    private static func place(of due: Date, calendar: Calendar) -> Int {
        let place = (calendar.component(.day, from: due) - 1) / 7 + 1
        return place > 4 ? -1 : place
    }

    /// Monday first.
    private static func sorted(_ days: [Int]) -> [Int] { days.sorted { ($0 + 5) % 7 < ($1 + 5) % 7 } }

    /// The rule alone, without when it ends: 每周一、三, 每月最后一个周五.
    func label(due: Date, calendar: Calendar = .current) -> String {
        let days = Self.sorted(weekdays ?? [calendar.component(.weekday, from: due)]).filter { (1...7).contains($0) }
        let names = days.map { Self.names[$0 - 1] }.joined(separator: "、")
        let day = date ?? calendar.component(.day, from: due)
        let start = every > 1 ? "每 \(every) \(unit.label)" : unit == .month ? "每月" : "每" + unit.label
        switch unit {
        case .day: return start
        case .week:
            if every <= 1 && days == Self.workdays { return "每个工作日" }
            if every <= 1 && days.count == 7 { return "每天" }
            return every > 1 ? start + "的周" + names : start + names
        case .month:
            let which = week.map { ($0 < 0 ? "最后一个" : "第\(["一", "二", "三", "四"][min(max($0, 1), 4) - 1])个") + "周" + names }
            return start + (every > 1 ? "的" : "") + (which ?? "\(day)日")
        case .year: return start + (every > 1 ? "的" : "") + "\(calendar.component(.month, from: due))月\(day)日"
        }
    }

    /// The deadline was moved by hand: the repeat goes with it, like in Google Calendar. Several weekdays stay.
    mutating func follow(from old: Date, to new: Date, calendar: Calendar = .current) {
        let was = calendar.component(.weekday, from: old), day = calendar.component(.weekday, from: new)
        if unit == .week, weekdays == [was] { weekdays = [day] }
        if unit == .month, week != nil { weekdays = [day]; week = Self.place(of: new, calendar: calendar) }
        if date != nil { date = calendar.component(.day, from: new) }
    }

    /// The deadline, moved on to the first day a weekly repeat falls on.
    func fitted(_ due: Date, calendar: Calendar = .current) -> Date {
        guard unit == .week, let weekdays, weekdays.contains(where: (1...7).contains) else { return due }
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: due) }
            .first { weekdays.contains(calendar.component(.weekday, from: $0)) } ?? due
    }

    /// The occurrence after one, at the same time of day. Nil past `until`.
    func next(after due: Date, calendar: Calendar = .current) -> Date? {
        let step = min(max(every, 1), Self.limit)
        var found: Date?
        switch unit {
        case .day: found = calendar.date(byAdding: .day, value: step, to: due)
        case .week:
            let days = (weekdays ?? []).filter { (1...7).contains($0) }
            guard !days.isEmpty, let first = calendar.dateInterval(of: .weekOfYear, for: due)?.start else {
                found = calendar.date(byAdding: .day, value: 7 * step, to: due)
                break
            }
            for offset in 1...(7 * step + 7) {
                guard let day = calendar.date(byAdding: .day, value: offset, to: due),
                      let start = calendar.dateInterval(of: .weekOfYear, for: day)?.start,
                      let apart = calendar.dateComponents([.day], from: first, to: start).day else { continue }
                if days.contains(calendar.component(.weekday, from: day)), Int((Double(apart) / 7).rounded()) % step == 0 {
                    found = day
                    break
                }
            }
        case .month, .year:
            guard let first = calendar.dateInterval(of: .month, for: due)?.start,
                  let month = calendar.date(byAdding: .month, value: unit == .year ? 12 * step : step, to: first),
                  let length = calendar.range(of: .day, in: .month, for: month)?.count else { return nil }
            var day = min(max(date ?? calendar.component(.day, from: due), 1), length)
            if unit == .month, let week, let weekday = weekdays?.first {
                let lead = (weekday - calendar.component(.weekday, from: month) + 7) % 7 + 1
                day = lead + 7 * (min(max(week, 1), 4) - 1)
                if week < 0 { day = lead + 7 * ((length - lead) / 7) }
            }
            let time = calendar.dateComponents([.hour, .minute, .second], from: due)
            found = calendar.date(byAdding: .day, value: day - 1, to: month).flatMap {
                calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: time.second ?? 0, of: $0)
            }
        }
        guard let found, found > due, until.map({ found <= $0 }) ?? true else { return nil }
        return found
    }

    /// One step on, counting down `left`.
    private func step(_ due: Date, calendar: Calendar) -> (due: Date, rule: Repeat)? {
        guard left.map({ $0 > 1 }) ?? true, let next = next(after: due, calendar: calendar) else { return nil }
        var rule = self
        rule.left = left.map { $0 - 1 }
        return (next, rule)
    }

    /// The next occurrence not already over. Missed ones are left out.
    func upcoming(after due: Date, now: Date, calendar: Calendar) -> (due: Date, rule: Repeat)? {
        var found = step(due, calendar: calendar)
        while let current = found, current.due <= now { found = current.rule.step(current.due, calendar: calendar) }
        return found
    }

    /// The latest occurrence whose day has begun, when that is not `due` itself.
    func current(after due: Date, now: Date, calendar: Calendar) -> (due: Date, rule: Repeat)? {
        var found: (due: Date, rule: Repeat)?
        while let next = (found?.rule ?? self).step(found?.due ?? due, calendar: calendar),
              Self.begins(next.due, calendar: calendar) <= now { found = next }
        return found
    }

    /// 04:00 of its day, when the app's day changes.
    static func begins(_ due: Date, calendar: Calendar) -> Date {
        let day = Meals.day(of: due, calendar: calendar)
        return calendar.date(bySettingHour: Meals.dayStart / 60, minute: Meals.dayStart % 60, second: 0, of: day) ?? day
    }
}

extension ParcelData {
    /// The earliest a task may be planned. A repeating one without its own 最早开始 stays on its day:
    /// Wednesday's laundry isn't done again on Thursday for next week.
    func earliest(of task: WorkTask, calendar: Calendar = .current) -> Date? {
        if let own = task.earliest { return own }
        guard root(of: task).repeats != nil, let due = due(of: task) else { return nil }
        return Meals.day(of: due, calendar: calendar)
    }

    /// A finished occurrence whose next one is not due yet: the next one waits, so ticking doesn't look undone.
    func isWaiting(_ task: WorkTask, now: Date, calendar: Calendar = .current) -> Bool {
        guard let rule = task.repeats, let due = task.due, let old = tasks.first(where: { $0.id == rule.from }),
              let done = doneAt(old) else { return false }
        return now.timeIntervalSince(done) < 86400 && now < Repeat.begins(due, calendar: calendar)
    }

    /// Whether `advanceRepeats` has something to do without a change here: time went by, or another device finished one.
    func repeatsAreBehind(now: Date = .now, calendar: Calendar = .current) -> Bool {
        tasks.contains { task in
            guard let rule = task.repeats, let due = task.due else { return false }
            if isDone(task) { return rule.upcoming(after: due, now: now, calendar: calendar) != nil }
            guard due < now, !isTimed(task) else { return false }
            return rule.current(after: due, now: now, calendar: calendar) != nil
        }
    }

    private func isTimed(_ task: WorkTask) -> Bool {
        guard let id = active?.taskID else { return false }
        return id == task.id || subtasks(of: task).contains { $0.id == id }
    }

    /// Runs on every change. A finished occurrence hands the repeat to a new task and stays in the history. Un-finishing
    /// it takes that back, unless the new one was touched. A missed one becomes the next when that one's day begins.
    mutating func advanceRepeats(now: Date = .now, calendar: Calendar = .current) {
        for task in tasks where task.repeats != nil {
            guard let index = tasks.firstIndex(where: { $0.id == task.id }), var rule = tasks[index].repeats else { continue }
            guard task.parentTaskID == nil, let due = task.due else { tasks[index].repeats = nil; continue }
            if let old = tasks.firstIndex(where: { $0.id == rule.from }), !isDone(tasks[old]), tasks[old].repeats == nil,
               isUntouched(task) {
                rule.left = rule.fromLeft
                (rule.from, rule.fromLeft) = (nil, nil)
                tasks[old].repeats = rule
                removeTask(task.id, withSubtasks: true)
            } else if isDone(task) {
                guard let next = rule.upcoming(after: due, now: now, calendar: calendar) else { continue }
                tasks[index].repeats = nil
                addNext(of: task, due: next.due, rule: next.rule, now: now, calendar: calendar)
            } else if due < now, !isTimed(task), let next = rule.current(after: due, now: now, calendar: calendar) {
                move(task, to: next.due, rule: next.rule, now: now, calendar: calendar)
            }
        }
    }

    /// 跳过这次. False when there is no next one.
    @discardableResult
    mutating func skipRepeat(_ id: UUID, now: Date = .now, calendar: Calendar = .current) -> Bool {
        guard let task = tasks.first(where: { $0.id == id }), let due = task.due,
              let next = task.repeats?.upcoming(after: due, now: now, calendar: calendar) else { return false }
        move(task, to: next.due, rule: next.rule, now: now, calendar: calendar)
        return true
    }

    /// Nothing happened to it since it was added, nor to its steps.
    private func isUntouched(_ task: WorkTask) -> Bool {
        let group = [task] + subtasks(of: task), ids = Set(group.map(\.id))
        return group.allSatisfy { $0.updatedAt == $0.createdAt && $0.status == .pending } && !isTimed(task)
            && !records.contains { $0.taskID.map(ids.contains) == true }
    }

    /// The same task on a later occurrence: started over, with earlier focus kept but not counted.
    private mutating func move(_ task: WorkTask, to due: Date, rule: Repeat, now: Date, calendar: Calendar) {
        let ids = Set([task.id] + subtasks(of: task).map(\.id))
        let days = Self.days(from: task.due ?? due, to: due, calendar: calendar)
        for index in tasks.indices where ids.contains(tasks[index].id) {
            tasks[index].shift(days, calendar: calendar)
            tasks[index].status = .pending
            tasks[index].completedAt = nil
            tasks[index].countFrom = now
            if tasks[index].id == task.id {
                tasks[index].due = due
                tasks[index].repeats = rule
                tasks[index].repeats?.from = nil
                tasks[index].repeats?.fromLeft = nil
            }
        }
        plan.removeAll { ids.contains($0.taskID) && $0.start > now }
        previousPlan = nil
    }

    private mutating func addNext(of task: WorkTask, due: Date, rule: Repeat, now: Date, calendar: Calendar) {
        let group = [task] + steps(of: task)
        let ids = Dictionary(uniqueKeysWithValues: group.map { ($0.id, Self.nextID($0.id)) })
        guard Set(ids.values).isDisjoint(with: tasks.map(\.id)) else { return }
        let days = Self.days(from: task.due ?? due, to: due, calendar: calendar)
        for old in group {
            guard let id = ids[old.id] else { continue }
            var new = old.copy(id: id, now: now)
            new.shift(days, calendar: calendar)
            new.parentTaskID = old.parentTaskID.flatMap { ids[$0] }
            new.dependencies = Set(old.dependencies.compactMap { ids[$0] })
            if old.id == task.id {
                new.due = due
                new.repeats = rule
                new.repeats?.from = task.id
                new.repeats?.fromLeft = task.repeats?.left
            }
            addTask(new)
        }
    }

    private static func days(from old: Date, to new: Date, calendar: Calendar) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: old), to: calendar.startOfDay(for: new)).day ?? 0
    }

    /// The same on every device, so two phones that finish one occurrence add one task, not two.
    private static func nextID(_ id: UUID) -> UUID {
        var bytes = withUnsafeBytes(of: id.uuid) { Array($0) }
        var carry = 0
        for (index, add) in zip(stride(from: 15, through: 9, by: -1), [0x15, 0x7C, 0x4A, 0x7F, 0xB9, 0x79, 0x37]) {
            let sum = Int(bytes[index]) + add + carry
            bytes[index] = UInt8(sum & 0xFF)
            carry = sum >> 8
        }
        return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }
}

extension WorkTask {
    fileprivate mutating func shift(_ days: Int, calendar: Calendar) {
        due = due.flatMap { calendar.date(byAdding: .day, value: days, to: $0) }
        earliest = earliest.flatMap { calendar.date(byAdding: .day, value: days, to: $0) }
    }
}

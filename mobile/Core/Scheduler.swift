import Foundation

struct SchedulePreview {
    var blocks: [PlanBlock] = []
    var warnings: [String] = []
}

enum Scheduler {
    static let horizonDays = 21

    /// Tasks without a deadline are only planned this many days ahead.
    static let openTaskDays = 7
    /// No block is shorter than this, unless the task has less left.
    static let minimumBlock = 15

    // Earliest-deadline-first with prerequisite urgency propagation (ported from Desktop), plus v1 rules:
    // - daily windows, clipped to the wind-down time
    // - a daily focus budget: the smaller of the pomodoro cap and fillRatio of the day's free time,
    //   minus focus already done or planned that day; today's cap shrinks after a late night
    // - each day is filled in two passes, both in time order: work due by the end of the day, then
    //   everything else, so work starts as early as the windows allow
    // - in the peak, demanding tasks (high energy or output) go first; elsewhere light ones do. This only
    //   reorders tasks of the same urgency tier (due within a week / any deadline / none)
    // - today's 状态条 (ParcelData.mood) overrides that for today: below normal, light ones first all day;
    //   above, demanding ones first all day, and at the top the hardest of them. It also scales today's
    //   budget (MoodLog.budgetFactor)
    // - chores (kind .chore) don't use the focus budget and get no estimate buffer
    // - meals hold their time like fixed events; one not marked yet moves to the present (see Meals)
    // - optional tasks (想做) are planned only in the daily wish window, outside the focus budget, and
    //   only while every deadline still has wishSafetyFactor times its remaining estimate available
    //   (wishesAllowed). A day the window gets one, required work stays out of it; otherwise it is
    //   ordinary time
    // - tasks without a deadline are planned only `openTaskDays` ahead, and while another category
    //   of them is waiting, one category takes at most half of a day's budget, so work alternates
    // - only required tasks with a deadline get a warning when they don't fit; the rest wait quietly
    // - task lengths include the estimate buffer (ParcelData.plannedMinutes)
    // - blocks are one pomodoro (settings.work); a chore is planned in one go
    // - a subtask without a deadline works to its parent's
    // - a 行程单 with a day holds its time like a fixed event, and unfinished tasks in it get no blocks of their own
    // - a repeating task stays on its own day unless it has a 最早开始 (ParcelData.earliest)
    static func generate(_ data: ParcelData, now: Date = .now, calendar: Calendar = .current) -> SchedulePreview {
        let settings = data.settings
        var result = SchedulePreview(blocks: data.plan.filter { $0.start < now })
        let firstDay = calendar.startOfDay(for: now)
        guard let horizon = calendar.date(byAdding: .day, value: horizonDays, to: firstDay) else { return result }
        let fixed = data.allEvents.filter { $0.end > now && $0.start < horizon }.sorted { $0.start < $1.start }
        let inTrips = data.tripTasks(now: now, calendar: calendar)
        for (index, event) in fixed.enumerated() {
            for other in fixed.dropFirst(index + 1).prefix(while: { $0.start < event.end }) {
                result.warnings.append("固定事件重叠：\(event.title) / \(other.title)")
            }
        }

        let groupIDs = Set(data.tasks.compactMap(\.parentTaskID))
        let tasks = data.tasks.filter { !groupIDs.contains($0.id) && data.remaining($0) > 0 && data.isPlanned($0) && inTrips[$0.id] == nil }.map { task in
            var task = task
            task.earliest = data.earliest(of: task, calendar: calendar)
            return task
        }
        var remaining = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, data.remaining($0)) })
        // Real deadlines, even past the horizon, rank ahead of tasks without one.
        // A subtask without its own deadline works to its parent's.
        let due = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, data.due(of: $0)) })
        var urgency = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, due[$0.id].flatMap { $0 } ?? .distantFuture) })
        for _ in tasks {
            var changed = false
            for task in tasks {
                for dependency in task.dependencies {
                    if let old = urgency[dependency], let due = urgency[task.id], due < old {
                        urgency[dependency] = due
                        changed = true
                    }
                }
            }
            if !changed { break }
        }
        let ordered = tasks.sorted { a, b in
            if urgency[a.id] != urgency[b.id] { return urgency[a.id, default: .distantFuture] < urgency[b.id, default: .distantFuture] }
            if a.priority != b.priority { return a.priority > b.priority }
            if a.energy != b.energy {
                if a.energy == settings.preferredEnergy { return true }
                if b.energy == settings.preferredEnergy { return false }
            }
            // Equal otherwise: a project's steps in the order they were dragged into.
            let groupA = (a.parentTaskID ?? a.id).uuidString, groupB = (b.parentTaskID ?? b.id).uuidString
            if groupA != groupB { return groupA < groupB }
            return (a.order ?? .max, a.id.uuidString) < (b.order ?? .max, b.id.uuidString)
        }
        let isOpen = { (task: WorkTask) in urgency[task.id, default: .distantFuture] == .distantFuture }
        var completion = Dictionary(uniqueKeysWithValues: data.tasks.filter { data.remaining($0) == 0 }.map { ($0.id, now) })
            .merging(inTrips) { $1 }
        var lastEnd: [UUID: Date] = [:]
        let fixedIntervals = fixed.map { DateInterval(start: $0.start, end: $0.end) } +
            Meals.busy(data, from: now, to: horizon, now: now, calendar: calendar)
        let wishesAllowed = Self.wishesAllowed(data, now: now, calendar: calendar)
        let mood = data.mood(now: now, calendar: calendar)
        let occupied = fixedIntervals + result.blocks.filter { $0.end > now }.map { DateInterval(start: $0.start, end: $0.end) }
        for block in result.blocks where block.end > now {
            guard let minutes = remaining[block.taskID] else { continue }
            remaining[block.taskID] = max(0, minutes - Int(block.end.timeIntervalSince(now) / 60))
            if remaining[block.taskID] == 0 { completion[block.taskID] = block.end }
        }
        let breakTime = Double(settings.breakMinutes * 60)
        var placed: [DateInterval] = []

        for dayOffset in 0..<horizonDays {
            guard let day = calendar.date(byAdding: .day, value: dayOffset, to: firstDay),
                  let dayEnd = calendar.date(byAdding: .day, value: 1, to: day) else { continue }
            let windows = settings.effectiveWindows.compactMap { window -> DateInterval? in
                guard let start = boundary(window.start, on: day, calendar: calendar),
                      let end = boundary(window.end, on: day, calendar: calendar), start < end else { return nil }
                return DateInterval(start: start, end: end)
            }
            var (fillLeft, capLeft) = dailyBudget(data, windows: windows, fixed: fixedIntervals, planned: result.blocks,
                                                  day: day, dayEnd: dayEnd, now: now, calendar: calendar)
            var budget: Int { min(fillLeft, capLeft) }
            let categoryLimit = max(settings.work, budget / 2)
            var categoryUsed: [String: Int] = [:]
            let key = { (task: WorkTask) in task.category ?? task.id.uuidString }
            // Wish window: optional tasks only, each block as long as the window allows.
            var wishWindow: DateInterval?
            if wishesAllowed, let from = boundary(settings.wishFrom, on: day, calendar: calendar),
               let until = boundary(min(settings.wishUntil, settings.windDown), on: day, calendar: calendar), from < until {
                let window = DateInterval(start: from, end: until)
                let blocked = occupied + placed.map { DateInterval(start: $0.start - breakTime, end: $0.end + breakTime) }
                let slots = blocked.reduce([window]) { slots, block in slots.flatMap { subtract(block, from: $0) } }
                    .compactMap { slot in slot.end > now ? DateInterval(start: max(slot.start, now), end: slot.end) : nil }
                for slot in slots {
                    var cursor = slot.start
                    while cursor < slot.end {
                        let wish = ordered.first { task in
                            task.isOptional == true && remaining[task.id, default: 0] > 0 &&
                            task.dependencies.allSatisfy { completion[$0].map { $0 <= cursor } ?? false } &&
                            (task.earliest ?? now) <= cursor && (due[task.id].flatMap { $0 } ?? horizon) > cursor &&
                            (!isOpen(task) || dayOffset < openTaskDays)
                        }
                        guard let wish else { break }
                        let left = remaining[wish.id, default: 0]
                        let limit = min(slot.end, due[wish.id].flatMap { $0 } ?? horizon)
                        let minutes = min(left, Int(limit.timeIntervalSince(cursor) / 60))
                        guard minutes >= min(minimumBlock, left) else { break }
                        let end = cursor.addingTimeInterval(Double(minutes * 60))
                        result.blocks.append(PlanBlock(taskID: wish.id, start: cursor, end: end))
                        placed.append(DateInterval(start: cursor, end: end))
                        remaining[wish.id, default: 0] -= minutes
                        lastEnd[wish.id] = max(lastEnd[wish.id] ?? end, end)
                        if remaining[wish.id] == 0 { completion[wish.id] = lastEnd[wish.id] }
                        wishWindow = window
                        cursor = end.addingTimeInterval(breakTime)
                    }
                }
            }
            let passes: [(ranges: [DateInterval], dueToday: Bool)] = [
                ([DateInterval(start: day, end: dayEnd)], true),
                ([DateInterval(start: day, end: dayEnd)], false),
            ]
            for pass in passes {
                let blocked = occupied + [wishWindow].compactMap { $0 } +
                    placed.map { DateInterval(start: $0.start - breakTime, end: $0.end + breakTime) }
                let slots = windows.flatMap { window in pass.ranges.compactMap { intersect(window, $0) } }
                    .flatMap { slot in blocked.reduce([slot]) { slots, block in slots.flatMap { subtract(block, from: $0) } } }
                    .compactMap { slot in slot.end > now ? DateInterval(start: max(slot.start, now), end: slot.end) : nil }
                    .sorted { $0.start < $1.start }
                for slot in slots {
                    var cursor = slot.start
                    while cursor < slot.end {
                        let eligible = ordered.filter { task in
                            task.isOptional != true && remaining[task.id, default: 0] > 0 &&
                            task.dependencies.allSatisfy { completion[$0].map { $0 <= cursor } ?? false } &&
                            (due[task.id].flatMap { $0 } ?? horizon) > cursor &&
                            (!pass.dueToday || urgency[task.id, default: .distantFuture] <= dayEnd) &&
                            (!isOpen(task) || dayOffset < openTaskDays)
                        }
                        let openKeys = Set(eligible.filter(isOpen).map(key))
                        // The longest block each task may get here.
                        // One pomodoro per block; a chore is done in one go.
                        func segment(_ task: WorkTask) -> Int {
                            task.kind == .chore ? remaining[task.id, default: 0] : settings.work
                        }
                        func allowance(_ task: WorkTask) -> Int {
                            let left = remaining[task.id, default: 0]
                            let limit = min(slot.end, due[task.id].flatMap { $0 } ?? horizon)
                            // Room: everything but the segment length.
                            var room = min(left, Int(limit.timeIntervalSince(cursor) / 60))
                            if task.kind != .chore {
                                room = min(room, budget)
                                if isOpen(task), openKeys.count > 1 {
                                    room = min(room, categoryLimit - categoryUsed[key(task), default: 0])
                                }
                            }
                            let minutes = min(segment(task), room)
                            // Don't leave a tail shorter than a minimum block: take it now if it fits.
                            if left - minutes > 0 && left - minutes < minimumBlock && room >= left { return left }
                            return minutes
                        }
                        let candidates = eligible.filter { task in
                            (task.earliest ?? now) <= cursor &&
                            allowance(task) >= min(minimumBlock, segment(task), remaining[task.id, default: 0])
                        }
                        // Urgency tiers: due within a week, any deadline, none.
                        let tier = { (task: WorkTask) -> Int in
                            let due = urgency[task.id, default: .distantFuture]
                            if due == .distantFuture { return 2 }
                            return due <= dayEnd.addingTimeInterval(6 * 86400) ? 0 : 1
                        }
                        if let task = pick(candidates, due: { due[$0.id].flatMap { $0 } }, tier: tier, at: cursor, dayEnd: dayEnd,
                                           settings: settings, mood: dayOffset == 0 ? mood : 0,
                                           remaining: { remaining[$0.id, default: 0] }, calendar: calendar) {
                            let minutes = allowance(task)
                            let end = cursor.addingTimeInterval(Double(minutes * 60))
                            result.blocks.append(PlanBlock(taskID: task.id, start: cursor, end: end))
                            placed.append(DateInterval(start: cursor, end: end))
                            remaining[task.id, default: 0] -= minutes
                            if task.kind == .chore {
                                // A chore takes free time, so it shrinks the fill-ratio share, not the cap.
                                fillLeft -= Int(Double(minutes) * settings.fillRatio)
                            } else {
                                fillLeft -= minutes
                                capLeft -= minutes
                                if isOpen(task) { categoryUsed[key(task), default: 0] += minutes }
                            }
                            lastEnd[task.id] = max(lastEnd[task.id] ?? end, end)
                            if remaining[task.id] == 0 { completion[task.id] = lastEnd[task.id] }
                            cursor = end.addingTimeInterval(breakTime)
                        } else if let next = eligible.compactMap(\.earliest).filter({ $0 > cursor && $0 < slot.end }).min() {
                            cursor = next
                        } else {
                            break
                        }
                    }
                }
            }
        }

        for task in ordered where remaining[task.id, default: 0] > 0 {
            guard let deadline = due[task.id].flatMap({ $0 }), task.isOptional != true else { continue }
            let reason: String
            if task.dependencies.contains(where: { completion[$0] == nil }) { reason = "前置任务未排完" }
            else if deadline <= now { reason = "已过截止日期" }
            else if deadline < horizon { reason = "截止前的可用时间不足" }
            else { continue }
            result.warnings.append("\(task.title)：\(reason)，剩余 \(remaining[task.id, default: 0]) 分钟")
        }
        result.blocks.sort { $0.start < $1.start }
        return result
    }

    /// Minutes of focus that may still be planned on `day`, as two limits: fillRatio of the free time
    /// (today: only the time left after `now`) and the pomodoro cap (Int.max when off). Focus already
    /// done or planned that day comes off both. Chores don't count as focus.
    static func dailyBudget(_ data: ParcelData, windows: [DateInterval], fixed: [DateInterval], planned: [PlanBlock],
                            day: Date, dayEnd: Date, now: Date, calendar: Calendar) -> (fill: Int, cap: Int) {
        let settings = data.settings
        let isToday = now >= day && now < dayEnd
        // Chores and optional tasks don't count as focus.
        let chores = Set(data.tasks.filter { $0.kind == .chore || $0.isOptional == true }.map(\.id))
        let ahead = windows.compactMap { $0.end > now ? DateInterval(start: max($0.start, now), end: $0.end) : nil }
        let free = ahead.flatMap { window in
            fixed.reduce([window]) { slots, block in slots.flatMap { subtract(block, from: $0) } }
        }
        let moodFactor = isToday ? MoodLog.budgetFactor(data.mood(now: now, calendar: calendar)) : 1
        let fill = Int(free.reduce(0) { $0 + $1.duration } / 60 * min(max(settings.fillRatio, 0.9), settings.fillRatio * moodFactor))
        var cap = Int.max
        if settings.dailyPomodoroCap > 0 {
            var minutes = Double(settings.dailyPomodoroCap * settings.work)
            if isToday && hadLateNight(data.records, day: day) { minutes *= settings.lateNightFactor }
            if isToday { minutes *= MoodLog.budgetFactor(data.mood(now: now, calendar: calendar)) }
            cap = Int(minutes)
        }
        let recorded = data.records.filter { $0.date >= day && $0.date < dayEnd && !chores.contains($0.taskID ?? UUID()) }
            .reduce(0) { $0 + $1.seconds } / 60
        let alreadyPlanned = planned.filter { $0.start >= day && $0.start < dayEnd && !chores.contains($0.taskID) }
            .reduce(0) { $0 + Int($1.end.timeIntervalSince($1.start) / 60) }
        let used = max(recorded, alreadyPlanned)
        // Today's fill share already counts only the time ahead, so only planned blocks still ahead come off it.
        let plannedAhead = planned.filter { $0.end > now && $0.start >= day && $0.start < dayEnd && !chores.contains($0.taskID) }
            .reduce(0) { $0 + Int($1.end.timeIntervalSince(max($1.start, now)) / 60) }
        return (isToday ? fill - plannedAhead : fill - used, cap == .max ? .max : cap - used)
    }

    /// Any focus overlapping 01:00–05:00 of `day` counts as a late night.
    static func hadLateNight(_ records: [FocusRecord], day: Date) -> Bool {
        let from = day.addingTimeInterval(3600), until = day.addingTimeInterval(5 * 3600)
        return records.contains { record in
            let end = record.endedAt ?? record.date.addingTimeInterval(Double(record.seconds))
            return record.date < until && end > from
        }
    }

    private static func pick(_ all: [WorkTask], due: (WorkTask) -> Date?, tier: (WorkTask) -> Int, at cursor: Date, dayEnd: Date,
                             settings: Settings, mood: Int = 0, remaining: (WorkTask) -> Int = { _ in 0 },
                             calendar: Calendar) -> WorkTask? {
        // Optional tasks only get what required ones leave over.
        let required = all.filter { $0.isOptional != true }
        var candidates = required.isEmpty ? all : required
        // Whatever is due by the end of the day goes first, in deadline order.
        if let urgent = candidates.first(where: { due($0).map { $0 <= dayEnd } ?? false }) { return urgent }
        // Peak preferences only reorder tasks of the most urgent tier: a demanding task without a
        // deadline never takes the peak from one with a deadline.
        if let top = candidates.map(tier).min() { candidates = candidates.filter { tier($0) == top } }
        let parts = calendar.dateComponents([.hour, .minute], from: cursor)
        let demanding = { (task: WorkTask) in task.energy == .high || task.kind == .output }
        if mood < 0 { return candidates.first { !demanding($0) } ?? candidates.first }
        if mood == 1 { return candidates.first(where: demanding) ?? candidates.first }
        if mood > 1 {
            // 把挑战给我: the hardest first: high energy and output, then unfamiliar, then the most left.
            let hardness = { (task: WorkTask) -> Int in
                (task.energy == .high ? 4 : 0) + (task.kind == .output ? 2 : 0) + (task.unfamiliar == true ? 1 : 0)
            }
            return candidates.enumerated().max { a, b in
                (hardness(a.element), remaining(a.element), -a.offset) < (hardness(b.element), remaining(b.element), -b.offset)
            }?.element
        }
        if settings.isPeak(minute: (parts.hour ?? 0) * 60 + (parts.minute ?? 0)) {
            return candidates.first(where: demanding) ?? candidates.first
        }
        return candidates.first { !demanding($0) } ?? candidates.first
    }

    private static func boundary(_ minutes: Int, on day: Date, calendar: Calendar) -> Date? {
        if minutes == 1440 { return calendar.date(byAdding: .day, value: 1, to: day) }
        return calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day)
    }

    private static func intersect(_ a: DateInterval, _ b: DateInterval) -> DateInterval? {
        let start = max(a.start, b.start), end = min(a.end, b.end)
        return start < end ? DateInterval(start: start, end: end) : nil
    }

    private static func subtract(_ block: DateInterval, from slot: DateInterval) -> [DateInterval] {
        guard block.start < slot.end, block.end > slot.start else { return [slot] }
        var result: [DateInterval] = []
        if slot.start < block.start { result.append(DateInterval(start: slot.start, end: block.start)) }
        if block.end < slot.end { result.append(DateInterval(start: block.end, end: slot.end)) }
        return result
    }

    /// How tight the coming weeks are, for coloring the Today card.
    enum Pressure: Equatable { case calm, tight, critical }

    /// Deadline work needed over the time available before each deadline, at most.
    static let tightLoad = 0.7
    static let criticalLoad = 0.9
    /// Titles that mark an exam or similar high-stakes deadline.
    static let examWords = ["考试", "期末", "期中", "测验", "答辩", "exam", "quiz", "midterm", "final"]

    /// - critical: some deadline work (not a chore) doesn't fit (a scheduler warning), the work due by some deadline
    ///   needs at least `criticalLoad` of the focus budget left before it, or an exam is today or tomorrow
    /// - tight: that share is at least `tightLoad`
    /// - calm: otherwise
    /// Only required, non-chore tasks with a deadline (their own or their parent's) in the horizon count.
    static func pressure(_ data: ParcelData, now: Date = .now, calendar: Calendar = .current) -> Pressure {
        let today = calendar.startOfDay(for: now)
        guard let dayAfterTomorrow = calendar.date(byAdding: .day, value: 2, to: today),
              let horizon = calendar.date(byAdding: .day, value: horizonDays, to: today) else { return .calm }
        let isExam = { (title: String) in examWords.contains { title.localizedCaseInsensitiveContains($0) } }
        let examSoon = data.events.contains { $0.end > now && $0.start < dayAfterTomorrow && isExam($0.title) } ||
            data.tasks.contains { task in
                !data.isDone(task) && isExam(task.title) &&
                    data.due(of: task).map { $0 > now && $0 < dayAfterTomorrow } == true
            }
        if examSoon { return .critical }
        // Deadline work that doesn't fit. A late chore isn't a reason to worry about the day.
        let chores = data.tasks.filter { $0.kind == .chore }.map { $0.title + "：" }
        if generate(data, now: now, calendar: calendar).warnings.contains(where: { warning in
            !warning.hasPrefix("固定事件重叠") && !chores.contains { warning.hasPrefix($0) }
        }) {
            return .critical
        }

        let groupIDs = Set(data.tasks.compactMap(\.parentTaskID))
        let inTrips = data.tripTasks(now: now, calendar: calendar)
        let work = data.tasks.compactMap { task -> (due: Date, minutes: Int)? in
            guard !groupIDs.contains(task.id), inTrips[task.id] == nil, task.isOptional != true, task.kind != .chore, data.isPlanned(task),
                  let due = data.due(of: task), due > now, due < horizon else { return nil }
            let minutes = data.remaining(task)
            return minutes > 0 ? (due, minutes) : nil
        }.sorted { $0.due < $1.due }
        guard !work.isEmpty else { return .calm }

        let budgets = focusBudgets(data, now: now, calendar: calendar)
        var load = 0.0
        var needed = 0
        for item in work {
            needed += item.minutes
            // Days that start before the deadline; the deadline's own day counts in full.
            let available = budgets.filter { $0.start < item.due }.reduce(0) { $0 + $1.minutes }
            load = max(load, available == 0 ? .infinity : Double(needed) / Double(available))
        }
        if load >= criticalLoad { return .critical }
        if load >= tightLoad { return .tight }
        return .calm
    }

    /// Focus budget of each day up to the horizon, with nothing planned yet.
    static func focusBudgets(_ data: ParcelData, now: Date, calendar: Calendar) -> [(start: Date, minutes: Int)] {
        let today = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: horizonDays, to: today) ?? today
        let fixed = data.allEvents.map { DateInterval(start: $0.start, end: $0.end) } +
            Meals.busy(data, from: now, to: end, now: now, calendar: calendar)
        var budgets: [(start: Date, minutes: Int)] = []
        for offset in 0..<horizonDays {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                  let dayEnd = calendar.date(byAdding: .day, value: 1, to: day) else { continue }
            let windows = data.settings.effectiveWindows.compactMap { window -> DateInterval? in
                guard let start = boundary(window.start, on: day, calendar: calendar),
                      let end = boundary(window.end, on: day, calendar: calendar), start < end else { return nil }
                return DateInterval(start: start, end: end)
            }
            let (fill, cap) = dailyBudget(data, windows: windows, fixed: fixed, planned: [], day: day, dayEnd: dayEnd,
                                          now: now, calendar: calendar)
            budgets.append((day, max(0, min(fill, cap))))
        }
        return budgets
    }

    /// Optional tasks may have the wish window while deadlines fit `wishSafetyFactor` times over.
    static func wishesAllowed(_ data: ParcelData, now: Date = .now, calendar: Calendar = .current) -> Bool {
        deadlinesFit(data, factor: data.settings.wishSafetyFactor, now: now, calendar: calendar)
    }

    /// Whether, for every deadline in the horizon, the required work due by it (the estimate left, without
    /// the planning buffer) times `factor` fits in the focus budget before it. Chores, open-ended and
    /// optional work don't count.
    static func deadlinesFit(_ data: ParcelData, factor: Double, now: Date = .now, calendar: Calendar = .current) -> Bool {
        let today = calendar.startOfDay(for: now)
        guard let horizon = calendar.date(byAdding: .day, value: horizonDays, to: today) else { return true }
        let groupIDs = Set(data.tasks.compactMap(\.parentTaskID))
        let inTrips = data.tripTasks(now: now, calendar: calendar)
        let work = data.tasks.compactMap { task -> (due: Date, minutes: Int)? in
            guard !groupIDs.contains(task.id), inTrips[task.id] == nil, task.isOptional != true, task.kind != .chore, task.status != .done, data.isPlanned(task),
                  let due = data.due(of: task), due > now, due < horizon else { return nil }
            let left = max(0, task.estimate - data.workedSeconds(for: task) / 60)
            return left > 0 ? (due, left) : nil
        }.sorted { $0.due < $1.due }
        guard !work.isEmpty else { return true }
        let budgets = focusBudgets(data, now: now, calendar: calendar)
        var needed = 0.0
        for item in work {
            needed += Double(item.minutes) * factor
            let available = budgets.filter { $0.start < item.due }.reduce(0) { $0 + $1.minutes }
            if needed > Double(available) { return false }
        }
        return true
    }
}

extension Settings {
    /// Fits sleep and working hours to when the user usually gets up and goes to bed (minutes since midnight).
    /// Work starts an hour after waking at the earliest and stops half an hour before bed.
    mutating func setRhythm(wake: Int, sleep: Int) {
        guard wake != sleep else { return }
        sleepUntil = wake
        sleepFrom = sleep
        let usual = Settings()
        let from = max(usual.availableFrom, wake + 60)
        let until = sleep > from ? min(usual.availableUntil, sleep - 30) : usual.availableUntil
        // Too little left (someone who sleeps through the day): keep the usual hours rather than none.
        guard from + 60 <= until else { return }
        availableFrom = from
        availableUntil = until
    }
}

extension ParcelData {
    /// Meals from before the user had Parcel today: skipped, so the first card isn't one they are "late" for.
    mutating func skipEarlierMeals(now: Date = .now, calendar: Calendar = .current) {
        for item in Meals.items(self, day: Meals.day(of: now, calendar: calendar), now: now, calendar: calendar)
        where item.status == nil && item.scheduled < now {
            setMeal(item.slot.id, day: item.day, .skipped, at: now)
        }
    }

    /// The end of the welcome pages: the user's hours, a first task if they named one, and a plan.
    /// Too late in the day for it: the task is due tomorrow instead.
    mutating func beginPlanning(wake: Int, sleep: Int, title: String, estimate: Int,
                                now: Date = .now, calendar: Calendar = .current) {
        settings.setRhythm(wake: wake, sleep: sleep)
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty {
            let task = WorkTask(title: String(title.prefix(100)), estimate: estimate, due: WorkTask.endOfDay(now, calendar: calendar))
            addTask(task)
            if !Scheduler.generate(self, now: now, calendar: calendar).blocks.contains(where: { $0.taskID == task.id }),
               let index = tasks.firstIndex(where: { $0.id == task.id }) {
                tasks[index].due = calendar.date(byAdding: .day, value: 1, to: WorkTask.endOfDay(now, calendar: calendar))
            }
        }
        plan = Scheduler.generate(self, now: now, calendar: calendar).blocks
    }
}

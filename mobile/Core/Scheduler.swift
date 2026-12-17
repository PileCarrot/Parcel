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
    // - each day is filled in three passes: work due by the end of the day (in time order), then the
    //   peak hours, then the rest of the day, so the budget goes to the peak first
    // - in the peak, demanding tasks (high energy or output) go first; elsewhere light ones do
    // - chores (kind .chore) don't use the focus budget and get no estimate buffer
    // - optional tasks only get what required ones leave over, but while one is waiting, required
    //   work not due that day leaves one pomodoro of the day's budget for it
    // - tasks without a deadline are planned only `openTaskDays` ahead, and while another category
    //   of them is waiting, one category takes at most half of a day's budget, so work alternates
    // - only required tasks with a deadline get a warning when they don't fit; the rest wait quietly
    // - task lengths include the estimate buffer (ParcelData.plannedMinutes)
    static func generate(_ data: ParcelData, now: Date = .now, calendar: Calendar = .current) -> SchedulePreview {
        let settings = data.settings
        var result = SchedulePreview(blocks: data.plan.filter { $0.start < now })
        let firstDay = calendar.startOfDay(for: now)
        guard let horizon = calendar.date(byAdding: .day, value: horizonDays, to: firstDay) else { return result }
        let fixed = data.events.filter { $0.end > now && $0.start < horizon }.sorted { $0.start < $1.start }
        for (index, event) in fixed.enumerated() {
            for other in fixed.dropFirst(index + 1).prefix(while: { $0.start < event.end }) {
                result.warnings.append("固定事件重叠：\(event.title) / \(other.title)")
            }
        }

        let groupIDs = Set(data.tasks.compactMap(\.parentTaskID))
        let tasks = data.tasks.filter { !groupIDs.contains($0.id) && data.remaining($0) > 0 }
        var remaining = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, data.remaining($0)) })
        // Real deadlines, even past the horizon, rank ahead of tasks without one.
        var urgency = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0.due ?? .distantFuture) })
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
            return a.id.uuidString < b.id.uuidString
        }
        let isOpen = { (task: WorkTask) in urgency[task.id, default: .distantFuture] == .distantFuture }
        var completion = Dictionary(uniqueKeysWithValues: data.tasks.filter { data.remaining($0) == 0 }.map { ($0.id, now) })
        var lastEnd: [UUID: Date] = [:]
        let fixedIntervals = fixed.map { DateInterval(start: $0.start, end: $0.end) }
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
            let peakStart = boundary(settings.peakFrom, on: day, calendar: calendar) ?? day
            let peakEnd = boundary(settings.peakUntil, on: day, calendar: calendar) ?? day
            let passes: [(ranges: [DateInterval], dueToday: Bool)] = [
                ([DateInterval(start: day, end: dayEnd)], true),
                ([DateInterval(start: peakStart, end: max(peakStart, peakEnd))], false),
                ([DateInterval(start: day, end: max(day, peakStart)), DateInterval(start: min(peakEnd, dayEnd), end: dayEnd)], false),
            ]
            for pass in passes {
                let blocked = occupied + placed.map { DateInterval(start: $0.start - breakTime, end: $0.end + breakTime) }
                let slots = windows.flatMap { window in pass.ranges.compactMap { intersect(window, $0) } }
                    .flatMap { slot in blocked.reduce([slot]) { slots, block in slots.flatMap { subtract(block, from: $0) } } }
                    .compactMap { slot in slot.end > now ? DateInterval(start: max(slot.start, now), end: slot.end) : nil }
                    .sorted { $0.start < $1.start }
                for slot in slots {
                    var cursor = slot.start
                    while cursor < slot.end {
                        let eligible = ordered.filter { task in
                            remaining[task.id, default: 0] > 0 &&
                            task.dependencies.allSatisfy { completion[$0].map { $0 <= cursor } ?? false } &&
                            (task.due ?? horizon) > cursor &&
                            (!pass.dueToday || urgency[task.id, default: .distantFuture] <= dayEnd) &&
                            (!isOpen(task) || dayOffset < openTaskDays)
                        }
                        let optionalWaiting = eligible.contains { $0.isOptional == true }
                        let openKeys = Set(eligible.filter(isOpen).map(key))
                        // The longest block each task may get here.
                        func allowance(_ task: WorkTask) -> Int {
                            let limit = min(slot.end, task.due ?? horizon)
                            var minutes = min(task.segment, remaining[task.id, default: 0], Int(limit.timeIntervalSince(cursor) / 60))
                            if task.kind == .chore { return minutes }
                            minutes = min(minutes, budget)
                            if isOpen(task), openKeys.count > 1 {
                                minutes = min(minutes, categoryLimit - categoryUsed[key(task), default: 0])
                            }
                            // The first pass never sees optional tasks, so work due today is never cut.
                            if task.isOptional != true && optionalWaiting {
                                minutes = min(minutes, budget - settings.work)
                            }
                            return minutes
                        }
                        let candidates = eligible.filter { task in
                            (task.earliest ?? now) <= cursor &&
                            allowance(task) >= min(minimumBlock, task.segment, remaining[task.id, default: 0])
                        }
                        if let task = pick(candidates, at: cursor, dayEnd: dayEnd, settings: settings, calendar: calendar) {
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
            guard let due = task.due, task.isOptional != true else { continue }
            let reason: String
            if task.dependencies.contains(where: { completion[$0] == nil }) { reason = "前置任务未排完" }
            else if due <= now { reason = "已过截止日期" }
            else if due < horizon { reason = "截止前的可用时间不足" }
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
        let chores = Set(data.tasks.filter { $0.kind == .chore }.map(\.id))
        let ahead = windows.compactMap { $0.end > now ? DateInterval(start: max($0.start, now), end: $0.end) : nil }
        let free = ahead.flatMap { window in
            fixed.reduce([window]) { slots, block in slots.flatMap { subtract(block, from: $0) } }
        }
        let fill = Int(free.reduce(0) { $0 + $1.duration } / 60 * settings.fillRatio)
        var cap = Int.max
        if settings.dailyPomodoroCap > 0 {
            var minutes = Double(settings.dailyPomodoroCap * settings.work)
            if isToday && hadLateNight(data.records, day: day) { minutes *= settings.lateNightFactor }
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

    private static func pick(_ all: [WorkTask], at cursor: Date, dayEnd: Date,
                             settings: Settings, calendar: Calendar) -> WorkTask? {
        // Optional tasks only get what required ones leave over.
        let required = all.filter { $0.isOptional != true }
        let candidates = required.isEmpty ? all : required
        // Whatever is due by the end of the day goes first, in deadline order.
        if let urgent = candidates.first(where: { $0.due.map { $0 <= dayEnd } ?? false }) { return urgent }
        let parts = calendar.dateComponents([.hour, .minute], from: cursor)
        let demanding = { (task: WorkTask) in task.energy == .high || task.kind == .output }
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
}

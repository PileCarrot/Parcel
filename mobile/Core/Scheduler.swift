import Foundation

struct SchedulePreview {
    var blocks: [PlanBlock] = []
    var warnings: [String] = []
}

enum Scheduler {
    static let horizonDays = 21

    // Earliest-deadline-first with prerequisite urgency propagation (ported from Desktop), plus v1 rules:
    // - daily windows, clipped to the wind-down time
    // - a daily budget: the smaller of the pomodoro cap and fillRatio of the day's free time,
    //   minus focus already done or planned that day; today's cap shrinks after a late night
    // - demanding tasks (high energy or output) go to peak hours, unless due by the end of the day
    // - only required tasks with a deadline get a warning when they don't fit; the rest wait quietly
    // - optional tasks come after required ones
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
        var completion = Dictionary(uniqueKeysWithValues: data.tasks.filter { data.remaining($0) == 0 }.map { ($0.id, now) })
        let fixedIntervals = fixed.map { DateInterval(start: $0.start, end: $0.end) }
        let occupied = fixedIntervals + result.blocks.filter { $0.end > now }.map { DateInterval(start: $0.start, end: $0.end) }
        for block in result.blocks where block.end > now {
            guard let minutes = remaining[block.taskID] else { continue }
            remaining[block.taskID] = max(0, minutes - Int(block.end.timeIntervalSince(now) / 60))
            if remaining[block.taskID] == 0 { completion[block.taskID] = block.end }
        }

        var nextStart = now
        for dayOffset in 0..<horizonDays {
            guard let day = calendar.date(byAdding: .day, value: dayOffset, to: firstDay),
                  let dayEnd = calendar.date(byAdding: .day, value: 1, to: day) else { continue }
            let windows = settings.effectiveWindows.compactMap { window -> DateInterval? in
                guard let start = boundary(window.start, on: day, calendar: calendar),
                      let end = boundary(window.end, on: day, calendar: calendar), start < end else { return nil }
                return DateInterval(start: start, end: end)
            }
            var budget = dailyBudget(data, windows: windows, fixed: fixedIntervals, planned: result.blocks,
                                     day: day, dayEnd: dayEnd, isToday: dayOffset == 0, calendar: calendar)
            guard budget > 0 else { continue }
            let availability = windows.flatMap { window in
                occupied.reduce([window]) { slots, block in slots.flatMap { subtract(block, from: $0) } }
            }
            for slot in availability where budget > 0 {
                var cursor = max(slot.start, nextStart)
                while cursor < slot.end && budget > 0 {
                    let eligible = ordered.filter { task in
                        remaining[task.id, default: 0] > 0 &&
                        task.dependencies.allSatisfy { completion[$0].map { $0 <= cursor } ?? false } &&
                        (task.due ?? horizon) > cursor
                    }
                    let candidates = eligible.filter {
                        ($0.earliest ?? now) <= cursor && min(slot.end, $0.due ?? horizon).timeIntervalSince(cursor) >= 60
                    }
                    if let task = pick(candidates, at: cursor, dayEnd: dayEnd, settings: settings, calendar: calendar) {
                        let limit = min(slot.end, task.due ?? horizon)
                        let left = remaining[task.id, default: 0]
                        let minutes = min(task.segment, left, Int(limit.timeIntervalSince(cursor) / 60), budget)
                        // Don't leave a sliver of budget as a uselessly short block.
                        if minutes < min(5, left) { budget = 0; break }
                        let end = cursor.addingTimeInterval(Double(minutes * 60))
                        result.blocks.append(PlanBlock(taskID: task.id, start: cursor, end: end))
                        remaining[task.id, default: 0] -= minutes
                        budget -= minutes
                        if remaining[task.id] == 0 { completion[task.id] = end }
                        nextStart = end.addingTimeInterval(Double(settings.breakMinutes * 60))
                        cursor = nextStart
                    } else if let next = eligible.compactMap(\.earliest).filter({ $0 > cursor && $0 < slot.end }).min() {
                        cursor = next
                    } else {
                        break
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

    /// Minutes of focus that may still be planned on `day`.
    static func dailyBudget(_ data: ParcelData, windows: [DateInterval], fixed: [DateInterval], planned: [PlanBlock],
                            day: Date, dayEnd: Date, isToday: Bool, calendar: Calendar) -> Int {
        let settings = data.settings
        let free = windows.flatMap { window in
            fixed.reduce([window]) { slots, block in slots.flatMap { subtract(block, from: $0) } }
        }
        var budget = Int(free.reduce(0) { $0 + $1.duration } / 60 * settings.fillRatio)
        if settings.dailyPomodoroCap > 0 {
            var cap = Double(settings.dailyPomodoroCap * settings.work)
            if isToday && hadLateNight(data.records, day: day) { cap *= settings.lateNightFactor }
            budget = min(budget, Int(cap))
        }
        let recorded = data.records.filter { $0.date >= day && $0.date < dayEnd }.reduce(0) { $0 + $1.seconds } / 60
        let alreadyPlanned = planned.filter { $0.start >= day && $0.start < dayEnd }
            .reduce(0) { $0 + Int($1.end.timeIntervalSince($1.start) / 60) }
        return budget - max(recorded, alreadyPlanned)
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

    private static func subtract(_ block: DateInterval, from slot: DateInterval) -> [DateInterval] {
        guard block.start < slot.end, block.end > slot.start else { return [slot] }
        var result: [DateInterval] = []
        if slot.start < block.start { result.append(DateInterval(start: slot.start, end: block.start)) }
        if block.end < slot.end { result.append(DateInterval(start: block.end, end: slot.end)) }
        return result
    }
}

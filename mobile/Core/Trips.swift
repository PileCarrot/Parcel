import Foundation

/// 行程单: a day out as a line of stops. It is kept on a first-level task (`WorkTask.trip`), so it has a 大类, a place
/// in the list and syncs like one. Without a day it is only an idea; with one it holds its time in the calendar.
struct Trip: Codable, Equatable {
    static let stopLimit = 50
    /// Nil until the user decides when to go.
    var day: Date?
    /// When it sets off, in minutes since midnight.
    var start = 10 * 60
    var stops: [TripStop] = []

    var minutes: Int { rows.last.map { $0.to - start } ?? 0 }

    /// A stop with the times it gets: each follows the one before. One at a fixed time leaves a gap before it when
    /// there is time to spare, and starts late when there isn't.
    struct Row: Identifiable, Equatable {
        var stop: TripStop
        /// Minutes since midnight; past 1440 is after midnight.
        var from: Int
        var to: Int
        var gap = 0
        var late = 0
        var id: UUID { stop.id }
    }

    var rows: [Row] {
        var now = start
        return stops.map { stop in
            var row = Row(stop: stop, from: now, to: now)
            if let at = stop.at {
                row.gap = max(0, at - now)
                row.late = max(0, now - at)
                row.from = max(now, at)
            }
            row.to = row.from + max(1, stop.minutes)
            now = row.to
            return row
        }
    }

    /// Adds a stop at the end, or, when it has a fixed time, in front of the first one that starts later.
    mutating func add(_ stop: TripStop) {
        let index = stop.at.flatMap { at in rows.firstIndex { $0.from >= at } } ?? stops.count
        stops.insert(stop, at: index)
    }

    static func clock(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60 % 24, minutes % 60) }

    static func length(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) 分钟" }
        return "\(minutes / 60) 小时" + (minutes % 60 == 0 ? "" : " \(minutes % 60) 分")
    }
}

struct TripStop: Codable, Equatable, Identifiable {
    static let titleLimit = 100, notesLimit = 500
    var id = UUID()
    var title: String
    var minutes = 30
    /// A fixed time (a booking, meeting someone), in minutes since midnight.
    var at: Int?
    var notes: String?
    /// A stop taken from a task is done when that task is; this is kept as well, in case the task gets deleted.
    var doneAt: Date?
    var taskID: UUID?

    private static let digits: [Character: Double] = ["一": 1, "两": 2, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
    private static let number = #"(\d+(?:\.\d+)?|十[一二]?|[一两二三四五六七八九])"#

    private static func value(_ text: String) -> Double {
        if text.hasPrefix("十") { return 10 + (text.dropFirst().first.flatMap { digits[$0] } ?? 0) }
        return text.first.flatMap { digits[$0] } ?? Double(text) ?? 0
    }

    /// One stop as typed: 「午饭 45分钟」, 「下午三点喝咖啡」. Nil when there is nothing in it.
    init?(typed text: String) {
        var rest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rest.isEmpty else { return nil }
        let whole = rest
        /// Takes the first match out of the text and gives its groups.
        func take(_ pattern: String) -> [String?]? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)),
                  let range = Range(match.range, in: rest) else { return nil }
            let groups = (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: rest).map { String(rest[$0]) } }
            rest.replaceSubrange(range, with: " ")
            return groups
        }
        var length = 0.0
        if let match = take(Self.number + #"\s*个半(?:小时|钟头)"#) { length = Self.value(match[1] ?? "") * 60 + 30 }
        else if take(#"半个?(?:小时|钟头)"#) != nil { length = 30 }
        else {
            if let match = take(Self.number + #"\s*个?(?:小时|钟头)"#) { length = Self.value(match[1] ?? "") * 60 }
            if let match = take(#"(\d+)\s*分钟?"#) { length += Double(match[1] ?? "") ?? 0 }
        }
        if let match = take(#"(?<!\d)([01]?\d|2[0-3])[:：]([0-5]\d)(?!\d)"#) {
            at = (Int(match[1] ?? "") ?? 0) * 60 + (Int(match[2] ?? "") ?? 0)
        } else if let match = take(#"(早上|上午|中午|下午|晚上)?\s*(?<![早晚快慢多少有])"# + Self.number + #"\s*点(?!心|菜|餐|单|东西|点|儿)(半)?"#) {
            var hour = Int(Self.value(match[2] ?? ""))
            let part = match[1] ?? ""
            if hour < 12, ["下午", "晚上"].contains(part) || part == "中午" && hour < 3 { hour += 12 }
            if hour < 24 { at = hour * 60 + (match[3] == nil ? 0 : 30) }
        }
        rest = rest.replacingOccurrences(of: #"^\s*(?:(?:我)?(?:想|要)?先|最后|之后|接着|然后|再|我想|我要|还要)+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"大概|大约|左右|差不多|预计"#, with: "", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        title = String((rest.isEmpty ? whole : rest).prefix(Self.titleLimit))
        minutes = min(1440, max(5, length > 0 ? Int(length) : 30))
    }

    init(title: String, minutes: Int = 30, at: Int? = nil, notes: String? = nil, taskID: UUID? = nil) {
        (self.title, self.minutes, self.at, self.notes, self.taskID) = (title, minutes, at, notes, taskID)
    }

    /// Several stops from a few sentences, cut where they pause: what is left when the AI can't be used.
    static func split(_ text: String) -> [TripStop] {
        let marked = text.replacingOccurrences(of: #"然后|接着"#, with: "\n", options: .regularExpression)
        let breaks: Set<Character> = ["，", ",", "；", ";", "。", "！", "!"]
        return marked.split { $0.isNewline || breaks.contains($0) }
            .compactMap { TripStop(typed: String($0)) }.prefix(Trip.stopLimit).map { $0 }
    }

    /// The gateway's stops. Empty when there was nothing to do in the text.
    static func stops(fromAI data: Data) throws -> [TripStop] {
        struct Answer: Decodable {
            struct Stop: Decodable { let title: String; let minutes: Int; let at: String?; let note: String? }
            let stops: [Stop]
        }
        guard let stops = try? JSONDecoder().decode(Answer.self, from: data).stops, stops.count <= Trip.stopLimit else { throw AIError.invalidDraft }
        return try stops.map { stop in
            let title = stop.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let clock = try stop.at.map { text -> Int in
                let parts = text.split(separator: ":").compactMap { Int($0) }
                guard parts.count == 2, (0..<24).contains(parts[0]), (0..<60).contains(parts[1]) else { throw AIError.invalidDraft }
                return parts[0] * 60 + parts[1]
            }
            guard !title.isEmpty, (1...1440).contains(stop.minutes) else { throw AIError.invalidDraft }
            let note = stop.note?.trimmingCharacters(in: .whitespacesAndNewlines)
            return TripStop(title: String(title.prefix(titleLimit)), minutes: stop.minutes, at: clock,
                            notes: note?.isEmpty == false ? String(note!.prefix(notesLimit)) : nil)
        }
    }
}

extension ParcelData {
    /// Whether every trip can be shown and planned around.
    var tripsAreValid: Bool {
        tasks.compactMap(\.trip).allSatisfy { trip in
            (0..<1440).contains(trip.start) && trip.stops.count <= Trip.stopLimit && Set(trip.stops.map(\.id)).count == trip.stops.count
                && trip.stops.allSatisfy { stop in
                    !stop.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (1...1440).contains(stop.minutes)
                        && stop.at.map((0..<1440).contains) != false
                }
        }
    }

    func isDone(_ stop: TripStop) -> Bool {
        tasks.first { $0.id == stop.taskID }.map { isDone($0) } ?? (stop.doneAt != nil)
    }

    /// Fixed events, and the trips that have a day, as the events they amount to (with the trip's own ID).
    var allEvents: [FixedEvent] { events + tripEvents() }

    func tripEvents(calendar: Calendar = .current) -> [FixedEvent] {
        tasks.compactMap { task in
            guard let trip = task.trip, let time = Self.time(of: trip, calendar: calendar) else { return nil }
            // One that is over has nothing left to remind of.
            return FixedEvent(createdAt: task.createdAt, updatedAt: task.createdAt, id: task.id, title: task.title, start: time.start, end: time.end,
                              reminders: task.status == .done ? [] : nil)
        }
    }

    /// Nil without a day or stops.
    static func time(of trip: Trip, calendar: Calendar = .current) -> DateInterval? {
        guard let day = trip.day, !trip.stops.isEmpty, (0..<1440).contains(trip.start),
              let start = calendar.date(bySettingHour: trip.start / 60, minute: trip.start % 60, second: 0, of: day) else { return nil }
        return DateInterval(start: start, duration: Double(trip.minutes * 60))
    }

    /// Unfinished tasks that a trip ahead takes care of, and when: they get no time of their own.
    func tripTasks(now: Date, calendar: Calendar = .current) -> [UUID: Date] {
        var result: [UUID: Date] = [:]
        for task in tasks where task.status != .done {
            guard let trip = task.trip, let time = Self.time(of: trip, calendar: calendar), time.end > now else { continue }
            for row in trip.rows {
                guard let id = row.stop.taskID, !isDone(row.stop) else { continue }
                result[id] = time.start.addingTimeInterval(Double((row.to - trip.start) * 60))
            }
        }
        return result
    }

    /// What can go into a trip: unfinished tasks, and for a project its steps. Not habits, which are never finished.
    func tripCandidates(for trip: Trip, now: Date = .now, calendar: Calendar = .current) -> [WorkTask] {
        let taken = Set(trip.stops.compactMap(\.taskID)), projects = Set(tasks.compactMap(\.parentTaskID))
        return tasks.filter { task in
            task.trip == nil && !taken.contains(task.id) && !projects.contains(task.id) && !isDone(task) && !isDone(root(of: task))
                && !type(of: task).repeats && !isWaiting(task, now: now, calendar: calendar)
        }
    }

    /// Adds a trip or saves changes to one. True when work already planned was in its way: it needs planning again.
    mutating func saveTrip(_ task: WorkTask, now: Date = .now, calendar: Calendar = .current) -> Bool {
        guard task.trip != nil else { return false }
        if let index = tasks.firstIndex(where: { $0.id == task.id }) { tasks[index] = task } else { tasks.append(task) }
        tidyTrips(calendar: calendar)
        guard let trip = tasks.first(where: { $0.id == task.id })?.trip, let time = Self.time(of: trip, calendar: calendar) else { return false }
        let inside = tripTasks(now: now, calendar: calendar)
        return plan.contains { $0.end > now && ($0.start < time.end && $0.end > time.start || inside[$0.taskID] != nil) }
    }

    /// Ticks a stop on or off, and the task it was taken from with it.
    mutating func setStop(_ id: UUID, in tripID: UUID, done: Bool, at now: Date = .now) {
        guard let index = tasks.firstIndex(where: { $0.id == tripID }),
              let place = tasks[index].trip?.stops.firstIndex(where: { $0.id == id }) else { return }
        tasks[index].trip?.stops[place].doneAt = done ? now : nil
        if let task = tasks[index].trip?.stops[place].taskID, tasks.contains(where: { $0.id == task }) { setDone(task, done, at: now) }
        tidyTrips(at: now)
    }

    /// A trip is as done as its stops: finishing it ticks them all, and 恢复 opens the last one again.
    mutating func settleStops(of id: UUID, done: Bool, at now: Date) {
        guard let stops = tasks.first(where: { $0.id == id })?.trip?.stops else { return }
        if done { for stop in stops where !isDone(stop) { setStop(stop.id, in: id, done: true, at: now) } }
        else if let last = stops.last, stops.allSatisfy({ isDone($0) }) { setStop(last.id, in: id, done: false, at: now) }
    }

    /// Keeps what a trip's task says about itself in step with its stops. Runs on every change.
    mutating func tidyTrips(at now: Date = .now, calendar: Calendar = .current) {
        let trips = Set(tasks.filter { $0.trip != nil }.map(\.id))
        guard !trips.isEmpty else { return }
        for index in tasks.indices {
            if let parent = tasks[index].parentTaskID, trips.contains(parent) { tasks[index].parentTaskID = nil }
            guard var trip = tasks[index].trip else { continue }
            // 小P moves a trip like any task, by its deadline.
            if let due = tasks[index].due { trip.day = calendar.startOfDay(for: due) }
            (tasks[index].due, tasks[index].earliest, tasks[index].repeats, tasks[index].parentTaskID) = (nil, nil, nil, nil)
            tasks[index].kind = .chore
            tasks[index].estimate = min(10100, max(1, trip.minutes))
            for place in trip.stops.indices {
                guard let task = tasks.first(where: { $0.id == trip.stops[place].taskID }) else { continue }
                trip.stops[place].doneAt = isDone(task) ? trip.stops[place].doneAt ?? doneAt(task) ?? now : nil
            }
            if tasks[index].trip != trip { tasks[index].trip = trip }
            guard !trip.stops.isEmpty else { continue }
            let done = trip.stops.allSatisfy { isDone($0) }
            if done != (tasks[index].status == .done) {
                (tasks[index].status, tasks[index].completedAt) = done ? (.done, now) : (.pending, nil)
            }
        }
    }
}

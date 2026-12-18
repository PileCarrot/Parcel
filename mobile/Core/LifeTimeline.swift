import Foundation

/// Read-only timeline projection. No attributes, notes, user ID or session data in list rows.
/// A future client should request only these columns and keep the raw timestamp for pagination.
struct LifeSummary: Decodable, Equatable, Identifiable {
    let id: UUID
    let category: String
    let occurredAt: Date
    let endedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, category, occurredAt = "occurred_at", endedAt = "ended_at"
    }

    static func decodePage(_ data: Data) throws -> [Self] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            let format = ISO8601DateFormatter()
            if value.contains(".") { format.formatOptions.insert(.withFractionalSeconds) }
            guard let date = format.date(from: value) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid event time")
            }
            return date
        }
        return try decoder.decode([Self].self, from: data)
    }
}

struct LogEntry: Identifiable, Equatable {
    enum Kind: Equatable {
        case taskCompleted, focus, life(String)
    }
    let id: String
    let kind: Kind
    let start: Date
    let end: Date?
}

extension ParcelData {
    /// Merge in memory for the current account only. No upload, backups or scheduling side effects.
    func timeline(from: Date, to: Date, life: [LifeSummary] = [], calendar: Calendar = .current) -> [LogEntry] {
        guard from < to else { return [] }
        var items: [LogEntry] = []
        for task in tasks where task.status == .done {
            if let date = task.completedAt {
                items.append(LogEntry(id:"task/\(task.id)",kind:.taskCompleted,start:date,end:nil))
            }
        }
        for focus in records {
            let end = focus.endedAt ?? focus.date.addingTimeInterval(Double(focus.seconds))
            items.append(LogEntry(id:"focus/\(focus.id)",kind:.focus,start:focus.date,end:end))
        }
        var events: [UUID: LifeSummary] = [:]
        for meal in mealLogs ?? [] where meal.status == .eaten {
            events[meal.id] = LifeSummary(id:meal.id,category:"meal",occurredAt:meal.at,endedAt:nil)
        }
        for wake in wakes ?? [] {
            events[wake.id] = LifeSummary(id:wake.id,category:"wake",occurredAt:wake.at,endedAt:nil)
        }
        for night in nights ?? [] {
            // Match Sleep.entries without turning its estimated eight hours into a fact.
            let next = calendar.date(byAdding:.day,value:1,to:night.day)
            let wake = wakes?.first {
                $0.day == next && $0.at > night.bedtime && $0.at.timeIntervalSince(night.bedtime) < 16 * 3600
            }
            events[night.id] = LifeSummary(id:night.id,category:"sleep",occurredAt:night.bedtime,endedAt:wake?.at)
        }
        for event in life { events[event.id] = event }
        for event in events.values {
            items.append(LogEntry(id:"life/\(event.id)",kind:.life(event.category),
                                  start:event.occurredAt,end:event.endedAt))
        }
        return items.filter { $0.start < to && ($0.start >= from || ($0.end ?? $0.start) > from) }
            .sorted { $0.start == $1.start ? $0.id < $1.id : $0.start > $1.start }
    }
}

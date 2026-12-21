import Foundation
import SwiftUI
#if canImport(AlarmKit)
import AlarmKit
#endif

/// Alarms for fixed events marked 闹钟. AlarmKit (iOS 26.1 and later) rings like the Clock app, even in silent
/// mode. Older systems get a notification at the start instead (see `ParcelStore.updateEventAlerts`).
enum EventAlarms {
    static var available: Bool {
        if #available(iOS 26.1, *) { return true }
        return false
    }

    /// Replaces this app's alarms with `events`. Returns false when the user has not allowed alarms.
    static func sync(_ events: [FixedEvent]) async -> Bool {
        #if canImport(AlarmKit)
        if #available(iOS 26.1, *) { return await Modern.sync(events) }
        #endif
        return false
    }
}

#if canImport(AlarmKit)
@available(iOS 26.1, *)
private struct EventAlarmData: AlarmMetadata {}

@available(iOS 26.1, *)
private enum Modern {
    static func sync(_ events: [FixedEvent]) async -> Bool {
        let manager = AlarmManager.shared
        let wanted = Dictionary(uniqueKeysWithValues: events.map { ($0.id, $0) })
        for alarm in (try? manager.alarms) ?? [] where wanted[alarm.id] == nil {
            try? manager.cancel(id: alarm.id)
        }
        guard !events.isEmpty else { return true }
        var state = manager.authorizationState
        if state == .notDetermined { state = (try? await manager.requestAuthorization()) ?? .denied }
        guard state == .authorized else { return false }
        for event in events {
            // Rescheduling the same id moves it if the time changed.
            try? manager.cancel(id: event.id)
            let alert = AlarmPresentation.Alert(title: LocalizedStringResource(stringLiteral: event.title))
            let attributes = AlarmAttributes<EventAlarmData>(presentation: AlarmPresentation(alert: alert), tintColor: .mint)
            let configuration = AlarmManager.AlarmConfiguration<EventAlarmData>.alarm(schedule: .fixed(event.start), attributes: attributes)
            _ = try? await manager.schedule(id: event.id, configuration: configuration)
        }
        return true
    }
}
#endif

import AppIntents
import Foundation

/// Siri and Shortcuts: add a fixed event or a task without opening the app. Siri asks for what is missing
/// ("什么事？" "几点？") and understands dates like 「明天晚上十点」 itself.
struct AddEventIntent: AppIntent {
    static let title: LocalizedStringResource = "加固定事件"
    static let description = IntentDescription("在 Parcel 里加一个有固定时间的事，默认提前 15 和 5 分钟提醒。")

    @Parameter(title: "事项", requestValueDialog: "什么事？")
    var name: String

    @Parameter(title: "开始时间", requestValueDialog: "几点开始？")
    var start: Date

    @Parameter(title: "时长（分钟）", default: 30, inclusiveRange: (5, 1440))
    var minutes: Int

    static var parameterSummary: some ParameterSummary {
        Summary("\(\.$start) 加「\(\.$name)」") { \.$minutes }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw ParcelIntentError.empty }
        let event = FixedEvent(title: String(title.prefix(100)), start: start, end: start.addingTimeInterval(Double(minutes * 60)))
        let store = ParcelStore.shared
        guard store.change(source: .user, { $0.events.append(event); $0.previousPlan = nil }) else {
            throw ParcelIntentError.failed(store.error)
        }
        let when = start.formatted(.dateTime.month().day().weekday().hour().minute().locale(Locale(identifier: "zh_CN")))
        return .result(dialog: "好了，\(when)「\(event.title)」，会提前 15 和 5 分钟提醒你。")
    }
}

struct AddTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "加任务"
    static let description = IntentDescription("在 Parcel 里加一个待办，交给自动排程。")

    @Parameter(title: "任务", requestValueDialog: "要加什么任务？")
    var name: String

    @Parameter(title: "番茄数", default: 1, inclusiveRange: (1, 20))
    var pomodoros: Int

    static var parameterSummary: some ParameterSummary {
        Summary("加任务「\(\.$name)」") { \.$pomodoros }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw ParcelIntentError.empty }
        let store = ParcelStore.shared
        var task = WorkTask(title: String(title.prefix(100)))
        task.estimate = pomodoros * store.data.settings.work
        guard store.change(source: .user, { $0.addTask(task); $0.previousPlan = nil }) else {
            throw ParcelIntentError.failed(store.error)
        }
        return .result(dialog: "加好了：「\(task.title)」，在「待分类」里，打开 Parcel 可以改。")
    }
}

enum ParcelIntentError: Error, CustomLocalizedStringResourceConvertible {
    case empty
    case failed(String?)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .empty: "没听到要加什么。"
        case .failed(let reason): LocalizedStringResource(stringLiteral: reason ?? "没能保存，打开 Parcel 看看。")
        }
    }
}

/// The phrases Siri listens for. Each must name the app; the Chinese ones are in AppShortcuts.xcstrings.
struct ParcelShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AddEventIntent(), phrases: [
            "Add a fixed event in \(.applicationName)",
            "Add an event to \(.applicationName)",
            "Schedule something in \(.applicationName)",
        ], shortTitle: "加固定事件", systemImageName: "calendar.badge.plus")
        AppShortcut(intent: AddTaskIntent(), phrases: [
            "Add a task in \(.applicationName)",
            "Add a to-do to \(.applicationName)",
        ], shortTitle: "加任务", systemImageName: "checklist")
    }
}

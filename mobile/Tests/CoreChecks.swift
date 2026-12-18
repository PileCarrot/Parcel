import Foundation

@main
struct CoreChecks {
    static func main() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var session = FocusSession(title: "测试", mode: .work, created: start,
                                   total: 1800, runningSince: start)
        session.pause(at: start.addingTimeInterval(300))
        precondition(session.elapsed(at: start.addingTimeInterval(900)) == 300)
        session.runningSince = start.addingTimeInterval(900)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.startOfDay(for: start).addingTimeInterval(9 * 3600)
        let first = WorkTask(title: "准备")
        let second = WorkTask(title: "交付", estimate: 30, due: now.addingTimeInterval(4 * 3600),
                              dependencies: [first.id])
        let fixed = FixedEvent(title: "会议", start: now.addingTimeInterval(30 * 60),
                               end: now.addingTimeInterval(60 * 60))
        var data = ParcelData(tasks: [second, first], events: [fixed], active: session)
        var progress = data
        progress.records = [FocusRecord(taskID: first.id, seconds: 60)]
        precondition(progress.pomodoroCount(for: first) == "0")
        progress.records.append(FocusRecord(taskID: first.id, seconds: 120))
        precondition(progress.pomodoroCount(for: first) == "0.1")
        progress.records.append(FocusRecord(taskID: first.id, seconds: 1320))
        precondition(progress.pomodoroCount(for: first) == "1")
        let preview = Scheduler.generate(data, now: now, calendar: calendar)
        let firstBlocks = preview.blocks.filter { $0.taskID == first.id }
        let secondBlocks = preview.blocks.filter { $0.taskID == second.id }
        precondition(firstBlocks.count == 4 && secondBlocks.count == 1)
        precondition(preview.warnings.isEmpty)
        precondition(preview.blocks.allSatisfy { $0.end <= fixed.start || $0.start >= fixed.end })
        precondition(firstBlocks.last!.end <= secondBlocks[0].start && secondBlocks[0].end <= second.due!)
        data.previousPlan = data.plan
        data.plan = preview.blocks
        let restored = try ParcelData.decode(data.encoded())
        precondition(restored.tasks.allSatisfy { $0.category == TaskCategory.selfManagement })
        data.tasks[0].category = TaskCategory.coursework
        data.tasks[1].category = "自定义分类"
        let categorized = try ParcelData.decode(data.encoded())
        precondition(categorized == data)
        precondition(restored.active?.elapsed(at: start.addingTimeInterval(2500)) == 1800)

        data.events.append(FixedEvent(title: "课程", start: fixed.start, end: fixed.end))
        precondition(Scheduler.generate(data, now: now, calendar: calendar).warnings.contains { $0.contains("固定事件重叠") })
        data.tasks[0].due = now.addingTimeInterval(60)
        precondition(Scheduler.generate(data, now: now, calendar: calendar).blocks.allSatisfy { $0.taskID != second.id })
        data.tasks[1].dependencies = [second.id]
        do {
            try data.validate()
            preconditionFailure("循环依赖应被拒绝")
        } catch DataError.invalid { }
        data = restored
        data.version = 2
        do {
            _ = try ParcelData.decode(data.encoded())
            preconditionFailure("未知备份版本应被拒绝")
        } catch DataError.invalid { }
        print("Core checks passed")
    }
}

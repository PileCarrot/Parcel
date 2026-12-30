import Foundation

@main
struct CoreChecks {
    static func checkTimeline() throws {
        var cal = Calendar(identifier:.gregorian)
        cal.timeZone = TimeZone(secondsFromGMT:0)!
        let midnight = ISO8601DateFormatter().date(from:"2026-01-02T00:00:00Z")!
        let day = Meals.day(of:midnight,calendar:cal)
        let wake = midnight.addingTimeInterval(7 * 3600)
        var data = ParcelData()
        data.sayGoodnight(at:midnight.addingTimeInterval(-3600),calendar:cal)
        let night = data.timeline(from:day,to:midnight,calendar:cal)
        precondition(night.count == 1 && night.first?.end == nil)
        data.recordWake(wake,day:Meals.day(of:wake,calendar:cal))
        let meal = MealLog(slotID:UUID(),day:day,status:.eaten,at:wake)
        data.mealLogs = [meal, MealLog(slotID:UUID(),day:day,status:.skipped,at:wake)]
        data.records = [FocusRecord(date:wake)]
        data.tasks = [WorkTask(status:.done,completedAt:wake),WorkTask()]
        let events = try LifeSummary.decodePage(Data("""
        [{"id":"\(meal.id)","category":"meal","occurred_at":"2026-01-02T07:00:00+00:00","ended_at":null},
         {"id":"\(UUID())","category":"water","occurred_at":"2026-01-02T07:01:00.123456Z"}]
        """.utf8))
        let before = data
        let rows = data.timeline(from:midnight,to:wake.addingTimeInterval(3600),life:events,calendar:cal)
        precondition(rows.count == 6 && Set(rows.map(\.id)).count == 6)
        precondition(rows.first?.kind == .life("water") && rows.last?.kind == .life("sleep"))
        precondition(rows.last?.end == wake && rows.filter { $0.kind == .life("meal") }.count == 1)
        precondition(rows == data.timeline(from:midnight,to:wake.addingTimeInterval(3600),life:events.reversed(),calendar:cal))
        precondition(data.timeline(from:midnight,to:wake,calendar:cal).count == 1)
        precondition(data.timeline(from:wake,to:wake.addingTimeInterval(1),calendar:cal).count == 4)
        precondition(data == before)
    }

    static func checkTrips() throws {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now), day = cal.date(byAdding: .day, value: 3, to: today)!
        func at(_ hour: Int, _ minute: Int = 0) -> Date { cal.date(bySettingHour: hour, minute: minute, second: 0, of: day)! }

        // Times follow from the stops: a gap before a fixed time, late when it can't be made.
        var trip = Trip(start: 600, stops: [TripStop(title: "博物馆", minutes: 90), TripStop(title: "午饭", minutes: 60, at: 780), TripStop(title: "看展", at: 810)])
        precondition(trip.rows.map(\.from) == [600, 780, 840] && trip.rows.map(\.gap) == [0, 90, 0] && trip.rows.map(\.late) == [0, 0, 30])
        precondition(trip.minutes == 270 && Trip().minutes == 0)
        trip.add(TripStop(title: "买票", at: 700)); trip.add(TripStop(title: "回家"))
        precondition(trip.stops.map(\.title) == ["博物馆", "买票", "午饭", "看展", "回家"])

        // Typed stops.
        func typed(_ text: String) -> String? { TripStop(typed: text).map { "\($0.title)|\($0.minutes)|\($0.at.map(Trip.clock) ?? "-")" } }
        precondition(typed("午饭 45分钟") == "午饭|45|-" && typed("  ") == nil && typed("散步") == "散步|30|-")
        precondition(typed("喝咖啡 1个半小时 下午三点半") == "喝咖啡|90|15:30" && typed("先去博物馆大概两个小时") == "去博物馆|120|-")
        precondition(typed("12:30 吃饭") == "吃饭|30|12:30" && typed("晚上8点看电影2小时") == "看电影|120|20:00" && typed("半小时坐地铁") == "坐地铁|30|-")
        precondition(typed("1小时20分钟逛街") == "逛街|80|-" && typed("吃点心") == "吃点心|30|-" && typed("一点点奶茶") == "一点点奶茶|30|-" && typed("早一点回家") == "早一点回家|30|-")
        precondition(TripStop.split("先去博物馆两小时，然后吃饭\n回家").map(\.title) == ["去博物馆", "吃饭", "回家"])
        let answer = try TripStop.stops(fromAI: Data(#"{"stops":[{"title":"馆","minutes":60,"at":"09:05","note":" "}]}"#.utf8))
        precondition(answer[0].at == 545 && answer[0].notes == nil)
        for bad in [#"{"stops":[{"title":"","minutes":60}]}"#, #"{"stops":[{"title":"a","minutes":0}]}"#, #"{"stops":[{"title":"a","minutes":5,"at":"9"}]}"#, "{}"] {
            precondition((try? TripStop.stops(fromAI: Data(bad.utf8))) == nil)
        }

        // Undated: in the list, not in the calendar, and its task is still planned.
        var data = ParcelData()
        data.settings.meals = []
        let milk = WorkTask(title: "买牛奶", estimate: 25), read = WorkTask(title: "看书", estimate: 25)
        data.tasks = [milk, read]
        var out = WorkTask(title: "一日", category: "生活", trip: Trip(start: 600, stops: [
            TripStop(title: "买牛奶", minutes: 25, taskID: milk.id), TripStop(title: "公园", minutes: 60)]))
        precondition(data.tripCandidates(for: Trip()).count == 2 && data.tripCandidates(for: out.trip!).map(\.id) == [read.id])
        precondition(!data.saveTrip(out) && data.tasks.count == 3)
        precondition(data.allEvents.isEmpty && data.nextDue(of: data.tasks[2]) == nil && data.tasks[2].estimate == 85)
        precondition(data.shown(.category("生活")).count == 1 && data.tripCandidates(for: Trip()).count == 2)
        precondition(Set(Scheduler.generate(data).blocks.map(\.taskID)) == [milk.id, read.id])
        try data.validate()

        // Dated: holds its time, keeps the work away, and takes over its task.
        data.plan = [PlanBlock(taskID: read.id, start: at(10, 30), end: at(11))]
        out.trip?.day = day
        precondition(data.saveTrip(out))
        precondition(data.allEvents.map { [$0.start, $0.end] } == [[at(10), at(11, 25)]] && data.allEvents[0].id == out.id)
        precondition(data.nextDue(of: data.tasks[2]) == at(11, 25) && !EventAlerts.reminders(data, now: .now).isEmpty)
        precondition(data.shown(.todo).contains { $0.id == out.id })
        let blocks = Scheduler.generate(data).blocks
        precondition(blocks.map(\.taskID) == [read.id] && !blocks.contains { $0.start < at(11, 25) && $0.end > at(10) })
        // Once the day is over the task is planned again.
        precondition(data.tripTasks(now: at(12)).isEmpty)
        let copy = try ParcelData.decode(data.encoded())
        precondition(copy.tasks[2].trip == data.tasks[2].trip)
        let json = String(decoding: try data.encoded(), as: UTF8.self); precondition(json.contains(MealChange.dateString(day, calendar: cal)))

        // Ticking a stop finishes its task, and the other way round.
        let stops = data.tasks[2].trip!.stops
        data.setStop(stops[0].id, in: out.id, done: true)
        precondition(data.isDone(data.tasks[0]) && !data.isDone(data.tasks[2]))
        data.setStop(stops[0].id, in: out.id, done: false)
        precondition(!data.isDone(data.tasks[0]) && data.tasks[2].trip?.stops[0].doneAt == nil)
        data.setDone(milk.id, true); data.tidyTrips()
        precondition(data.isDone(data.tasks[2].trip!.stops[0]))
        data.setStop(stops[1].id, in: out.id, done: true)
        precondition(data.isDone(data.tasks[2]) && data.doneAt(data.tasks[2]) != nil && EventAlerts.reminders(data, now: .now).isEmpty)
        data.setDone(out.id, false)
        precondition(!data.isDone(data.tasks[2]) && data.isDone(data.tasks[0]))
        // The task deleted, its stop stays done; the trip deleted, its task stays.
        var less = data
        less.removeTask(milk.id); less.tidyTrips()
        precondition(less.isDone(less.tasks[1].trip!.stops[0]))
        data.removeTask(out.id)
        precondition(data.tasks.map(\.id) == [milk.id, read.id])
        // 小P moves it by its deadline, and finishing it ticks every stop.
        less.tasks[1].due = WorkTask.endOfDay(today); less.tidyTrips()
        precondition(less.tasks[1].due == nil && less.tasks[1].trip?.day == today)
        less.setDone(out.id, true)
        precondition(less.tasks[1].trip!.stops.allSatisfy { less.isDone($0) })
        less.tasks[1].trip?.stops[0].minutes = 0
        precondition((try? less.validate()) == nil)
    }

    static func checkRepeats() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/London")!
        cal.firstWeekday = 2
        func at(_ text: String, _ hour: Int = 23, _ minute: Int = 59) -> Date {
            let p = text.split(separator: "-").map { Int($0)! }
            return cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: hour, minute: minute))!
        }
        func dates(_ rule: Repeat, from: String, _ count: Int) -> [Date] {
            var result: [Date] = [], due = at(from)
            while result.count < count, let next = rule.next(after: due, calendar: cal) { result.append(next); due = next }
            return result
        }
        // 2026-12-27 is a Sunday, the fourth and last of its month.
        let sunday = at("2026-12-27")
        precondition(dates(.daily(), from: "2027-03-27", 2) == [at("2027-03-28"), at("2027-03-29")])
        precondition(dates(.weekly([2, 4]), from: "2026-12-28", 3) == [at("2026-12-30"), at("2027-01-04"), at("2027-01-06")])
        precondition(dates(.weekly(Repeat.workdays), from: "2027-01-01", 1) == [at("2027-01-04")])
        var fortnight = Repeat.weekly([2, 4]); fortnight.every = 2
        precondition(dates(fortnight, from: "2026-12-28", 3) == [at("2026-12-30"), at("2027-01-11"), at("2027-01-13")])
        // The 31st comes back after shorter months, and 29 February after common years.
        precondition(dates(.monthly(at("2027-01-31"), calendar: cal), from: "2027-01-31", 3) == [at("2027-02-28"), at("2027-03-31"), at("2027-04-30")])
        precondition(dates(.yearly(at("2028-02-29"), calendar: cal), from: "2028-02-29", 4).last == at("2032-02-29"))
        precondition(dates(.monthlyByWeekday(at("2026-12-23"), calendar: cal), from: "2026-12-23", 2) == [at("2027-01-27"), at("2027-02-24")])
        let lastFriday = Repeat.monthlyByWeekday(at("2027-01-29"), calendar: cal)
        precondition(lastFriday.week == -1 && dates(lastFriday, from: "2027-01-29", 2) == [at("2027-02-26"), at("2027-03-26")])
        var ending = Repeat.daily(); ending.until = at("2026-12-29")
        precondition(dates(ending, from: "2026-12-27", 9).count == 2)
        // Broken numbers from elsewhere still end.
        precondition(Repeat(unit: .week, every: 0, weekdays: [9]).next(after: sunday, calendar: cal) == at("2027-01-03"))

        precondition(Repeat.weekly([1, 2, 4]).label(due: sunday, calendar: cal) == "每周一、三、日")
        precondition(Repeat.weekly(Repeat.workdays).label(due: sunday, calendar: cal) == "每个工作日")
        precondition(fortnight.label(due: sunday, calendar: cal) == "每 2 周的周一、三")
        precondition(Repeat.monthly(sunday, calendar: cal).label(due: sunday, calendar: cal) == "每月27日")
        precondition(lastFriday.label(due: at("2027-01-29"), calendar: cal) == "每月最后一个周五")
        precondition(Repeat.yearly(sunday, calendar: cal).label(due: sunday, calendar: cal) == "每年12月27日")

        // Moving the deadline moves the rule; a rule for other days moves the deadline.
        var rule = Repeat.weekly([1]); rule.follow(from: sunday, to: at("2026-12-29"), calendar: cal)
        precondition(rule.weekdays == [3])
        precondition(Repeat.weekly([4, 6]).fitted(sunday, calendar: cal) == at("2026-12-30"))

        // Finishing adds the next one; the finished one keeps its focus.
        let now = at("2026-12-28", 10, 0)
        var data = ParcelData()
        data.lists = nil
        data.addTask(WorkTask(title: "洗衣服", category: "家务", estimate: 50, due: at("2026-12-28"), notes: "深色分开", repeats: .weekly([2])))
        let first = data.tasks[0].id
        data.fileCategories()
        data.records = [FocusRecord(taskID: first, title: "洗衣服", date: now, seconds: 1500)]
        func change(_ data: inout ParcelData, at time: Date, _ edit: (inout ParcelData) -> Void) throws {
            let before = data
            edit(&data)
            data.advanceRepeats(now: time, calendar: cal)
            try data.recordChanges(from: before, source: .user, now: time)
            try data.validate()
        }
        let open = data
        try change(&data, at: now) { $0.setDone(first, true, at: now) }
        precondition(data.tasks.count == 2 && data.tasks[0].repeats == nil && data.tasks[0].status == .done)
        let second = data.tasks[1]
        precondition(second.due == at("2027-01-04") && second.repeats?.weekdays == [2] && second.notes == "深色分开" && second.status == .pending)
        precondition(data.workedSeconds(for: second) == 0 && data.workedSeconds(for: data.tasks[0]) == 1500)
        // Finished on another device, where nothing adds the next one.
        var elsewhere = open
        elsewhere.setDone(first, true, at: now)
        precondition(!open.repeatsAreBehind(now: now, calendar: cal) && elsewhere.repeatsAreBehind(now: now, calendar: cal))
        precondition(!data.repeatsAreBehind(now: now, calendar: cal))
        // Another phone that finishes it adds the same one.
        var other = open
        try change(&other, at: now.addingTimeInterval(60)) { $0.setDone(first, true, at: now) }
        let both = try data.merging(other)
        precondition(both.tasks.count == 2)
        // The next one keeps out of sight while the finished one shows, and shows once that is gone.
        precondition(data.shown(.category("家务"), now: now, calendar: cal).map(\.id) == [first])
        precondition(data.shown(.category("家务"), now: now.addingTimeInterval(90000), calendar: cal).map(\.id) == [second.id])
        // Un-finishing takes it back, and finishing again brings it back.
        var undone = data
        try change(&undone, at: now.addingTimeInterval(5)) { $0.setDone(first, false) }
        precondition(undone.tasks.map(\.id) == [first] && undone.tasks[0].repeats == open.tasks[0].repeats && undone.nodes.count == 1)
        try change(&undone, at: now.addingTimeInterval(9)) { $0.setDone(first, true, at: now) }
        precondition(undone.tasks.map(\.id) == [first, second.id] && undone.deletions?.contains { $0.group == .tasks } != true)
        // Not when the next one was already worked on.
        var worked = data
        worked.records.append(FocusRecord(taskID: second.id, title: "洗衣服", date: now, seconds: 60))
        try change(&worked, at: now.addingTimeInterval(5)) { $0.setDone(first, false) }
        precondition(worked.tasks.count == 2 && worked.tasks[0].repeats == nil && worked.tasks[1].repeats != nil)

        // Planned on its own day only, unless it may start earlier.
        var plan = data
        let blocks = Scheduler.generate(plan, now: now, calendar: cal).blocks.filter { $0.taskID == second.id }
        precondition(!blocks.isEmpty && blocks.allSatisfy { cal.isDate($0.start, inSameDayAs: at("2027-01-04")) })
        plan.tasks[1].earliest = at("2026-12-30", 0, 0)
        precondition(Scheduler.generate(plan, now: now, calendar: cal).blocks.first { $0.taskID == second.id }!.start < at("2026-12-31"))

        // Missed: it waits as it is, then becomes the next one from 04:00 of that day, starting over.
        var missed = open
        precondition(!missed.repeatsAreBehind(now: at("2027-01-04", 3, 0), calendar: cal))
        try change(&missed, at: at("2027-01-03")) { _ in }
        precondition(missed.tasks[0].due == at("2026-12-28"))
        precondition(missed.repeatsAreBehind(now: at("2027-01-18", 5, 0), calendar: cal))
        try change(&missed, at: at("2027-01-18", 5, 0)) { _ in }
        precondition(missed.tasks.count == 1 && missed.tasks[0].due == at("2027-01-18") && missed.workedSeconds(for: missed.tasks[0]) == 0)
        precondition(!missed.repeatsAreBehind(now: at("2027-01-18", 5, 0), calendar: cal))
        // Finished late, the ones gone by are left out.
        var late = open
        try change(&late, at: at("2027-01-03")) { $0.setDone(first, true) }
        precondition(late.tasks[1].due == at("2027-01-04"))

        // Steps come along, unticked and in order. Ends after the last time.
        var project = ParcelData()
        project.addTask(WorkTask(title: "周报", category: "工作", earliest: at("2026-12-26", 9, 0), due: at("2026-12-28"), repeats: Repeat(unit: .week, weekdays: [2], left: 2)))
        let root = project.tasks[0].id
        project.addTask(WorkTask(title: "收集", category: "工作", parentTaskID: root))
        project.addTask(WorkTask(title: "写", category: "工作", parentTaskID: root, due: at("2026-12-27"), dependencies: [project.tasks[1].id]))
        project.fileCategories()
        let saved0 = project
        try change(&project, at: now) { for step in $0.subtasks(of: $0.tasks[0]) { $0.setDone(step.id, true, at: now) } }
        let next = project.tasks.first { $0.repeats != nil }!
        let steps = project.steps(of: next)
        precondition(steps.map(\.title) == ["收集", "写"] && steps.allSatisfy { $0.status == .pending } && steps[1].dependencies == [steps[0].id])
        precondition(steps[1].due == at("2027-01-03") && next.earliest == at("2027-01-02", 9, 0) && next.repeats?.left == 1)
        try change(&project, at: now) { $0.setDone(next.id, true, at: now) }
        precondition(project.tasks.count == 6 && project.tasks.allSatisfy { project.isDone($0) })
        // Un-ticking one step takes the next project back, with the count.
        var weekly = saved0
        try change(&weekly, at: now) { for step in $0.subtasks(of: $0.tasks[0]) { $0.setDone(step.id, true, at: now) } }
        try change(&weekly, at: now.addingTimeInterval(5)) { $0.setDone($0.tasks[1].id, false) }
        precondition(weekly.tasks.count == 3 && weekly.tasks[0].repeats?.left == 2 && weekly.tasks[0].repeats?.from == nil)

        var skipping = open
        precondition(skipping.skipRepeat(first, now: now, calendar: cal) && skipping.tasks[0].due == at("2027-01-04"))
        // Without a deadline, or as a step, there is nothing to repeat.
        skipping.tasks[0].due = nil
        skipping.advanceRepeats(now: now, calendar: cal)
        precondition(skipping.tasks[0].repeats == nil)
        // It survives a backup, and older backups have none.
        let saved = try ParcelData.decode(open.encoded())
        precondition(saved.tasks[0].repeats == open.tasks[0].repeats)
    }

    static func checkAssistantFields() throws {
        let decoder = JSONDecoder()
        let now = ISO8601DateFormatter().date(from:"2027-01-15T09:00:00Z")!
        func parse(_ items: String, _ data: ParcelData) throws -> [WorkTask] {
            let payload = Data("{\"tasks\":[\(items)],\"reply\":\"ok\",\"taskVersion\":3}".utf8)
            return try decoder.decode(TaskParseResponse.self, from: payload).validatedTasks(in: data, now: now)
        }
        func reject(_ items: String, _ data: ParcelData) {
            do { _ = try parse(items,data); preconditionFailure("unexpectedly accepted: \(items)") }
            catch { }
        }
        var data = ParcelData()
        let first = WorkTask(title:"完善 App 界面",category:"开发",estimate:120,notes:"保留备注")
        data.addTask(first)
        let project = WorkTask(title:"移动端",category:"开发")
        data.addTask(project)
        let test = #"{"title":"任务测试","estimateMinutes":60,"energy":"medium","kind":"output","optional":false,"dependencies":["完善app"],"priority":3}"#
        let batch = try parse(test,data)
        precondition(batch[0].dependencies == [first.id] && batch[0].estimate == 60 && batch[0].priority == 3)
        precondition(data.tasks.count == 2)
        data.confirmDrafts(tasks:batch,meals:[],at:now)
        precondition(data.isBlocked(batch[0]))
        let blocks = Scheduler.generate(data,now:now).blocks
        let finish = blocks.filter { $0.taskID == first.id }.map(\.end).max()!
        let start = blocks.filter { $0.taskID == batch[0].id }.map(\.start).min()!
        precondition(finish <= start)
        reject(#"{"edit":"完善app","title":"完善app","dependencies":["任务测试"]}"#,data)
        reject(#"{"edit":"任务测试","title":"任务测试","dependencies":["任务测试"]}"#,data)
        reject(#"{"edit":"任务测试","title":"任务测试","parent":"不存在"}"#,data)
        reject(#"{"edit":"任务测试","title":"任务测试","priority":4}"#,data)
        reject(#"{"edit":"任务测试","title":"任务测试","project":"不存在"}"#,data)
        reject(#"{"edit":"任务测试","title":"任务测试","earliest":"2027-01-16T09:00:00Z","due":"2027-01-15T09:00:00Z"}"#,data)
        let edits = try parse(#"{"edit":"完善app","title":"设计界面","category":"设计","project":"移动端","earliest":"2027-01-15T11:00:00Z","due":"2027-01-16T12:00:00Z","unfamiliar":true,"optional":true,"status":"active"}"#,data)
        data.confirmDrafts(tasks:edits,meals:[],at:now)
        precondition(data.tasks.count == 3 && edits[0].id == first.id && edits[0].notes == first.notes)
        precondition(edits[0].status == .active && edits[0].isOptional == true && edits[0].unfamiliar == true)
        precondition(edits[0].category == "设计" && edits[0].earliest != nil && edits[0].due != nil)
        // 「project」 from older prompts means the task's project, which is a first-level task.
        precondition(edits[0].parentTaskID == project.id)
        precondition(data.nodes[0].title == "设计界面" && data.nodes[0].parentID == data.nodes[1].id && data.nodes[1].taskID == project.id)
        let cleared = try parse(#"{"edit":"任务测试","title":"任务测试","removeDependencies":["设计界面"],"notes":"新备注","status":"done"}"#,data)
        precondition(cleared[0].dependencies.isEmpty && cleared[0].notes == "新备注" && cleared[0].completedAt == now)
        let more = try parse("""
        {"title":"终稿","parent":"报告","dependencies":["初稿","任务测试"],"estimateMinutes":60,"energy":"high","kind":"output","optional":false},
        {"title":"初稿","parent":"报告","estimateMinutes":25,"energy":"low","kind":"input","optional":false},
        {"title":"报告","estimateMinutes":85,"energy":"medium","kind":"other","optional":false}
        """,data)
        precondition(more[0].parentTaskID == more[2].id && more[0].dependencies == [more[1].id,batch[0].id])
        data.confirmDrafts(tasks:more,meals:[],at:now)
        reject(#"{"edit":"任务测试","title":"任务测试","dependencies":["报告"]}"#,data)
        data.addTask(WorkTask(title:"设计界面",category:"课程"))
        reject(#"{"edit":"设计界面","title":"设计界面","priority":1}"#,data)
        let precise = try parse(#"{"edit":"[设计]设计界面","title":"[设计]设计界面","priority":1,"clear":["due","project"]}"#,data)
        precondition(precise[0].id == first.id && precise[0].due == nil && precise[0].parentTaskID == nil)
        try data.validate()
    }

    static func checkTags() throws {
        let now = ISO8601DateFormatter().date(from:"2027-01-15T09:00:00Z")!
        var task = WorkTask(title:"读论文",category:"课程")
        task.setTag(.commute, true)
        task.setTag(.home, true)
        task.setTag(.school, true)
        precondition(task.tags == [.commute, .school])
        precondition(task.sortedTags == [.commute, .school])
        task.setTag(.commute, false)
        task.setTag(.school, false)
        precondition(task.tags == nil)
        // Old backups have no tags; new ones round-trip.
        task.setTag(.vibeCoding, true)
        let decoded = try JSONDecoder().decode(WorkTask.self, from: JSONEncoder().encode(task))
        precondition(decoded.tags == [.vibeCoding])
        var plain = try JSONSerialization.jsonObject(with: JSONEncoder().encode(WorkTask(title:"旧任务"))) as! [String: Any]
        plain.removeValue(forKey: "tags")
        let old = try JSONDecoder().decode(WorkTask.self, from: JSONSerialization.data(withJSONObject: plain))
        precondition(old.tags == nil)
        // Filter: a parent matches when one of its steps has the tag.
        var data = ParcelData()
        let parent = WorkTask(title:"报告",category:"课程")
        var step = WorkTask(title:"查资料",category:"课程",parentTaskID:parent.id)
        step.setTag(.commute, true)
        data.addTask(parent); data.addTask(step)
        precondition(data.matches(parent, tag: .commute) && !data.matches(parent, tag: .home))
        // The scheduler ignores tags.
        var tagged = data
        tagged.tasks = tagged.tasks.map { var t = $0; t.setTag(.tokenHeavy, true); return t }
        precondition(Scheduler.generate(data, now: now).blocks.map(\.start) == Scheduler.generate(tagged, now: now).blocks.map(\.start))
        // AI drafts add and remove tags; unknown tags and two places are rejected.
        func parse(_ item: String) throws -> WorkTask {
            let payload = Data("{\"tasks\":[\(item)],\"reply\":\"ok\",\"taskVersion\":3}".utf8)
            return try JSONDecoder().decode(TaskParseResponse.self, from: payload).validatedTasks(in: data, now: now)[0]
        }
        let added = try parse(#"{"title":"刷题","estimateMinutes":30,"energy":"low","kind":"input","optional":false,"tags":["vibeCoding","school"]}"#)
        precondition(added.tags == [.vibeCoding, .school])
        let edited = try parse(#"{"edit":"查资料","title":"查资料","tags":["home"],"removeTags":["commute"]}"#)
        precondition(edited.id == step.id && edited.tags == [.home])
        for bad in [#""tags":["gym"]"#, #""tags":["home","school"]"#, #""tags":["home"],"removeTags":["home"]"#] {
            do { _ = try parse("{\"edit\":\"查资料\",\"title\":\"查资料\",\(bad)}"); preconditionFailure(bad) } catch {}
        }
    }

    static func checkProjectMerge() throws {
        // An old backup: project node 「作品集」 with two plain tasks, one task that has steps, and a record.
        var data = ParcelData()
        let projectNode = BranchNode(title: "作品集", x: 10, y: 20)
        data.nodes.append(projectNode)
        var a = WorkTask(title: "moodboard", category: "设计", estimate: 50); a.projectID = projectNode.id
        var b = WorkTask(title: "排版", category: "设计", estimate: 75, isOptional: true); b.projectID = projectNode.id
        var big = WorkTask(title: "大报告", category: "课程"); big.projectID = projectNode.id
        let step = WorkTask(title: "查资料", category: "课程", parentTaskID: big.id)
        for task in [a, b, big, step] { data.addTask(task) }
        for index in data.nodes.indices where data.nodes[index].taskID != nil { data.nodes[index].parentID = projectNode.id }
        data.records = [FocusRecord(taskID: a.id, projectID: projectNode.id)]
        var json = try JSONSerialization.jsonObject(with: data.encoded()) as! [String: Any]
        json["version"] = 1
        let migrated = try ParcelData.decode(JSONSerialization.data(withJSONObject: json))
        let project = migrated.tasks.first { $0.title == "作品集" }!
        precondition(project.parentTaskID == nil && project.category == "设计" && project.estimate == 125 && project.isOptional == nil)
        precondition(migrated.tasks.filter { $0.parentTaskID == project.id }.map(\.title).sorted() == ["moodboard", "排版"])
        precondition(migrated.tasks.first { $0.id == big.id }!.parentTaskID == nil)
        precondition(migrated.tasks.first { $0.id == step.id }!.parentTaskID == big.id)
        precondition(migrated.tasks.allSatisfy { $0.projectID == nil })
        // The project node is kept, now as the project's own node; nothing points to a removed node.
        let node = migrated.nodes.first { $0.id == projectNode.id }!
        precondition(node.taskID == project.id && node.x == 10 && migrated.nodes.allSatisfy { $0.taskID != nil })
        precondition(migrated.records[0].projectID == project.id)
        // Decoding again changes nothing.
        let again = try ParcelData.decode(migrated.encoded())
        precondition(again == migrated)
        // A project node with nothing movable just goes away, and its children move up.
        var empty = ParcelData()
        let lone = BranchNode(title: "空项目")
        empty.nodes.append(lone)
        var only = WorkTask(title: "有步骤的", category: "课程"); only.projectID = lone.id
        empty.addTask(only)
        empty.addTask(WorkTask(title: "步骤", category: "课程", parentTaskID: only.id))
        empty.nodes[0].parentID = nil
        for index in empty.nodes.indices where empty.nodes[index].taskID == only.id { empty.nodes[index].parentID = lone.id }
        empty.mergeProjects()
        precondition(empty.tasks.count == 2 && empty.nodes.allSatisfy { $0.taskID != nil && $0.parentID != lone.id })
        try empty.validate()
        // New records count toward the first-level task.
        precondition(migrated.projectID(of: a.id) == project.id && migrated.projectID(of: big.id) == big.id)
    }

    static func checkImport() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 21))!
        var data = ParcelData()

        // The sample in the guide reads.
        let sample = try TaskImport.read(Data(TaskImport.sample.utf8), into: data, now: now, calendar: calendar)
        precondition(sample.tasks.count == 3 && sample.plans.count == 1)
        let guideJSON = TaskImport.guide.components(separatedBy: "```json\n")[1].components(separatedBy: "```")[0]
        let full = try TaskImport.read(Data(guideJSON.utf8), into: data, now: now, calendar: calendar)
        precondition(full.tasks.count == 5 && full.events.count == 1 && full.plans.count == 3 && full.categories.count == 3)
        let project = full.tasks[0]
        precondition(project.estimate == 4 * data.settings.work && project.priority == 3 && project.energy == .high)
        precondition(project.kind == .output && project.has(.home) && project.notes == "先排三个项目")
        precondition(calendar.component(.hour, from: project.due!) == 23)
        precondition(full.tasks[1].parentTaskID == project.id && full.tasks[1].category == "作品集")
        precondition(full.events[0].location == "三楼会议室" && full.events[0].reminders == [5, 30])
        precondition(calendar.component(.hour, from: full.events[0].start) == 14)

        // Applying adds tasks with nodes, events and plans; a second import of the same file adds nothing.
        data.apply(full, now: now, calendar: calendar)
        try data.validate()
        precondition(data.tasks.count == 5 && data.nodes.count == 5 && data.events.count == 1)
        precondition(data.planItems(.year, at: now, calendar: calendar).map(\.text) == ["拿到设计岗 offer"])
        let again = try TaskImport.read(Data(guideJSON.utf8), into: data, now: now, calendar: calendar)
        precondition(again.tasks.isEmpty && again.events.isEmpty && again.skipped.count == 6 && again.categories.isEmpty)
        // New 大类 land in their lists with the type and 计入安排 they'd get by hand; what's in 想做 is optional.
        data.fileCategories()
        precondition(data.info("作品集").listID == data.list(named: "学习工作")?.id && data.info("作品集").planned)
        precondition(data.isInWishList("想看的电影") && data.info("想看的电影").type == .saved && !data.info("想看的电影").planned)
        precondition(data.info("运动").type == .checkIn && data.tasks.first { $0.category == "想看的电影" }?.isOptional == true)
        precondition(TaskImport.guide(for: data).contains("- 想做：想看的电影（收藏）") && TaskImport.guide(for: ParcelData()) == TaskImport.guide)
        // One the app already has keeps its settings; a list it doesn't have is made.
        let filed = #"{"categories":[{"name":"运动","list":"想做","type":"收藏"},{"name":"吉他","list":"兴趣","type":"count"}]}"#
        let extra = try TaskImport.read(Data(filed.utf8), into: data, now: now, calendar: calendar)
        precondition(extra.categories.map(\.info.name) == ["吉他"] && !extra.isEmpty)
        var lists2 = data
        lists2.apply(extra, now: now, calendar: calendar)
        precondition(lists2.info("运动").type == .checkIn && lists2.info("吉他").type == .count && !lists2.info("吉他").planned)
        precondition(lists2.lists?.last?.name == "兴趣" && lists2.info("吉他").listID == lists2.lists?.last?.id)
        data.apply(again, now: now, calendar: calendar)
        precondition(data.planItems(.week, at: now, calendar: calendar).count == 1)

        // A new step under a project already in the app goes under it.
        let more = #"{"tasks":[{"title":"作品集排版","category":"作品集","steps":[{"title":"写项目说明","pomodoros":2}]}]}"#
        let added = try TaskImport.read(Data(more.utf8), into: data, now: now, calendar: calendar)
        precondition(added.tasks.count == 1 && added.tasks[0].parentTaskID == project.id)

        // CSV: Chinese headers, quotes, a step by project name, a BOM.
        let csv = "\u{FEFF}标题,大类,项目,番茄,截止,想做,标签\n\"读论文, 第二章\",课内作业,,2,2026-12-25 18:00,否,通勤可做;Token 消耗大\n摘要,课内作业,\"读论文, 第二章\",1,,,\n"
        let rows = try TaskImport.read(Data(csv.utf8), name: "tasks.csv", into: ParcelData(), now: now, calendar: calendar)
        precondition(rows.tasks.map(\.title) == ["读论文, 第二章", "摘要"])
        precondition(rows.tasks[1].parentTaskID == rows.tasks[0].id && rows.tasks[0].has(.commute) && rows.tasks[0].has(.tokenHeavy))
        precondition(calendar.component(.hour, from: rows.tasks[0].due!) == 18 && rows.tasks[0].isOptional == nil)

        // Mistakes come back as a message, and nothing is half-imported.
        func fails(_ text: String, _ name: String = "x.json") -> Bool {
            do { _ = try TaskImport.read(Data(text.utf8), name: name, into: ParcelData(), now: now, calendar: calendar); return false }
            catch is ImportError { return true }
            catch { return false }
        }
        precondition(fails(#"{"tasks":[{"pomodoros":2}]}"#))
        precondition(fails(#"{"tasks":[{"title":"a","due":"明天"}]}"#))
        precondition(fails(#"{"tasks":[{"title":"a","kind":"学习"}]}"#))
        precondition(fails(#"{"categories":[{"name":"a","type":"学习"}]}"#))
        precondition(fails(#"{"events":[{"title":"a","start":"2026-12-22 14:00","end":"2026-12-22 15:00","reminders":[7]}]}"#))
        precondition(fails(#"{"tasks":[{"title":"a","steps":[{"title":"b","steps":[{"title":"c"}]}]}]}"#))
        precondition(fails(#"{"events":[{"title":"a","start":"2026-12-22 15:00","end":"2026-12-22 14:00"}]}"#))
        precondition(fails("大类,番茄\n作品集,2\n", "x.csv"))
        precondition(fails("标题,项目\n摘要,不存在的项目\n", "x.csv"))
        precondition(fails("not json at all {", "x.json"))
    }

    static func checkQuickList() throws {
        precondition(QuickItem.split("呃，买牛奶，然后取快递。还有那个给妈妈打电话", spoken: true) == ["买牛奶", "取快递", "给妈妈打电话"])
        precondition(QuickItem.split("嗯。", spoken: true).isEmpty && QuickItem.split(" \n ", spoken: false).isEmpty)
        let sorted = try QuickItem.lines(fromAI: Data(#"{"items":["整理桌子"," 洗衣服\n","  "]}"#.utf8))
        precondition(sorted == ["整理桌子", "洗衣服"])
        let nothing = try QuickItem.lines(fromAI: Data(#"{"items":[]}"#.utf8))
        precondition(nothing.isEmpty)
        // An older gateway answers with tasks; that must not pass for an empty list.
        precondition((try? QuickItem.lines(fromAI: Data(#"{"tasks":[],"reply":"ok"}"#.utf8))) == nil)
        // Typed lines stay as typed.
        precondition(QuickItem.split("买牛奶，鸡蛋\n取快递", spoken: false) == ["买牛奶，鸡蛋", "取快递"])
        var data = ParcelData()
        precondition(data.addQuick(["买牛奶", "取快递"]))
        let id = data.quickList![0].id
        data.toggleQuick(id)
        data.editQuick(id, text: " 买豆浆 ")
        data.editQuick(id, text: "  ")
        precondition(data.quickList![0].done && data.quickList![0].text == "买豆浆" && !data.quickList![1].done)
        precondition(!data.addQuick(Array(repeating: "x", count: ParcelData.quickLimit - 1)) && data.quickList!.count == 2)
        // 常用列表: the ones it comes with, until something is changed; then the user's own, even none.
        precondition(data.quickRoutines == nil && !data.routines.isEmpty && data.routines.allSatisfy { $0.tidied == $0 })
        var shower = data.routines[0]
        precondition(data.startRoutine(shower) && !data.quickFinished)
        precondition(data.quickList!.map(\.text) == shower.steps + ["买豆浆", "取快递"])
        precondition(data.quickList!.filter { $0.routine == true }.count == shower.steps.count)
        data.quickList!.removeAll { $0.routine == true }
        shower.steps = [" 开热水 ", "", "洗澡"]
        data.saveRoutine(shower)
        precondition(data.routines[0].steps == ["开热水", "洗澡"] && data.routines.count == QuickRoutine.standard.count)
        data.saveRoutine(QuickRoutine(name: "  ", steps: ["x"]))
        data.saveRoutine(QuickRoutine(name: "空的", steps: [" "]))
        precondition(data.routines.count == QuickRoutine.standard.count)
        data.saveRoutine(QuickRoutine(name: "浇花", steps: ["接水", "浇花"]))
        precondition(data.routines.last?.name == "浇花")
        data.quickRoutines = []
        precondition(data.routines.isEmpty && data.quickList!.count == 2)
        data.toggleQuick(data.quickList![1].id)
        precondition(data.quickFinished && !ParcelData().quickFinished)
        var cleared = data
        cleared.quickList = []
        precondition(!cleared.quickFinished)
        // Kept in backups, never in what is synced, and old backups still open.
        let back = try ParcelData.decode(data.encoded())
        precondition(back.quickList == data.quickList)
        let synced = String(decoding: try JSONEncoder().encode(ParcelSnapshot(data)), as: UTF8.self)
        precondition(!synced.contains("买豆浆"))
        let old = try ParcelData.decode(ParcelData().encoded())
        precondition(old.quickList == nil && data.tasks.isEmpty)
    }

    static func checkPlans() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        calendar.firstWeekday = 2
        let monday = calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 9))!
        let sunday = calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 22))!
        let nextMonday = calendar.date(byAdding: .day, value: 7, to: monday)!
        var data = ParcelData()

        precondition(data.addPlanItem("  交作品集\n初稿 ", scope: .week, at: monday, calendar: calendar))
        precondition(!data.addPlanItem("   ", scope: .week, at: monday, calendar: calendar))
        // Same week from another day, none in the next week.
        precondition(data.planItems(.week, at: sunday, calendar: calendar).map(\.text) == ["交作品集 初稿"])
        precondition(data.planItems(.week, at: nextMonday, calendar: calendar).isEmpty)
        // A full week takes no more.
        for index in 1..<PlanScope.week.limit {
            precondition(data.addPlanItem("事情 \(index)", scope: .week, at: monday, calendar: calendar))
        }
        precondition(!data.addPlanItem("多一条", scope: .week, at: sunday, calendar: calendar))
        precondition(data.addPlanItem("多一条", scope: .week, at: nextMonday, calendar: calendar))
        // Long text is cut.
        precondition(data.addPlanItem(String(repeating: "长", count: 100), scope: .month, at: monday, calendar: calendar))
        precondition(data.planItems(.month, at: sunday, calendar: calendar).first?.text.count == PlanItem.textLimit)
        // 3–5 year goals ignore the date.
        precondition(data.addPlanItem("拿到设计岗 offer", scope: .longTerm, at: monday, calendar: calendar))
        precondition(data.planItems(.longTerm, at: nextMonday, calendar: calendar).count == 1)

        let first = data.planItems(.week, at: monday, calendar: calendar)[0]
        data.togglePlanItem(first.id)
        data.editPlanItem(data.planItems(.week, at: monday, calendar: calendar)[1].id, text: "改过的")
        let context = data.goalContext(now: sunday, calendar: calendar)
        precondition(context.week.count == PlanScope.week.limit - 1 && context.week.first == "改过的")
        precondition(context.longTerm == ["拿到设计岗 offer"] && context.year.isEmpty && !context.isEmpty)
        let proposal = TaskParseResponse(plans: [.init(scope: .week, text: "写作"), .init(scope: .year, text: "学习")],
                                         tasks: [], reply: "确认")
        let preview = try proposal.availablePlans(in: data, at: sunday, calendar: calendar)
        precondition(preview.items.map { $0.scope } == [.year] && preview.notice.contains("周计划已满"))
        precondition(data.planItems(.year, at: sunday, calendar: calendar).isEmpty)
        data.editPlanItem(first.id, text: "")
        precondition(data.planItems(.week, at: monday, calendar: calendar).count == PlanScope.week.limit - 1)

        try data.validate()
        let reopened = try ParcelData.decode(data.encoded(zone: calendar.timeZone), zone: calendar.timeZone)
        precondition(reopened.planItems == data.planItems)
        // Old backups have no plans.
        precondition(ParcelData().goalContext().isEmpty)
    }

    static func checkNextStep() throws {
        var data = ParcelData()
        let project = WorkTask(title: "作品集", category: "设计")
        let step = WorkTask(title: "moodboard", category: "设计", parentTaskID: project.id)
        data.addTask(project); data.addTask(step)
        let t0 = ISO8601DateFormatter().date(from: "2027-01-15T10:00:00Z")!
        // The note lives on the project and is found from any of its steps.
        data.setNextStep("  先看 Notion，再问 Claude 做到哪了  ", project: project.id, at: t0)
        precondition(data.nextStep(for: step.id)?.text == "先看 Notion，再问 Claude 做到哪了")
        precondition(data.nextStep(for: step.id)?.at == t0 && data.nextStep(project: project.id) != nil)
        // Same text keeps its time; empty clears; long text is cut to the limit.
        data.setNextStep("先看 Notion，再问 Claude 做到哪了", project: project.id, at: t0.addingTimeInterval(60))
        precondition(data.nextStep(for: project.id)?.at == t0)
        data.setNextStep(String(repeating: "字", count: 400), project: project.id, at: t0)
        precondition(data.tasks[0].nextStep?.count == WorkTask.nextStepLimit)
        try data.validate()
        data.setNextStep("   ", project: project.id, at: t0)
        precondition(data.tasks[0].nextStep == nil && data.tasks[0].nextStepAt == nil && data.nextStep(for: step.id) == nil)
        // A rest follows the work: short, long after every fourth pomodoro today, none once it would be over.
        let work = FocusSession(taskID: step.id, projectID: project.id, title: "moodboard", mode: .work,
                                created: t0, total: 1500, runningSince: t0)
        let end = t0.addingTimeInterval(1500)
        data.records = [FocusRecord(taskID: step.id, date: t0, seconds: 1500)]
        let rest = data.rest(after: work, endedAt: end, now: end)!
        precondition(rest.mode == .rest && rest.total == data.settings.rest * 60 && rest.taskID == nil)
        precondition(rest.projectID == project.id && rest.runningSince == end)
        data.records += (1...3).map { FocusRecord(date: t0.addingTimeInterval(Double(-$0 * 3600)), seconds: 1500) }
        precondition(data.rest(after: work, endedAt: end, now: end)?.mode == .longRest)
        precondition(data.rest(after: work, endedAt: end, now: end.addingTimeInterval(3600)) == nil)
        data.active = rest
        try data.validate()
        // Reopening the app keeps the rest's project.
        let reopened = try ParcelData.decode(data.encoded())
        precondition(reopened.active?.projectID == project.id)
    }

    static func checkDataV2() throws {
        let t = Date(timeIntervalSinceReferenceDate: 800000000.125)
        let day = Calendar.current.startOfDay(for: t)
        var old = ParcelData()
        old.addTask(WorkTask(title: "sample", due: t))
        old.addPlanItem("goal", scope: .month, at: day)
        old.setMealPlan(old.settings.meals[0].id, day: day, dish: "private", at: t)
        old.recordWake(t, day: day)
        old.sayGoodnight(at: t)
        old.setMeal(old.settings.meals[0].id, day: day, .eaten, at: t)
        old.events = [FixedEvent(title: "fixed", start: t, end: t.addingTimeInterval(60))]
        old.records = [FocusRecord(date: t)]
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String:Any]
        json["version"] = 1
        for group in RecordGroup.allCases {
            var rows = json[group.rawValue] as! [[String:Any]]
            for key in ["createdAt","updatedAt","source"] { rows[0].removeValue(forKey: key) }
            json[group.rawValue] = rows
        }
        let a = try ParcelData.decode(JSONSerialization.data(withJSONObject: json))
        precondition(a.version == 2 && a.tasks[0].id == old.tasks[0].id && a.tasks[0].due == t)
        precondition(a.tasks[0].source == .user && a.tasks[0].createdAt.timeIntervalSinceReferenceDate == 0)
        let bytes = try a.encoded()
        let b = try ParcelData.decode(bytes)
        precondition(a == b)
        let fields = try JSONSerialization.jsonObject(with: bytes) as! [String:Any]
        precondition(((fields["tasks"] as! [[String:Any]])[0]["due"] as! String).hasSuffix("Z"))
        precondition(((fields["wakes"] as! [[String:Any]])[0]["day"] as! String).count == 10)
        let shared = try ParcelCodec.encoder().encode(ParcelSnapshot(a))
        let sharedText = String(decoding: shared, as: UTF8.self)
        precondition(!sharedText.contains("private") && !sharedText.contains("mealLogs") && !sharedText.contains("wakes"))
        let opted = try ParcelSnapshot(a, includeLife: true).state(includeLife: true)
        precondition(opted.mealPlans == a.mealPlans && opted.nights == a.nights)
        var edit = a
        edit.tasks[0].notes = "changed"
        edit.setMealPlan(a.settings.meals[0].id, day: day, dish: "other", at: t)
        try edit.recordChanges(from: a, source: .ai, now: t)
        precondition(edit.mealPlans![0].id == a.mealPlans![0].id && edit.tasks[0].source == .ai)
        precondition(edit.events == a.events && edit.tasks[0].createdAt == a.tasks[0].createdAt)
        let newest = try a.merging(edit)
        precondition(newest.tasks == edit.tasks)
        var deleted = edit
        deleted.removeTask(edit.tasks[0].id)
        deleted.removePlanItem(edit.planItems![0].id)
        try deleted.recordChanges(from: edit, source: .user, now: t.addingTimeInterval(1))
        precondition(deleted.deletions?.count == 3 && deleted.deletions?.first?.archived != nil)
        let upload = try ParcelCodec.encoder().encode(ParcelSnapshot(deleted))
        precondition(!String(decoding: upload, as: UTF8.self).contains("archived"))
        for merged in [try deleted.merging(edit), try edit.merging(deleted), try ParcelData.decode(deleted.encoded())] {
            precondition(merged.tasks.isEmpty && merged.nodes.isEmpty && merged.goalContext(now: day).isEmpty)
            precondition(Scheduler.generate(merged, now: t).blocks.isEmpty)
        }
        var purged = deleted
        try purged.recordChanges(from: deleted, source: .system, now: t.addingTimeInterval(31*86400))
        precondition(purged.deletions!.allSatisfy { $0.archived == nil })
        let stale = try purged.merging(a)
        precondition(stale.tasks.isEmpty)
        var london = Calendar(identifier: .gregorian)
        london.timeZone = TimeZone(identifier: "Europe/London")!
        for month in [3,10] {
            let date = london.date(from: DateComponents(year: 2026, month: month, day: month == 3 ? 29 : 25, hour: 4))!
            precondition(Meals.day(of: date, calendar: london) == london.startOfDay(for: date))
            precondition(Meals.day(of: date.addingTimeInterval(-1), calendar: london) < london.startOfDay(for: date))
        }
        let abroad = try ParcelData.decode(bytes, zone: TimeZone(identifier:"Asia/Shanghai")!)
        var shanghai = london
        shanghai.timeZone = TimeZone(identifier:"Asia/Shanghai")!
        precondition(shanghai.component(.day, from: abroad.wakes![0].day) == Calendar.current.component(.day, from: day))
        precondition(abroad.wakes![0].at == t)
    }

    /// Edits that are fine alone but clash once merged must be repaired the same way on both phones, never refused.
    static func checkMergeRepairs() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func branch(_ base: ParcelData, at seconds: Double, _ edit: (inout ParcelData) -> Void) throws -> ParcelData {
            var copy = base
            edit(&copy)
            try copy.recordChanges(from: base, source: .user, now: t0.addingTimeInterval(seconds))
            return copy
        }
        func both(_ a: ParcelData, _ b: ParcelData) throws -> ParcelData {
            let ab = try a.merging(b), ba = try b.merging(a)
            precondition(ab.tasks.sorted { $0.id.uuidString < $1.id.uuidString } == ba.tasks.sorted { $0.id.uuidString < $1.id.uuidString })
            precondition(ab.nodes.sorted { $0.id.uuidString < $1.id.uuidString } == ba.nodes.sorted { $0.id.uuidString < $1.id.uuidString })
            precondition(ab.deletions == ba.deletions)
            return ab
        }
        let task = WorkTask(title: "写报告"), other = WorkTask(title: "查资料")
        let parent = BranchNode(title: "父")
        var seed = ParcelData()
        seed.tasks = [task, other]
        seed.nodes = [BranchNode(title: "写报告", taskID: task.id), parent, BranchNode(title: "子", parentID: parent.id)]
        let base = try branch(ParcelData(), at: 0) { $0 = seed }

        // A deletes the task and the parent node; B later drags the task's node and renames the child.
        let a = try branch(base, at: 60) { d in
            d.removeTask(task.id)
            d.nodes.removeAll { $0.taskID == task.id || $0.id == parent.id }
            d.nodes[0].parentID = nil
        }
        let b = try branch(base, at: 120) { d in d.nodes[0].x += 40; d.nodes[2].title = "子（改）" }
        let merged = try both(a, b)
        precondition(!merged.tasks.contains { $0.id == task.id })
        precondition(merged.nodes.allSatisfy { $0.taskID != task.id && $0.parentID != parent.id })

        // A makes 查资料 a step of 写报告; B makes 写报告 a step of 查资料: a loop of parents.
        let loopA = try branch(base, at: 60) { $0.tasks[1].parentTaskID = task.id }
        let loopB = try branch(base, at: 60) { $0.tasks[0].parentTaskID = other.id }
        let loop = try both(loopA, loopB)
        precondition(loop.tasks.contains { $0.parentTaskID == nil })
        // A: 写报告 waits for 查资料; B: 查资料 waits for 写报告.
        let depA = try branch(base, at: 60) { $0.tasks[0].dependencies = [other.id] }
        let depB = try branch(base, at: 60) { $0.tasks[1].dependencies = [task.id] }
        let waits = try both(depA, depB)
        precondition(waits.tasks.map(\.dependencies.count).reduce(0, +) == 1)

        // Both phones mark lunch and say goodnight for the same day; the later one stays.
        let lunch = base.settings.meals[1].id
        let day = Meals.day(of: t0, calendar: .current)
        let mealA = try branch(base, at: 60) { $0.setMeal(lunch, day: day, .eaten, at: t0); $0.sayGoodnight(at: t0) }
        let mealB = try branch(base, at: 90) { $0.setMeal(lunch, day: day, .skipped, at: t0); $0.sayGoodnight(at: t0) }
        let meals = try both(mealA, mealB)
        precondition(meals.mealLogs?.count == 1 && meals.mealLogs?.first?.status == .skipped && meals.nights?.count == 1)
        precondition(meals.deletions?.count == 2)
        let again = try ParcelSnapshot(meals, includeLife: true).state(includeLife: true).merging(meals)
        precondition(again.mealLogs?.count == 1)
    }

    static func checkCategoryColors() throws {
        for name in ["个人项目", "学业与科研", "职业发展", "课内作业和复习", "软件和基础知识学习"] {
            precondition(CategoryColor.suggested(for: name) == .orange, name)
        }
        for name in ["社交", "旅行与文化"] { precondition(CategoryColor.suggested(for: name) == .green, name) }
        precondition(CategoryColor.suggested(for: "生活与健康") == .mint)
        var settings = Settings()
        precondition(settings.color(for: nil) == .mint)
        settings.categoryColors["生活与健康"] = .purple
        precondition(settings.color(for: "生活与健康") == .purple && settings.isValid)
        var data = ParcelData()
        data.settings = settings
        let back = try ParcelData.decode(data.encoded())
        precondition(back.settings.categoryColors == ["生活与健康": .purple])
        let parent = WorkTask(title: "求职", category: "职业发展")
        var step = WorkTask(title: "改简历")
        step.parentTaskID = parent.id
        data.tasks = [parent, step]
        precondition(data.category(of: step) == "职业发展")
    }

    static func checkClearUnstarted() throws {
        var data = ParcelData()
        let fresh = WorkTask(title: "没开始", category: "作品集")
        let project = WorkTask(title: "项目", category: "作品集")
        var freshStep = WorkTask(title: "项目的步骤")
        freshStep.parentTaskID = project.id
        let half = WorkTask(title: "做了一半", category: "作品集")
        var halfStep = WorkTask(title: "专注过的步骤")
        halfStep.parentTaskID = half.id
        let otherStep = { var t = WorkTask(title: "同项目没开始"); t.parentTaskID = half.id; return t }()
        var done = WorkTask(title: "做完了", category: "作品集")
        done.status = .done
        var noted = WorkTask(title: "留过言", category: "作品集")
        noted.nextStep = "从第二页开始"
        let timing = WorkTask(title: "正在计时", category: "作品集")
        data.tasks = [fresh, project, freshStep, half, halfStep, otherStep, done, noted, timing]
        data.records = [FocusRecord(taskID: halfStep.id, seconds: 1500)]
        data.active = FocusSession(taskID: timing.id, title: timing.title, mode: .work, created: .now, total: 1500)
        precondition(data.addPlanItem("没勾的", scope: .week, at: .now))
        precondition(data.addPlanItem("勾了的", scope: .week, at: .now))
        data.togglePlanItem(data.planItems!.first { $0.text == "勾了的" }!.id)
        let before = data

        precondition(Set(data.unstartedTasks()) == [fresh.id, project.id, freshStep.id])
        var keepPlans = data
        precondition(keepPlans.clearUnstarted(plans: false) == (3, 0))
        precondition(keepPlans.planItems?.count == 2)
        precondition(data.clearUnstarted(plans: true) == (3, 1))
        precondition(Set(data.tasks.map(\.title)) == ["做了一半", "专注过的步骤", "同项目没开始", "做完了", "留过言", "正在计时"])
        precondition(data.planItems?.map(\.text) == ["勾了的"])
        // Deleting leaves marks, so syncing removes them elsewhere too.
        try data.recordChanges(from: before, source: .user)
        precondition(Set(data.deletions?.map(\.id) ?? []).isSuperset(of: [fresh.id, project.id, freshStep.id]))
        try data.validate()
    }

    static func checkUndoImport() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let t0 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 20))!
        let t1 = t0.addingTimeInterval(600), t2 = t0.addingTimeInterval(1200), t3 = t0.addingTimeInterval(1800)
        var data = ParcelData()
        func commit(_ source: RecordSource, at now: Date, _ edit: (inout ParcelData) -> Void) throws {
            let before = data
            edit(&data)
            try data.recordChanges(from: before, source: source, now: now)
            try data.validate()
            data = try ParcelData.decode(data.encoded())
        }
        precondition(data.lastImport() == nil)
        try commit(.user, at: t0) { $0.addTask(WorkTask(title: "自己加的", category: "作品集")) }
        let guideJSON = TaskImport.guide.components(separatedBy: "```json\n")[1].components(separatedBy: "```")[0]
        let first = try TaskImport.read(Data(guideJSON.utf8), into: data, now: t1, calendar: calendar)
        try commit(.import, at: t1) { $0.apply(first, now: t1, calendar: calendar) }
        let afterFirst = data
        // A second import: a new step under a project from the first, and a new task.
        let more = #"{"tasks":[{"title":"作品集排版","category":"作品集","steps":[{"title":"写项目说明"}]},{"title":"订机票","category":"旅行"}],"plans":[{"scope":"week","text":"订好住处"}]}"#
        let second = try TaskImport.read(Data(more.utf8), into: data, now: t2, calendar: calendar)
        try commit(.import, at: t2) { $0.apply(second, now: t2, calendar: calendar) }

        let last = data.lastImport()!
        precondition(last.date == t2 && last.tasks.count == 2 && last.events.isEmpty && last.plans.count == 1)
        try commit(.user, at: t3) { _ = $0.undoLastImport() }
        precondition(Set(data.tasks.map(\.id)) == Set(afterFirst.tasks.map(\.id)))
        precondition(data.planItems?.count == afterFirst.planItems?.count && data.nodes.count == afterFirst.nodes.count)

        // Now the first import is the last. A step the user changed stays, and so does its project.
        let project = data.tasks.first { $0.title == "作品集排版" }!
        let step = data.subtasks(of: project)[0]
        try commit(.user, at: t3.addingTimeInterval(60)) { data in
            data.tasks[data.tasks.firstIndex { $0.id == step.id }!].notes = "改过"
        }
        precondition(data.lastImport()?.date == t1)
        try commit(.user, at: t3.addingTimeInterval(120)) { _ = $0.undoLastImport() }
        precondition(Set(data.tasks.map(\.title)) == ["自己加的", "作品集排版", step.title])
        precondition(data.tasks.first { $0.id == step.id }?.parentTaskID == project.id)
        precondition(data.events.isEmpty && (data.planItems ?? []).isEmpty)
        // What is left is the user's, or a project kept for its step: nothing more to undo.
        precondition(data.lastImport() == nil)
    }

    static func checkEventAlerts() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var data = ParcelData()
        // An older event without the new fields gets 15 and 5 minutes before.
        var old = FixedEvent(title: "组会", start: now.addingTimeInterval(3600), end: now.addingTimeInterval(7200))
        var custom = FixedEvent(title: "看牙", start: now.addingTimeInterval(86400 + 600), end: now.addingTimeInterval(90000))
        custom.reminders = [0, 30, 1440]
        custom.alarm = true
        custom.location = "  诊所 "
        var quiet = FixedEvent(title: "不提醒", start: now.addingTimeInterval(4000), end: now.addingTimeInterval(5000))
        quiet.reminders = []
        let far = FixedEvent(title: "下个月", start: now.addingTimeInterval(30 * 86400), end: now.addingTimeInterval(30 * 86400 + 60))
        data.events = [old, custom, quiet, far]

        let list = EventAlerts.reminders(data, now: now)
        // Soonest first; the reminder at the start is left to the alarm.
        precondition(list.map(\.id) == ["event-\(custom.id)-1440", "event-\(old.id)-15", "event-\(old.id)-5", "event-\(custom.id)-30"])
        precondition(list[3].body == "30 分钟后开始 · 诊所" && list[1].body == "15 分钟后开始" && list[0].body.hasPrefix("明天"))
        precondition(EventAlerts.alarms(data, now: now).map(\.id) == [custom.id])
        precondition(EventAlerts.reminders(data, now: now, limit: 1).count == 1)
        precondition(FixedEvent.reminderLabel(120) == "提前 2 小时" && FixedEvent.reminderLabel(0) == "开始时")

        // The new fields survive a round trip; an event saved without them reads back with them nil.
        old.notes = "带电脑"
        data.events[0] = old
        let back = try ParcelData.decode(data.encoded())
        precondition(back.events.first { $0.id == custom.id } == custom && back.events[0].notes == "带电脑")
        precondition(back.events.first { $0.id == far.id }?.reminders == nil)
    }

    static func checkWelcome() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let morning = ISO8601DateFormatter().date(from: "2026-01-02T10:00:00Z")!
        // Any pair of times gives valid settings with time left to work in.
        for wake in stride(from: 0, to: 1440, by: 30) {
            for sleep in stride(from: 0, to: 1440, by: 30) {
                var settings = Settings()
                settings.setRhythm(wake: wake, sleep: sleep)
                precondition(settings.isValid && !settings.effectiveWindows.isEmpty)
                if wake != sleep { precondition(settings.sleepUntil == wake && settings.sleepFrom == sleep) }
            }
        }
        var early = Settings()
        early.setRhythm(wake: 9 * 60 + 30, sleep: 21 * 60)
        precondition(early.availableFrom == 10 * 60 + 30 && early.availableUntil == 20 * 60 + 30)
        // A first task is planned today, or tomorrow when today is over.
        var data = ParcelData()
        data.beginPlanning(wake: 450, sleep: 1380, title: " 整理笔记 ", estimate: 25, now: morning, calendar: cal)
        try data.validate()
        precondition(data.tasks.map(\.title) == ["整理笔记"] && data.nodes.count == 1)
        precondition(data.plan.contains { cal.isDate($0.start, inSameDayAs: morning) })
        var late = ParcelData()
        late.beginPlanning(wake: 450, sleep: 1380, title: "整理笔记", estimate: 25, now: morning.addingTimeInterval(13 * 3600), calendar: cal)
        precondition(!late.plan.isEmpty && late.plan.allSatisfy { $0.start > morning.addingTimeInterval(14 * 3600) })
        var none = ParcelData()
        none.beginPlanning(wake: 450, sleep: 1380, title: "  ", estimate: 25, now: morning, calendar: cal)
        precondition(none.tasks.isEmpty && none.plan.isEmpty)
        // Joining at 13:00: breakfast and lunch are past, dinner still comes.
        none.skipEarlierMeals(now: morning.addingTimeInterval(3 * 3600), calendar: cal)
        try none.validate()
        precondition(none.mealLogs?.count == 2 && none.mealLogs?.allSatisfy { $0.status == .skipped } == true)
        // Whose token it is, from its base64url body without padding.
        func token(_ json: String) -> String {
            "h." + Data(json.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") + ".s"
        }
        let id = UUID()
        for email in ["a@example.com", "ab@example.com", "abc@example.com"] {
            precondition(ParcelAuth.account(token(#"{"sub":"\#(id.uuidString.lowercased())","email":"\#(email)"}"#))
                == ParcelAuth.Account(id: id, email: email))
        }
        precondition(ParcelAuth.account("not a token") == nil && ParcelAuth.account(token(#"{"sub":"x"}"#)) == nil)
    }

    static func checkLists() throws {
        precondition("课内作业".railLabel == "课内" && "Side projects".railLabel == "Sid" && "吃".railLabel == "吃" && " App 开发".railLabel == "App")
        let calendar = Calendar.current
        let now = calendar.date(from: DateComponents(year: 2027, month: 3, day: 10, hour: 10))!
        let essay = WorkTask(title: "写报告", category: "课内作业", estimate: 100, due: now.addingTimeInterval(3 * 86400))
        let tidyUp = WorkTask(title: "收拾", category: "家务", estimate: 25)
        let film = WorkTask(title: "看电影", category: "家务", estimate: 50, isOptional: true)
        let cafe = WorkTask(title: "咖啡店", category: "餐厅", estimate: 50, isOptional: true, notes: "靠窗")
        var data = ParcelData(tasks: [essay, tidyUp, film, cafe])
        precondition(data.needsFiling)
        data.fileCategories()
        precondition(!data.needsFiling && data.lists?.map(\.name) == ["学习工作", "生活", "想做"])
        let ids = data.lists!.map(\.id)
        // Only-optional 大类 start in 想做 as 收藏; the rest by suggested colour. Nothing else changes.
        precondition(data.info("课内作业").listID == ids[0] && data.info("家务").listID == ids[1])
        precondition(data.info("餐厅").listID == ids[2] && data.info("餐厅").type == .saved && data.info("餐厅").planned)
        precondition(data.tasks == [essay, tidyUp, film, cafe])
        var again = data
        again.fileCategories()
        precondition(again == data)
        // An optional task of another 大类 shows in 想做, not in its own list, and as 收藏.
        precondition(data.shown(.list(ids[1]), now: now) == [tidyUp])
        precondition(Set(data.shown(.list(ids[2]), now: now).map(\.id)) == [film.id, cafe.id])
        precondition(data.shown(.category("家务"), now: now).count == 2 && data.type(of: film) == .saved)
        // 待办: has a deadline and must be done; a step's deadline counts for its project.
        precondition(data.shown(.todo, now: now) == [essay])
        var todo = data
        todo.tasks[2].due = now.addingTimeInterval(86400)
        precondition(todo.shown(.todo, now: now) == [essay])
        todo.tasks.append(WorkTask(title: "擦窗", category: "家务", parentTaskID: tidyUp.id, estimate: 25, due: now.addingTimeInterval(86400)))
        precondition(todo.shown(.todo, now: now).map(\.id) == [tidyUp.id, essay.id])
        // 本周: due before the week ends, overdue ones too; not next week, not without a date unless it is in the plan.
        precondition(data.shown(.week, now: now, calendar: calendar) == [essay])
        var week = data
        week.tasks[0].due = now.addingTimeInterval(-3 * 86400)
        precondition(week.shown(.week, now: now, calendar: calendar).map(\.id) == [essay.id])
        week.tasks[0].due = now.addingTimeInterval(8 * 86400)
        precondition(week.shown(.week, now: now, calendar: calendar).isEmpty)
        // 本月: the same, up to the end of the month (due 18 March here; then 9 April).
        precondition(week.shown(.month, now: now, calendar: calendar).map(\.id) == [essay.id])
        week.tasks[0].due = now.addingTimeInterval(30 * 86400)
        precondition(week.shown(.month, now: now, calendar: calendar).isEmpty)
        week.plan = [PlanBlock(taskID: tidyUp.id, start: now.addingTimeInterval(86400), end: now.addingTimeInterval(86400 + 1500))]
        precondition(week.shown(.week, now: now, calendar: calendar) == [tidyUp])
        // A list shows its 大类 together, by deadline across them.
        var mixed = data
        mixed.categories?.append(CategoryInfo(name: "体检", listID: ids[1]))
        let checkup = WorkTask(title: "预约", category: "体检", estimate: 25, due: now)
        mixed.tasks.append(checkup)
        precondition(mixed.shown(.list(ids[1]), now: now) == [checkup, tidyUp])

        // 计入安排 off: never scheduled, out of the plan and the deadline sums. Pinning one brings only that one back.
        func planned(_ data: ParcelData) -> Set<UUID> { Set(Scheduler.generate(data, now: now).blocks.map(\.taskID)) }
        precondition(planned(data) == [essay.id, tidyUp.id, film.id, cafe.id])
        data.plan = Scheduler.generate(data, now: now).blocks
        var info = data.info("餐厅")
        info.planned = false
        precondition(data.saveCategory(info, replacing: "餐厅", now: now))
        precondition(!data.plan.contains { $0.taskID == cafe.id } && data.plan.contains { $0.taskID == essay.id })
        precondition(!planned(data).contains(cafe.id))
        data.tasks[3].pinned = true
        precondition(planned(data).contains(cafe.id))
        data.tasks[3].pinned = nil
        var study = data.info("课内作业")
        study.planned = false
        var idle = data
        idle.tasks[0].estimate = 5000
        precondition(Scheduler.pressure(idle, now: now) == .critical)
        precondition(idle.saveCategory(study, replacing: "课内作业", now: now))
        precondition(Scheduler.pressure(idle, now: now) == .calm && !idle.shown(.week, now: now).contains { $0.id == essay.id })
        // 种草 past a date stays; scheduled 想做 still expire.
        var old = data
        for index in [2, 3] { old.tasks[index].due = now.addingTimeInterval(-120 * 86400) }
        precondition(old.expiredWishes(now: now) == [film.id])

        // 打卡 and 记次数. Days change at 04:00.
        info = data.info("家务")
        info.type = .checkIn
        var habits = data
        precondition(habits.saveCategory(info, replacing: "家务", now: now))
        precondition(!planned(habits).contains(tidyUp.id) && habits.shown(.week, now: now).contains { $0.id == tidyUp.id })
        habits.toggleCheck(tidyUp.id, at: now)
        let night = calendar.date(from: DateComponents(year: 2027, month: 3, day: 11, hour: 2))!
        let day = Meals.day(of: now, calendar: calendar)
        precondition(habits.tasks[1].isChecked(on: day) && habits.tasks[1].checkCount(in: .weekOfYear, now: night) == 1)
        let restored = try ParcelData.decode(habits.encoded())
        precondition(restored == habits)
        precondition(!habits.unstartedTasks().contains(tidyUp.id))
        habits.toggleCheck(tidyUp.id, at: night)
        precondition(!habits.tasks[1].isChecked(on: day))
        habits.addCheck(tidyUp.id, at: now); habits.addCheck(tidyUp.id, at: now)
        precondition(habits.tasks[1].checkCount(in: .month, now: now) == 2)
        habits.removeLastCheck(tidyUp.id)
        precondition(habits.tasks[1].checks?.count == 1)

        // Renaming takes tasks and colour along; a taken name is refused.
        var renamed = data
        renamed.settings.categoryColors["家务"] = .purple
        info = renamed.info("家务")
        info.name = "餐厅"
        precondition(!renamed.saveCategory(info, replacing: "家务"))
        info.name = "家里的事"
        precondition(renamed.saveCategory(info, replacing: "家务"))
        precondition(renamed.tasks[1].category == "家里的事" && renamed.settings.color(for: "家里的事") == .purple && !renamed.needsFiling)
        renamed.removeCategory("家里的事")
        precondition(renamed.tasks.count == 4 && renamed.tasks[1].category == TaskCategory.unsorted)
        renamed.removeList(ids[0]); renamed.removeList(ids[2])
        precondition(renamed.lists?.map(\.id) == [ids[1], ids[2]] && renamed.info("课内作业").listID == nil)

        // Dragging in the sidebar: a 大类 joins the list it lands under, a list takes its 大类 along.
        var sidebar = data
        let lone = CategoryInfo(name: "待分类"), other = CategoryInfo(name: "杂项")
        sidebar.saveCategory(lone, replacing: nil); sidebar.saveCategory(other, replacing: nil)
        sidebar.tasks.append(WorkTask(title: "没分的", category: "待分类"))
        let c = { SidebarRow.category($0) }, l = { SidebarRow.list(ids[$0]) }
        precondition(sidebar.sidebarRows(folded: false) == [c("待分类"), c("杂项"), l(0), c("课内作业"), l(1), c("家务"), l(2), c("餐厅")])
        sidebar.moveSidebar(folded: false, from: 1, to: 3)
        precondition(sidebar.sidebarRows(folded: false) == [c("待分类"), l(0), c("杂项"), c("课内作业"), l(1), c("家务"), l(2), c("餐厅")])
        sidebar.moveSidebar(folded: false, from: 1, to: 6)
        precondition(sidebar.sidebarRows(folded: false) == [c("待分类"), l(1), c("家务"), l(0), c("杂项"), c("课内作业"), l(2), c("餐厅")])
        // Folded, a lone 大类 dropped among the lists stays on its own.
        sidebar.moveSidebar(folded: true, from: 0, to: 3)
        precondition(sidebar.info("待分类").listID == nil && sidebar.sidebarRows(folded: true) == [c("待分类"), l(1), l(0), l(2)])
        // Into 想做: its tasks turn optional, and one already past its date keeps living without it.
        sidebar.tasks[0].due = Date.now.addingTimeInterval(-86400)
        sidebar.moveSidebar(folded: false, from: 5, to: 8)
        precondition(sidebar.info("课内作业").listID == ids[2] && sidebar.tasks[0].isOptional == true && sidebar.tasks[0].due == nil)
        sidebar.moveSidebar(folded: false, from: 7, to: 0)
        precondition(sidebar.info("课内作业").listID == nil && sidebar.tasks[0].isOptional == nil)
        // A task added to a 大类 in 想做 is optional; one that leaves it isn't.
        sidebar.tasks.append(WorkTask(title: "新店", category: "餐厅"))
        sidebar.fileCategories()
        var moved = sidebar.tasks.last!
        precondition(moved.isOptional == true)
        moved.category = "家务"
        precondition(sidebar.optional(for: moved, was: sidebar.tasks.last) == nil && sidebar.optional(for: film, was: film) == true)

        // Dragged tasks keep their place.
        var order = ParcelData(tasks: ["甲", "乙", "丙"].map { WorkTask(title: $0, category: "家务", estimate: 25) })
        let abc = order.tasks.map(\.id)
        order.moveTask(abc[2], in: abc, to: 0)
        precondition(order.shown(.category("家务"), now: now).map(\.title) == ["丙", "甲", "乙"])
        // Lists stay on this device.
        let sent = String(decoding: try ParcelCodec.encoder().encode(ParcelSnapshot(data)), as: UTF8.self)
        precondition(!sent.contains("listID"))
        // A new user starts with the default 大类.
        var empty = ParcelData()
        empty.fileCategories()
        precondition(Set(empty.categories!.map(\.name)) == Set(TaskCategory.defaults) && !empty.needsFiling)
    }

    static func main() throws {
        try checkWelcome()
        try checkLists()
        try checkEventAlerts()
        try checkUndoImport()
        try checkClearUnstarted()
        try checkCategoryColors()
        try checkDataV2()
        try checkMergeRepairs()
        try checkRepeats()
        try checkTrips()
        try checkAssistantFields()
        try checkNextStep()
        try checkPlans()
        try checkImport()
        try checkQuickList()
        try checkProjectMerge()
        try checkTags()
        let sampleLink = ParcelAuth.base + "/auth/v1/verify?token=test&type=magiclink&redirect_to=com.pilecarrot.parcel.mobile%3A%2F%2Fauth%2Fcallback"
        precondition(ParcelAuth.mailURL(sampleLink) != nil)
        precondition(ParcelAuth.mailURL(sampleLink + "&redirect_to=https://example.org") == nil)
        precondition(ParcelAuth.mailURL(sampleLink.replacingOccurrences(of:ParcelAuth.base,with:"https://example.org")) == nil)
        precondition(ParcelAuth.nextSend([100], now:101) == 130)
        precondition(ParcelAuth.nextSend((1...10).map {Double($0*30)}, now:310) == 3630)
        precondition(ParcelAuth.nextSend((1...10).map {Double($0*30)}, now:3630) <= 3630)
        guard case .hourly = MailThrottle.reason(Data(#"{"msg":"email rate limit exceeded"}"#.utf8),retryAfter:nil),
              case .retry(27) = MailThrottle.reason(Data(#"{"msg":"after 27 seconds"}"#.utf8),retryAfter:nil) else { fatalError() }
        try checkTimeline()
        let history = (0..<20).map { ConversationTurn(role: .user, text: "turn \($0)") }
        precondition(ConversationTurn.recent(history).count == 12)
        precondition(ConversationTurn.recent(history).first?.text == "turn 8")
        let large = Array(repeating: ConversationTurn(role: .user, text: String(repeating: "中", count: 2000)), count: 4)
        precondition(ConversationTurn.recent(large).count == 3)
        let sample = Data("""
        {"tasks":[{"title":"Write report","estimateMinutes":50,"due":"2027-01-16T17:00:00+00:00","energy":"high","kind":"output","optional":false}],"reply":"Confirm"}
        """.utf8)
        let parsed = try JSONDecoder().decode(TaskParseResponse.self, from: sample)
        let proposed = try parsed.validatedTasks()
        precondition(proposed.count == 1 && proposed[0].estimate == 50 && proposed[0].energy == .high)
        var aiData = ParcelData()
        aiData.tasks += proposed
        try aiData.validate()
        let aiNow = ISO8601DateFormatter().date(from: "2027-01-15T09:00:00Z")!
        let aiPreview = Scheduler.generate(aiData, now: aiNow)
        precondition(!aiPreview.blocks.isEmpty && aiPreview.blocks.allSatisfy { $0.taskID == proposed[0].id })
        let malformed = TaskParseResponse(tasks: [.init(title: "Invalid", estimateMinutes: -4, due: nil, energy: "low", kind: "input", optional: false)], reply: "")
        do {
            _ = try malformed.validatedTasks()
            preconditionFailure("AI invalid estimates must be rejected")
        } catch AIError.invalidDraft { }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var session = FocusSession(title: "测试", mode: .work, created: start,
                                   total: 1800, runningSince: start)
        session.pause(at: start.addingTimeInterval(300))
        precondition(session.elapsed(at: start.addingTimeInterval(900)) == 300)
        session.runningSince = start.addingTimeInterval(900)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.startOfDay(for: start).addingTimeInterval(9 * 3600)
        let first = WorkTask(title: "准备", estimate: 120)
        let second = WorkTask(title: "交付", estimate: 30, due: now.addingTimeInterval(4 * 3600),
                              dependencies: [first.id])
        let fixed = FixedEvent(title: "会议", start: now.addingTimeInterval(30 * 60),
                               end: now.addingTimeInterval(60 * 60))
        var data = ParcelData(tasks: [second, first], events: [fixed], active: session)
        data.settings.estimateFactor = 1
        // Meals have checks of their own (mealChecks); keep them out of the way here.
        data.settings.meals = []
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
        precondition(firstBlocks.count == 5 && secondBlocks.count == 1)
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
        data.version = 3
        do {
            _ = try ParcelData.decode(data.encoded())
            preconditionFailure("未知备份版本应被拒绝")
        } catch DataError.invalid { }
        try schedulerV1Checks(calendar: calendar, day: calendar.startOfDay(for: start))
        try stepChecks(calendar: calendar, day: calendar.startOfDay(for: start))
        try pressureChecks(calendar: calendar, day: calendar.startOfDay(for: start))
        try moodChecks(calendar: calendar, day: calendar.startOfDay(for: start))
        try confessionChecks()
        greetingChecks()
        try inboxChecks(calendar: calendar, day: calendar.startOfDay(for: start))
        try mealChecks(calendar: calendar, day: calendar.startOfDay(for: start))
        try sleepChecks(calendar: calendar, day: calendar.startOfDay(for: start))
        try mealPlanChecks(calendar: calendar, day: calendar.startOfDay(for: start))
        print("Core checks passed")
    }

    static func schedulerV1Checks(calendar: Calendar, day: Date) throws {
        func at(_ hour: Double, plusDays: Int = 0) -> Date { day.addingTimeInterval(Double(plusDays) * 86400 + hour * 3600) }
        func minutes(_ blocks: [PlanBlock], from: Date, to: Date) -> Int {
            blocks.filter { $0.start >= from && $0.start < to }.reduce(0) { $0 + Int($1.end.timeIntervalSince($1.start) / 60) }
        }
        func open(_ change: (inout Settings) -> Void) -> Settings {
            var s = Settings()
            s.meals = []
            s.availableUntil = 21 * 60
            s.dailyPomodoroCap = 0
            s.fillRatio = 1
            s.estimateFactor = 1
            change(&s)
            return s
        }
        let today = (at(0), at(24))
        let long = WorkTask(title: "长任务", estimate: 2000)

        // Daily cap: 2 pomodoros of 25 minutes today, and the rest moves to later days.
        var data = ParcelData(tasks: [long], settings: open { $0.dailyPomodoroCap = 2 })
        var plan = Scheduler.generate(data, now: at(9), calendar: calendar).blocks
        precondition(minutes(plan, from: today.0, to: today.1) == 50)
        precondition(minutes(plan, from: at(24), to: at(48)) == 50)

        // Today, the fill ratio applies only to the time left.
        data.settings = open { $0.fillRatio = 0.5 }
        precondition(minutes(Scheduler.generate(data, now: at(18), calendar: calendar).blocks, from: today.0, to: today.1) == 90)
        // Focus done this morning is already behind us: it doesn't shrink the share of the evening.
        data.records = [FocusRecord(taskID: nil, date: at(10), seconds: 3600)]
        precondition(minutes(Scheduler.generate(data, now: at(18), calendar: calendar).blocks, from: today.0, to: today.1) == 90)
        data.records = []

        // Fill ratio: half of a three-hour window.
        data.settings = open { $0.windows = [TimeWindow(start: 9 * 60, end: 12 * 60)]; $0.fillRatio = 0.5 }
        plan = Scheduler.generate(data, now: at(9), calendar: calendar).blocks
        precondition(minutes(plan, from: today.0, to: today.1) == 90)

        // Focus already recorded today counts against the budget; a late night cuts today's cap by 30%.
        data.settings = open { $0.dailyPomodoroCap = 4 }
        data.records = [FocusRecord(taskID: nil, date: at(8), seconds: 1500)]
        precondition(minutes(Scheduler.generate(data, now: at(9), calendar: calendar).blocks, from: today.0, to: today.1) == 75)
        data.records = [FocusRecord(taskID: nil, date: at(2), seconds: 1500)]
        precondition(Scheduler.hadLateNight(data.records, day: day))
        precondition(minutes(Scheduler.generate(data, now: at(9), calendar: calendar).blocks, from: today.0, to: today.1) == 45)
        data.records = []

        // Windows: only inside them, and never past the wind-down time.
        data.settings = open { $0.windows = [TimeWindow(start: 10 * 60, end: 12 * 60), TimeWindow(start: 20 * 60, end: 1440)] }
        plan = Scheduler.generate(data, now: at(9), calendar: calendar).blocks.filter { $0.start < today.1 }
        precondition(!plan.isEmpty)
        precondition(plan.allSatisfy { ($0.start >= at(10) && $0.end <= at(12)) || ($0.start >= at(20) && $0.end <= at(22.5)) })
        precondition(plan.contains { $0.start >= at(20) })

        // The budget is used from the start of the day, not saved for the peak hours.
        data = ParcelData(tasks: [long], settings: open { $0.dailyPomodoroCap = 2 })
        plan = Scheduler.generate(data, now: at(9), calendar: calendar).blocks.filter { $0.start < today.1 }
        precondition(plan.count == 2 && plan.allSatisfy { $0.end <= at(12) })

        // Off-peak, the less important light task goes first ...
        let morning = { (s: inout Settings) in s.windows = [TimeWindow(start: 9 * 60, end: 12 * 60)] }
        var hard = WorkTask(title: "写报告", estimate: 50, priority: 3, energy: .high)
        var easy = WorkTask(title: "整理资料", estimate: 50, priority: 1)
        data = ParcelData(tasks: [hard, easy], settings: open(morning))
        precondition(Scheduler.generate(data, now: at(9), calendar: calendar).blocks.first?.taskID == easy.id)
        // ... unless the demanding one is due today, even when the peak comes first.
        data.tasks[0].due = at(12)
        precondition(Scheduler.generate(data, now: at(9), calendar: calendar).blocks.first?.taskID == hard.id)
        data.settings = open { $0.dailyPomodoroCap = 2 }
        plan = Scheduler.generate(data, now: at(9), calendar: calendar).blocks
        precondition(plan.prefix(2).allSatisfy { $0.taskID == hard.id && $0.end <= at(12) })
        // In the peak, the less important demanding task goes first.
        hard.priority = 1
        easy.priority = 3
        data = ParcelData(tasks: [hard, easy], settings: open { $0.dailyPomodoroCap = 1 })
        plan = Scheduler.generate(data, now: at(15), calendar: calendar).blocks.filter { $0.start < today.1 }
        precondition(plan.count == 1 && plan[0].taskID == hard.id && plan[0].start >= at(15))
        data.settings = open(morning)
        precondition(Scheduler.generate(data, now: at(9), calendar: calendar).blocks.first?.taskID == easy.id)
        // ... unless the light one is due today.
        data.settings = open { _ in }
        data.tasks[1].due = at(20)
        precondition(Scheduler.generate(data, now: at(15), calendar: calendar).blocks.first?.taskID == easy.id)

        // ... but only among tasks equally urgent: a light task with a deadline beats a demanding one without.
        let essay = WorkTask(title: "读申请要求", estimate: 50, due: at(12, plusDays: 20))
        let side = WorkTask(title: "做作品集", estimate: 50, kind: .output)
        data = ParcelData(tasks: [side, essay], settings: open { $0.dailyPomodoroCap = 2 })
        plan = Scheduler.generate(data, now: at(9), calendar: calendar).blocks.filter { $0.start < today.1 }
        precondition(plan.allSatisfy { $0.taskID == essay.id })
        // ... and work due within a week comes before work due later.
        let soon = WorkTask(title: "下周截止", estimate: 50, due: at(12, plusDays: 5))
        let later2 = WorkTask(title: "月底截止", estimate: 50, kind: .output, due: at(12, plusDays: 20))
        data = ParcelData(tasks: [later2, soon], settings: open { $0.dailyPomodoroCap = 2 })
        plan = Scheduler.generate(data, now: at(9), calendar: calendar).blocks.filter { $0.start < today.1 }
        precondition(plan.allSatisfy { $0.taskID == soon.id })

        // No block shorter than 15 minutes just to use up the budget.
        data = ParcelData(tasks: [long], settings: open { $0.dailyPomodoroCap = 1; $0.work = 25 })
        data.records = [FocusRecord(taskID: nil, date: at(8), seconds: 15 * 60)]
        precondition(Scheduler.generate(data, now: at(9), calendar: calendar).blocks.allSatisfy { $0.start >= at(24) })
        data.records = [FocusRecord(taskID: nil, date: at(8), seconds: 10 * 60)]
        precondition(minutes(Scheduler.generate(data, now: at(9), calendar: calendar).blocks, from: today.0, to: today.1) == 15)

        // A tail under 15 minutes joins the block before it instead of becoming its own block.
        data = ParcelData(tasks: [WorkTask(title: "小事", estimate: 38)], settings: open { _ in })
        plan = Scheduler.generate(data, now: at(9), calendar: calendar).blocks
        precondition(plan.count == 1 && minutes(plan, from: today.0, to: today.1) == 38)

        // Chores get no buffer and don't use the focus budget.
        let cook = WorkTask(title: "买菜做饭", estimate: 90, kind: .chore, due: at(20))
        data = ParcelData(tasks: [cook, long], settings: open { $0.dailyPomodoroCap = 6 })
        precondition(data.remaining(data.tasks[0]) == 90)
        plan = Scheduler.generate(data, now: at(16), calendar: calendar).blocks
        precondition(minutes(plan.filter { $0.taskID == cook.id }, from: today.0, to: today.1) == 90)
        precondition(minutes(plan.filter { $0.taskID == long.id }, from: today.0, to: today.1) == 150)
        // ... and chore time already done doesn't count as focus either.
        data.records = [FocusRecord(taskID: cook.id, date: at(10), seconds: 3600)]
        precondition(minutes(Scheduler.generate(data, now: at(16), calendar: calendar).blocks.filter { $0.taskID == long.id },
                             from: today.0, to: today.1) == 150)
        // ... so they still fit when the day's focus is used up.
        data.records = [FocusRecord(taskID: nil, date: at(10), seconds: 150 * 60)]
        precondition(minutes(Scheduler.generate(data, now: at(16), calendar: calendar).blocks.filter { $0.taskID == cook.id },
                             from: today.0, to: today.1) == 90)

        // ... but they do take free time, so the fill-ratio share shrinks: half of 3 hours, minus half of a 30-minute chore.
        data = ParcelData(tasks: [WorkTask(title: "倒垃圾", estimate: 30, kind: .chore, due: at(21)), long],
                          settings: open { $0.fillRatio = 0.5 })
        plan = Scheduler.generate(data, now: at(18), calendar: calendar).blocks.filter { $0.taskID == long.id }
        precondition(minutes(plan, from: today.0, to: today.1) == 75)

        // Blocks from different passes still keep a break between them.
        data = ParcelData(tasks: [WorkTask(title: "长任务", estimate: 2000)], settings: open { $0.work = 30 })
        plan = Scheduler.generate(data, now: at(9), calendar: calendar).blocks
        precondition(zip(plan, plan.dropFirst()).allSatisfy { $1.start.timeIntervalSince($0.end) >= Double(data.settings.breakMinutes * 60) })

        // A prerequisite split between the peak and the morning is done only after its last block.
        let prep = WorkTask(title: "前置", estimate: 100)
        let follow = WorkTask(title: "后续", estimate: 25, dependencies: [prep.id])
        data = ParcelData(tasks: [prep, follow], settings: open {
            $0.windows = [TimeWindow(start: 9 * 60, end: 10 * 60), TimeWindow(start: 15 * 60, end: 17 * 60)]
            $0.fillRatio = 1
            $0.dailyPomodoroCap = 0
        })
        plan = Scheduler.generate(data, now: at(9), calendar: calendar).blocks
        precondition(plan.filter { $0.taskID == prep.id }.contains { $0.start >= at(15) })
        precondition(plan.first { $0.taskID == follow.id }!.start >= plan.filter { $0.taskID == prep.id }.last!.end)

        // Work without a deadline: planned a week ahead at most, and one category takes at most half a day.
        let parcelA = WorkTask(title: "开发 A", category: "Parcel", estimate: 5000)
        let parcelB = WorkTask(title: "开发 B", category: "Parcel", estimate: 5000)
        let resume = WorkTask(title: "简历", category: "求职", estimate: 5000, priority: 1)
        data = ParcelData(tasks: [parcelA, parcelB, resume], settings: open { $0.dailyPomodoroCap = 4 })
        plan = Scheduler.generate(data, now: at(9), calendar: calendar).blocks
        let parcelIDs: Set = [parcelA.id, parcelB.id]
        for offset in 0..<7 {
            let dayPlan = plan.filter { $0.start >= at(0, plusDays: offset) && $0.start < at(24, plusDays: offset) }
            precondition(minutes(dayPlan.filter { parcelIDs.contains($0.taskID) }, from: at(0, plusDays: offset), to: at(24, plusDays: offset)) == 50)
            precondition(minutes(dayPlan.filter { $0.taskID == resume.id }, from: at(0, plusDays: offset), to: at(24, plusDays: offset)) == 50)
        }
        precondition(plan.allSatisfy { $0.start < at(0, plusDays: Scheduler.openTaskDays) })
        // A deadline lifts both limits.
        data.tasks[0].due = at(12, plusDays: 10)
        plan = Scheduler.generate(data, now: at(9), calendar: calendar).blocks
        precondition(minutes(plan.filter { $0.taskID == parcelA.id }, from: today.0, to: today.1) == 100)
        precondition(plan.contains { $0.start >= at(0, plusDays: Scheduler.openTaskDays) })

        // A deadline beyond the 21-day horizon still ranks ahead of a task without one.
        let later = WorkTask(title: "下月截止", estimate: 25, priority: 1, due: at(9, plusDays: 30))
        let open1 = WorkTask(title: "没有截止", estimate: 25, priority: 3)
        data = ParcelData(tasks: [open1, later], settings: open { _ in })
        precondition(Scheduler.generate(data, now: at(9), calendar: calendar).blocks.first?.taskID == later.id)

        // Missed or overflowing work without a deadline waits quietly; a deadline at risk still warns.
        let someday = WorkTask(title: "以后再说", estimate: 10000)
        data = ParcelData(tasks: [someday], settings: open { $0.dailyPomodoroCap = 6; $0.fillRatio = 0.6; $0.estimateFactor = 1.5 })
        precondition(Scheduler.generate(data, now: at(9), calendar: calendar).warnings.isEmpty)
        data.tasks[0].due = at(10, plusDays: 1)
        precondition(Scheduler.generate(data, now: at(9), calendar: calendar).warnings.contains { $0.contains("截止前的可用时间不足") })

        // Estimates are minimums: plan 1.5x, 2.5x for unfamiliar work, or what past tasks in the category took.
        var buffered = ParcelData(tasks: [WorkTask(title: "画情绪板", category: "设计", estimate: 100)])
        precondition(buffered.remaining(buffered.tasks[0]) == 150)
        buffered.tasks[0].unfamiliar = true
        precondition(buffered.remaining(buffered.tasks[0]) == 250)
        buffered.tasks[0].unfamiliar = nil
        let past = [WorkTask(title: "旧情绪板", category: "设计", status: .done, estimate: 100),
                    WorkTask(title: "旧草图", category: "设计", status: .done, estimate: 100),
                    WorkTask(title: "陌生的", category: "设计", status: .done, estimate: 100, unfamiliar: true)]
        buffered.tasks += past
        buffered.records = [FocusRecord(taskID: past[0].id, seconds: 120 * 60), FocusRecord(taskID: past[1].id, seconds: 140 * 60),
                            FocusRecord(taskID: past[2].id, seconds: 400 * 60)]
        precondition(abs(buffered.learnedFactor(category: "设计")! - 1.3) < 1e-9)
        precondition(buffered.remaining(buffered.tasks[0]) == 130)
        precondition(buffered.learnedFactor(category: "金融") == nil)
        // Familiarity is judged from titles once a category has two finished tasks.
        let fresh = WorkTask(title: "写课程周报", category: "设计", estimate: 100)
        precondition(buffered.isUnfamiliar(fresh) && buffered.remaining(fresh) == 250)
        precondition(!buffered.isUnfamiliar(WorkTask(title: "写课程周报", category: "金融", estimate: 100)))
        precondition(!buffered.isUnfamiliar(WorkTask(title: "买菜", category: "设计", estimate: 30, kind: .chore)))
        precondition(ParcelData.similar("项目一 Moodboard", "项目二 moodboard"))
        precondition(!ParcelData.similar("项目一报告", "项目二海报"))
        // Work beyond the estimate stays startable while it is inside the buffer.
        buffered.records.append(FocusRecord(taskID: buffered.tasks[0].id, seconds: 100 * 60))
        precondition(buffered.remaining(buffered.tasks[0]) == 30)

        // Optional tasks (想做) only go in the wish window (19:30–21:00), never warn, and don't use the budget.
        func overlaps(_ block: PlanBlock, _ from: Date, _ to: Date) -> Bool { block.start < to && block.end > from }
        let maybe = WorkTask(title: "备选申请", estimate: 50, isOptional: true, due: at(12, plusDays: 1))
        let must = WorkTask(title: "必做", estimate: 50)
        data = ParcelData(tasks: [maybe, must], settings: open { $0.dailyPomodoroCap = 2 })
        plan = Scheduler.generate(data, now: at(9), calendar: calendar).blocks
        precondition(plan.filter { $0.taskID == must.id }.count == 2)
        precondition(plan.filter { $0.taskID == maybe.id }.map(\.start) == [at(19.5)])
        precondition(plan.filter { $0.taskID == maybe.id }.allSatisfy { $0.end <= at(21) })
        data.tasks[0].due = at(9.5)
        data.tasks[0].estimate = 500
        precondition(Scheduler.generate(data, now: at(9), calendar: calendar).warnings.isEmpty)
        // A day the window gets a wish, required work stays out of it; without wishes it is ordinary time.
        let film = WorkTask(title: "看电影", estimate: 30, isOptional: true)
        data = ParcelData(tasks: [film, long], settings: open { _ in })
        plan = Scheduler.generate(data, now: at(9), calendar: calendar).blocks.filter { $0.start < today.1 }
        precondition(plan.contains { $0.taskID == film.id && $0.start == at(19.5) })
        precondition(!plan.contains { $0.taskID == long.id && overlaps($0, at(19.5), at(21)) })
        data.tasks.removeAll { $0.id == film.id }
        plan = Scheduler.generate(data, now: at(9), calendar: calendar).blocks.filter { $0.start < today.1 }
        precondition(plan.contains { overlaps($0, at(19.5), at(21)) })
        // Safety: due tomorrow 21:00 with 720 + 720 minutes of budget before it. 3 × 400 fits, 3 × 500 doesn't;
        // then wishes wait and required work takes the window.
        let exam = WorkTask(title: "复习", estimate: 400, due: at(21, plusDays: 1))
        data = ParcelData(tasks: [film, exam], settings: open { _ in })
        precondition(Scheduler.wishesAllowed(data, now: at(9), calendar: calendar))
        data.tasks[1].estimate = 500
        precondition(!Scheduler.wishesAllowed(data, now: at(9), calendar: calendar))
        plan = Scheduler.generate(data, now: at(9), calendar: calendar).blocks
        precondition(!plan.contains { $0.taskID == film.id })
        data.tasks[1].estimate = 700   // 9:00–20:40 today: it needs the window
        plan = Scheduler.generate(data, now: at(9), calendar: calendar).blocks
        precondition(plan.contains { $0.taskID == exam.id && overlaps($0, at(19.5), at(21)) })
        data.tasks[1].estimate = 500
        // Work already done counts; the planning buffer doesn't.
        data.records = [FocusRecord(taskID: exam.id, seconds: 100 * 60)]
        data.settings.estimateFactor = 2
        precondition(Scheduler.wishesAllowed(data, now: at(9), calendar: calendar))
        data.records = []
        data.settings.wishSafetyFactor = 2
        precondition(Scheduler.wishesAllowed(data, now: at(9), calendar: calendar))

        // An unfinished wish is deleted 90 days after its deadline day (days change at 04:00);
        // 0 means when that day ends, -1 never. Done wishes and required tasks stay.
        var wishes = ParcelData(tasks: [WorkTask(title: "看展", estimate: 60, isOptional: true, due: at(12)),
                                        WorkTask(title: "作业", estimate: 60, due: at(12)),
                                        WorkTask(title: "已看", status: .done, estimate: 60, isOptional: true, due: at(12))])
        let film2 = wishes.tasks[0].id
        precondition(wishes.expiredWishes(now: at(3, plusDays: 91), calendar: calendar).isEmpty)
        precondition(wishes.expiredWishes(now: at(5, plusDays: 91), calendar: calendar) == [film2])
        // The old default of a week becomes three months.
        wishes.settings.wishExpiryDays = 7
        let longer = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(wishes.settings))
        precondition(longer.wishExpiryDays == 90 && longer.isValid)
        wishes.settings.wishExpiryDays = 0
        precondition(wishes.expiredWishes(now: at(23), calendar: calendar).isEmpty)
        precondition(wishes.expiredWishes(now: at(4, plusDays: 1), calendar: calendar) == [film2])
        wishes.settings.wishExpiryDays = -1
        precondition(wishes.expiredWishes(now: at(5, plusDays: 300), calendar: calendar).isEmpty)
        // Deleting takes subtasks along when asked, and clears plan blocks and dependencies.
        let step = WorkTask(title: "买票", parentTaskID: film2, estimate: 10)
        wishes.tasks.append(step)
        wishes.tasks[1].dependencies = [step.id]
        wishes.plan = [PlanBlock(taskID: step.id, start: at(10), end: at(11))]
        wishes.removeTask(film2, withSubtasks: true)
        precondition(wishes.tasks.count == 2 && wishes.plan.isEmpty && wishes.tasks[0].dependencies.isEmpty)
        try wishes.validate()

        // Backups made before v1 decode with the new defaults; invalid settings are rejected.
        var old = try JSONSerialization.jsonObject(with: ParcelData().encoded()) as! [String: Any]
        var oldSettings = old["settings"] as! [String: Any]
        for key in ["windows", "dailyPomodoroCap", "fillRatio", "peakFrom", "peakUntil", "windDown", "lateNightFactor",
                    "estimateFactor", "unfamiliarFactor"] {
            oldSettings.removeValue(forKey: key)
        }
        old["settings"] = oldSettings
        let decoded = try ParcelData.decode(JSONSerialization.data(withJSONObject: old))
        precondition(decoded.settings == Settings())
        var bad = ParcelData()
        bad.settings.windows = [TimeWindow(start: 600, end: 720), TimeWindow(start: 700, end: 800)]
        do {
            try bad.validate()
            preconditionFailure("重叠的时间窗应被拒绝")
        } catch DataError.invalid { }
    }

    static func stepChecks(calendar: Calendar, day: Date) throws {
        func at(_ hour: Double, plusDays: Int = 0) -> Date { day.addingTimeInterval(Double(plusDays) * 86400 + hour * 3600) }
        var settings = Settings()
        settings.meals = []
        settings.dailyPomodoroCap = 0
        settings.fillRatio = 1
        settings.estimateFactor = 1

        // Blocks are one pomodoro of the global length, whatever an old task stored.
        var data = ParcelData(tasks: [WorkTask(title: "旧任务", estimate: 100, segment: 60)], settings: settings)
        var plan = Scheduler.generate(data, now: at(9), calendar: calendar).blocks
        precondition(plan.count == 4 && plan.allSatisfy { $0.end.timeIntervalSince($0.start) == 25 * 60 })
        // A chore is planned in one go.
        data.tasks = [WorkTask(title: "大扫除", estimate: 90, kind: .chore, due: at(21))]
        plan = Scheduler.generate(data, now: at(9), calendar: calendar).blocks
        precondition(plan.count == 1 && plan[0].end.timeIntervalSince(plan[0].start) == 90 * 60)
        precondition(data.segment(for: data.tasks[0]) == 90)

        // A subtask without a deadline works to its parent's, so it beats demanding open work in the peak.
        let parent = WorkTask(title: "申请", estimate: 25, due: at(12, plusDays: 3))
        var read = WorkTask(title: "读要求", parentTaskID: parent.id, estimate: 25)
        read.energy = .low
        let write = WorkTask(title: "写陈述", parentTaskID: parent.id, estimate: 50, dependencies: [read.id])
        let open = WorkTask(title: "作品集", estimate: 5000, kind: .output)
        data = ParcelData(tasks: [open, write, parent, read], settings: settings)
        precondition(data.due(of: write) == parent.due && data.due(of: open) == nil)
        plan = Scheduler.generate(data, now: at(15), calendar: calendar).blocks
        precondition(plan.first?.taskID == read.id)
        precondition(plan.filter { $0.taskID != open.id }.allSatisfy { $0.end <= parent.due! })
        // Too much work for the parent's deadline gets a warning on the subtask.
        data.tasks[1].estimate = 10000
        precondition(Scheduler.generate(data, now: at(15), calendar: calendar).warnings.contains { $0.hasPrefix("写陈述") })
        data.tasks[1].estimate = 50

        // Steps come in dependency order; a parent's pomodoros are its steps' together.
        precondition(data.steps(of: parent).map(\.id) == [read.id, write.id])
        precondition(data.plannedPomodoros(for: parent) == 3 && data.plannedPomodoros(for: read) == 1)
        // Starting the parent starts the step that can be done now ...
        precondition(data.currentStep(of: parent, now: at(9))?.id == read.id)
        data.setDone(read.id, true, at: at(10))
        precondition(data.currentStep(of: parent, now: at(11))?.id == write.id)
        precondition(abs(data.progress(of: parent) - 1.0 / 3) < 1e-9 && data.progress(of: data.tasks.first { $0.id == read.id }!) == 1)
        // ... or the one planned soonest, when two can be done.
        let check = WorkTask(title: "查格式", parentTaskID: parent.id, estimate: 25)
        data.tasks.append(check)
        data.plan = [PlanBlock(taskID: check.id, start: at(12), end: at(12.5)),
                     PlanBlock(taskID: write.id, start: at(14), end: at(14.5))]
        precondition(data.currentStep(of: parent, now: at(11))?.id == check.id)
        data.plan = []

        // A parent is done when all its steps are, at the time of the last one.
        precondition(!data.isDone(parent))
        data.setDone(write.id, true, at: at(11))
        data.plan = [PlanBlock(taskID: check.id, start: at(14), end: at(14.5))]
        data.setDone(check.id, true, at: at(13))
        precondition(data.plan.isEmpty)
        precondition(data.isDone(data.tasks.first { $0.id == parent.id }!))
        precondition(data.doneAt(data.tasks.first { $0.id == parent.id }!) == at(13))
        precondition(data.currentStep(of: parent, now: at(14)) == nil)
        // Reopening a step reopens its parent; finishing the parent finishes its steps.
        data.setDone(parent.id, true, at: at(15))
        data.setDone(write.id, false)
        precondition(!data.isDone(data.tasks.first { $0.id == parent.id }!))
        precondition(data.tasks.first { $0.id == read.id }!.completedAt == at(10))
        data.setDone(parent.id, true, at: at(16))
        precondition(data.subtasks(of: parent).allSatisfy { $0.status == .done })
        precondition(data.tasks.first { $0.id == read.id }!.completedAt == at(10))
        precondition(data.tasks.first { $0.id == write.id }!.completedAt == at(16))
    }

    /// Dragged step order, blocks nobody worked on, and the timer's quick first minutes.
    static func inboxChecks(calendar: Calendar, day: Date) throws {
        func at(_ hour: Double) -> Date { day.addingTimeInterval(hour * 3600) }
        let project = WorkTask(title: "作品集", category: "学业")
        let a = WorkTask(title: "A", parentTaskID: project.id, estimate: 25)
        let b = WorkTask(title: "B", parentTaskID: project.id, estimate: 25)
        let c = WorkTask(title: "C", parentTaskID: project.id, estimate: 25, dependencies: [a.id])
        var settings = Settings()
        settings.meals = []
        settings.estimateFactor = 1
        var data = ParcelData(tasks: [project, a, b, c], settings: settings)
        func order(_ d: ParcelData) -> [String] { d.steps(of: project).map(\.title) }
        precondition(order(data) == ["A", "B", "C"])
        precondition(data.moveSteps(of: project, from: [1], to: 0) && order(data) == ["B", "A", "C"])
        precondition(data.moveSteps(of: project, from: [0], to: 3) && order(data) == ["A", "C", "B"])
        // C needs A first: it stays behind A, and the caller is told.
        precondition(!data.moveSteps(of: project, from: [1], to: 0) && order(data) == ["A", "C", "B"])
        precondition(!data.moveSteps(of: project, from: [7], to: 0))
        try data.validate()
        let reopened = try ParcelData.decode(data.encoded())
        precondition(order(reopened) == ["A", "C", "B"])
        // The plan follows the dragged order when nothing else tells the steps apart.
        data.tasks.removeAll { $0.id == c.id }
        for (from, to, first) in [(1, 0, b.id), (0, 2, a.id)] {
            precondition(data.moveSteps(of: project, from: [from], to: to))
            precondition(Scheduler.generate(data, now: at(10), calendar: calendar).blocks.first?.taskID == first)
        }
        precondition(data.lockedCategory(project: project.id) == "学业" && data.lockedCategory(project: nil) == nil)

        let block = PlanBlock(taskID: a.id, start: at(10), end: at(10.5))
        precondition(!data.isMissed(block, now: at(10.25)) && data.isMissed(block, now: at(11)))
        data.records = [FocusRecord(taskID: b.id, date: at(10), seconds: 1500), FocusRecord(taskID: a.id, date: at(12), seconds: 1500)]
        precondition(data.isMissed(block, now: at(13)))
        data.records.append(FocusRecord(taskID: a.id, date: at(10.2), seconds: 600))
        precondition(!data.isMissed(block, now: at(13)))

        func shown(_ t: Double, _ total: Double = 1500) -> Double { FocusSession.shownProgress(elapsed: t, total: total) }
        precondition(shown(0) == 0 && abs(shown(30) - 0.05) < 1e-9 && abs(shown(120) - 0.1) < 1e-9 && shown(1500) == 1)
        for total in [60.0, 300, 1200, 1500, 3000] {
            var last = 0.0
            for t in stride(from: 0, through: total, by: 5) {
                precondition(shown(t, total) >= last && shown(t, total) >= t / total - 1e-9)
                last = shown(t, total)
            }
            precondition(last == 1)
        }
    }

    static func moodChecks(calendar: Calendar, day: Date) throws {
        func at(_ hour: Double, plusDays: Int = 0) -> Date { day.addingTimeInterval(Double(plusDays) * 86400 + hour * 3600) }
        var settings = Settings()
        settings.meals = []
        settings.estimateFactor = 1
        let light = WorkTask(title: "整理", estimate: 25, energy: .low)
        let hard = WorkTask(title: "写论文", estimate: 25, energy: .high)
        var data = ParcelData(tasks: [light, hard], settings: settings)
        let now = at(10)   // outside the peak: light first when normal
        func first(_ d: ParcelData) -> UUID? { Scheduler.generate(d, now: now, calendar: calendar).blocks.first?.taskID }
        precondition(data.mood(now: now, calendar: calendar) == 0 && first(data) == light.id)
        data.setMood(1, now: now, calendar: calendar)
        precondition(first(data) == hard.id)
        data.setMood(-2, now: now, calendar: calendar)
        precondition(first(data) == light.id)
        // Only today: tomorrow it is normal again, and the level stays in range.
        precondition(data.mood(now: at(10, plusDays: 1), calendar: calendar) == 0)
        data.setMood(9, now: now, calendar: calendar)
        precondition(data.mood(now: now, calendar: calendar) == 2)
        // The hardest first at the top: of two demanding tasks, the one with more left.
        let big = WorkTask(title: "大作业", estimate: 100, energy: .high)
        var challenge = ParcelData(tasks: [light, hard, big], settings: settings)
        challenge.setMood(2, now: now, calendar: calendar)
        precondition(first(challenge) == big.id)
        // Budget: 6 pomodoros normally, half when very reluctant.
        var many = ParcelData(tasks: [WorkTask(title: "很多", estimate: 600, energy: .low)], settings: settings)
        let normal = Scheduler.generate(many, now: at(9), calendar: calendar).blocks.filter { $0.start < at(24) }.count
        many.setMood(-2, now: at(9), calendar: calendar)
        let reluctant = Scheduler.generate(many, now: at(9), calendar: calendar).blocks.filter { $0.start < at(24) }.count
        precondition(normal == 6 && reluctant == 3)
        // Each pomodoro eases it one step towards normal.
        data.setMood(-2, now: now, calendar: calendar)
        data.easeMood(now: now, calendar: calendar)
        precondition(data.mood(now: now, calendar: calendar) == -1)
        data.easeMood(now: now, calendar: calendar)
        data.easeMood(now: now, calendar: calendar)
        precondition(data.mood(now: now, calendar: calendar) == 0)
        // Old backups decode without it.
        let reopened = try ParcelData.decode(ParcelData().encoded())
        precondition(reopened.mood == nil)
    }

    static func confessionChecks() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 3, day: 1, hour: 12))!
        var random = SystemRandomNumberGenerator()
        var data = ParcelData()
        precondition(data.drawConfession(now: now, using: &random) == nil)
        precondition(!data.confess("  ") && !data.confess(String(repeating: "字", count: 31)))
        precondition(data.confess(String(repeating: "字", count: 30), at: now))
        // A single line may repeat; with more, it always changes and everything comes up.
        let only = data.drawConfession(now: now, using: &random)
        precondition(only != nil && data.drawConfession(now: now, using: &random) == only)
        for i in 0..<5 { data.confess("第\(i)句", at: now.addingTimeInterval(-Double(i) * 90 * 86400)) }
        var last = only, seen = Set<UUID>()
        for i in 1...600 {
            let next = data.drawConfession(now: now.addingTimeInterval(Double(i) * 60), using: &random)
            precondition(next != nil && next != last)
            last = next
            seen.insert(next!)
        }
        precondition(seen.count == 6)
        // The Today card shows the line the next pomodoro will, and looking doesn't use it up.
        let later = now.addingTimeInterval(86400)
        let peek = data.nextConfession(now: later)
        precondition(peek != nil && peek?.id != last && data.nextConfession(now: later) == peek)
        var drawn = data
        precondition(drawn.drawConfession(now: later) == peek?.id && drawn.nextConfession(now: later)?.id != peek?.id)
        precondition(calendar.dateComponents([.day, .hour, .minute], from: WorkTask.endOfDay(now, calendar: calendar))
                     == DateComponents(day: 1, hour: 23, minute: 59))
        // Newer and more helpful lines weigh more, the second only a little.
        let old = Confession(text: "旧", at: now.addingTimeInterval(-365 * 86400)), fresh = Confession(text: "新", at: now)
        var helped = old
        helped.finished = 100
        precondition(fresh.weight(now: now) > helped.weight(now: now) && helped.weight(now: now) > old.weight(now: now))
        precondition(helped.weight(now: now) <= old.weight(now: now) * 1.5 + 0.001)
        data.creditConfession(only)
        precondition(data.confession(only)?.finished == 1)
        // A line about something else than the task stays away; vague lines and tasks go with anything.
        var topical = ParcelData()
        topical.confess("我很想学设计", at: now)
        let party = WorkTask(title: "周末吃火锅", category: "社交"), study = WorkTask(title: "作品集排版"), vague = WorkTask(title: "整理一下")
        topical.tasks = [party, study, vague]
        precondition(topical.nextConfession(for: party.id, now: now) == nil)
        precondition(topical.nextConfession(for: study.id, now: now) != nil && topical.nextConfession(for: vague.id, now: now) != nil
                     && topical.nextConfession(now: now) != nil)
        // A step without a category goes by its project's.
        var step = WorkTask(title: "订位子")
        step.parentTaskID = party.id
        topical.tasks.append(step)
        precondition(topical.nextConfession(for: step.id, now: now) == nil)
        topical.confess("好累", at: now)
        for i in 0..<20 {
            precondition(topical.confession(topical.drawConfession(for: party.id, now: now.addingTimeInterval(Double(i) * 3600)))?.text == "好累")
        }
        // Deadline colours go by calendar days.
        func urgency(_ days: Double) -> DueUrgency { DueUrgency(due: now.addingTimeInterval(days * 86400), now: now, calendar: calendar) }
        precondition(urgency(-0.01) == .overdue && urgency(0.1) == .soon && urgency(3) == .soon && urgency(3.4) == .soon)
        precondition(urgency(4) == .week && urgency(7) == .week && urgency(8) == .far)
        // A hidden line never comes up.
        for i in data.confessions!.indices { data.confessions![i].hidden = true }
        precondition(data.drawConfession(now: now, using: &random) == nil && data.confession(only) == nil)
        func intro(_ y: Int, _ m: Int, _ d: Int, _ h: Int) -> String {
            Confession(text: "", at: calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!).intro(now: now, calendar: calendar)
        }
        precondition(intro(2026, 2, 3, 8) == "2月3日的早上，你曾经说过：" && intro(2025, 12, 3, 22) == "2025年12月3日的夜晚，你曾经说过：")
        // In backups, not in what is synced; a sync leaves them alone.
        let reopened = try ParcelData.decode(data.encoded())
        precondition(reopened.confessions?.count == 6)
        let sent = String(decoding: try ParcelCodec.encoder().encode(ParcelSnapshot(data, includeLife: true)), as: UTF8.self)
        precondition(!sent.contains("confession") && !sent.contains("第1句"))
        let merged = try data.merging(ParcelData())
        precondition(merged.confessions == data.confessions)
    }

    static func greetingChecks() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func at(_ hour: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: 3, day: 1, hour: hour))! }
        func hello(_ style: AssistantTone.Style, _ hour: Int, name: String = "", done: Int = 0, next: (title: String, start: Date)? = nil) -> String {
            AssistantPreferences(tone: .init(style: style), name: name).greeting(now: at(hour), doneToday: done, next: next, calendar: calendar)
        }
        precondition(hello(.butler, 8) == "指挥官，早上好。您有什么任务需要记录吗？")
        precondition(hello(.standard, 20, name: "小圆", done: 2).hasPrefix("小圆，今天辛苦了！"))
        precondition(hello(.standard, 20).hasPrefix("指挥官，晚上好！"))
        precondition(hello(.cat, 14, next: ("组会", at(15))) == "指挥官，下午好喵！15:00 有「组会」。有什么要记的喵？")
        for style in AssistantTone.Style.allCases { precondition(hello(style, 1).contains("夜") && hello(style, 23).contains("夜")) }
    }

    static func pressureChecks(calendar: Calendar, day: Date) throws {
        func at(_ hour: Double, plusDays: Int = 0) -> Date { day.addingTimeInterval(Double(plusDays) * 86400 + hour * 3600) }
        var settings = Settings()
        settings.meals = []
        settings.estimateFactor = 1
        // Default budget: 6 pomodoros a day (150 minutes); 9:00–21:00 at 0.6 is 432, so the cap rules.
        func pressure(_ tasks: [WorkTask], events: [FixedEvent] = []) -> Scheduler.Pressure {
            Scheduler.pressure(ParcelData(tasks: tasks, events: events, settings: settings), now: at(9), calendar: calendar)
        }
        precondition(pressure([]) == .calm)
        // Due at the end of day 3: four days of 150 minutes = 600.
        let due = at(23, plusDays: 3)
        precondition(pressure([WorkTask(title: "报告", estimate: 300, due: due)]) == .calm)        // 50%
        precondition(pressure([WorkTask(title: "报告", estimate: 450, due: due)]) == .tight)       // 75%
        precondition(pressure([WorkTask(title: "报告", estimate: 550, due: due)]) == .critical)    // 92%
        // Work spread over two deadlines adds up.
        precondition(pressure([WorkTask(title: "A", estimate: 250, due: due),
                               WorkTask(title: "B", estimate: 200, due: due.addingTimeInterval(-3600))]) == .tight)
        // Open-ended, optional and chore work doesn't count.
        precondition(pressure([WorkTask(title: "作品集", estimate: 10000),
                               WorkTask(title: "备选", estimate: 550, isOptional: true, due: due),
                               WorkTask(title: "搬家", estimate: 550, kind: .chore, due: due)]) == .calm)
        // A subtask counts toward its parent's deadline.
        let parent = WorkTask(title: "申请", estimate: 25, due: due)
        precondition(pressure([parent, WorkTask(title: "写陈述", parentTaskID: parent.id, estimate: 550)]) == .critical)
        // Work that doesn't fit at all is critical.
        precondition(pressure([WorkTask(title: "报告", estimate: 2000, due: due)]) == .critical)
        // ... even when the day's budget looks big enough: 100 minutes don't fit before 10:00.
        precondition(pressure([WorkTask(title: "早交", estimate: 100, due: at(10))]) == .critical)
        precondition(pressure([WorkTask(title: "做饭", estimate: 100, kind: .chore, due: at(10))]) == .calm)
        // An exam today or tomorrow is critical; one next week isn't.
        precondition(pressure([], events: [FixedEvent(title: "期末考试", start: at(14, plusDays: 1), end: at(16, plusDays: 1))]) == .critical)
        precondition(pressure([], events: [FixedEvent(title: "期末考试", start: at(14, plusDays: 6), end: at(16, plusDays: 6))]) == .calm)
        precondition(pressure([WorkTask(title: "Midterm exam", estimate: 25, due: at(10, plusDays: 1))]) == .critical)
        precondition(pressure([], events: [FixedEvent(title: "组会", start: at(14, plusDays: 1), end: at(16, plusDays: 1))]) == .calm)
    }

    static func mealChecks(calendar: Calendar, day: Date) throws {
        func at(_ hour: Double, plusDays: Int = 0) -> Date { day.addingTimeInterval(Double(plusDays) * 86400 + hour * 3600) }
        var settings = Settings()
        settings.dailyPomodoroCap = 0
        settings.fillRatio = 1
        settings.estimateFactor = 1
        settings.breakMinutes = 0
        let breakfast = settings.meals[0], lunch = settings.meals[1]
        let long = WorkTask(title: "长任务", estimate: 2000)
        var data = ParcelData(tasks: [long], settings: settings)
        func plan(_ now: Date) -> [PlanBlock] { Scheduler.generate(data, now: now, calendar: calendar).blocks }
        // Lunch 12:00–13:00 and dinner 18:00–19:00 hold their time.
        precondition(!plan(at(9)).contains { $0.start < at(13) && $0.end > at(12) })
        precondition(!plan(at(9)).contains { $0.start < at(19) && $0.end > at(18) })
        // Breakfast (8:30) not marked yet moves to now and pushes work behind it...
        precondition(plan(at(9)).first?.start == at(9.5))
        // ...until it's marked.
        data.setMeal(breakfast.id, day: day, .eaten, at: at(9))
        precondition(plan(at(9)).first?.start == at(9))
        // Two hours past its time it stops holding time, but still waits to be marked.
        data.setMeal(breakfast.id, day: day, nil, at: at(9))
        precondition(plan(at(10.75)).first?.start == at(10.75))
        let items = Meals.items(data, day: day, now: at(10.75), calendar: calendar)
        precondition(items[0].status == nil && items[0].isLate(at: at(10.75)) && !items[0].holdsTime(at: at(10.75)))
        // Lunch at four is still that day's lunch: days change at 04:00.
        precondition(Meals.day(of: at(3, plusDays: 1), calendar: calendar) == day)
        precondition(Meals.day(of: at(5, plusDays: 1), calendar: calendar) == at(0, plusDays: 1))
        data.setMeal(lunch.id, day: Meals.day(of: at(16), calendar: calendar), .eaten, at: at(16))
        precondition(Meals.items(data, day: day, now: at(16), calendar: calendar)[1].status == .eaten)
        precondition(Meals.items(data, day: at(0, plusDays: 1), now: at(16), calendar: calendar)[1].status == nil)
        // Meals take free time, so they shrink the fill-ratio budget.
        data.settings.fillRatio = 0.5
        data.mealLogs = []
        let mealMinutes = settings.meals.reduce(0) { $0 + $1.minutes }
        let budget = Scheduler.focusBudgets(data, now: at(0, plusDays: 1), calendar: calendar)[0].minutes
        precondition(budget == (780 - (mealMinutes - 30)) / 2)   // 9:00–22:00 holds lunch and dinner, not breakfast
        // One mark per meal and day; 我的说明书 has a limit.
        data.mealLogs = [MealLog(slotID: lunch.id, day: day, status: .eaten, at: at(13)),
                         MealLog(slotID: lunch.id, day: day, status: .skipped, at: at(14))]
        do { try data.validate(); preconditionFailure("duplicate meal marks must be rejected") } catch DataError.invalid { }
        data.mealLogs = nil
        precondition(data.appendToManual("累的时候先吃饭"))
        precondition(!data.appendToManual(String(repeating: "字", count: ParcelData.manualLimit)))
        precondition(data.manual == "累的时候先吃饭")
        // What the AI gets: trimmed, nil when blank, within the gateway's 2000 code points.
        precondition(data.manualContext == "累的时候先吃饭")
        data.manual = " \n "
        precondition(data.manualContext == nil)
        data.manual = String(repeating: "👩‍💻", count: ParcelData.manualLimit)
        precondition(data.manualContext?.unicodeScalars.count == 2000)
        data.manual = String(repeating: "字", count: ParcelData.manualLimit + 1)
        do { try data.validate(); preconditionFailure("an over-long manual must be rejected") } catch DataError.invalid { }
        // Old backups without meals decode with the default meals.
        data.manual = nil
        let restored = try ParcelData.decode(data.encoded())
        precondition(restored.settings.meals == MealSlot.defaults && restored.mealLogs == nil)
    }

    static func sleepChecks(calendar: Calendar, day: Date) throws {
        func at(_ hour: Double, plusDays: Int = 0) -> Date { day.addingTimeInterval(Double(plusDays) * 86400 + hour * 3600) }
        var settings = Settings()
        settings.meals = []
        settings.estimateFactor = 1
        var data = ParcelData(settings: settings)
        // 22:00–06:00 belongs to the day it starts; at 03:00 it's still that night.
        precondition(Sleep.slot(settings, day: day, calendar: calendar) == DateInterval(start: at(22), end: at(6, plusDays: 1)))
        precondition(!Sleep.isDue(data, now: at(21.9), calendar: calendar))
        precondition(Sleep.isDue(data, now: at(22), calendar: calendar))
        precondition(Sleep.isDue(data, now: at(3, plusDays: 1), calendar: calendar))
        precondition(!Sleep.isDue(data, now: at(5, plusDays: 1), calendar: calendar))
        // Deadlines too tight for 1.5×: bedtime stays away. Default budget: 6 pomodoros (150 min) a day.
        let report = WorkTask(title: "报告", estimate: 100, due: at(17, plusDays: 1))
        data.tasks = [report]
        precondition(Sleep.isDue(data, now: at(22), calendar: calendar))        // 150 ≤ 150
        data.tasks[0].estimate = 125
        precondition(!Sleep.isDue(data, now: at(22), calendar: calendar))       // 187.5 > 150
        data.settings.sleepSafetyFactor = 1
        precondition(Sleep.isDue(data, now: at(22), calendar: calendar))
        data.settings.sleepSafetyFactor = 1.5
        data.tasks[0].estimate = 50
        // 先收个尾: tomorrow's first block comes forward to now, and bedtime comes back when it ends.
        let block = PlanBlock(taskID: report.id, start: at(10, plusDays: 1), end: at(10.5, plusDays: 1))
        data.plan = [block]
        data.deferSleep(at: at(22), calendar: calendar)
        precondition(data.plan[0].start == at(22) && data.plan[0].end == at(22.5))
        precondition(!Sleep.isDue(data, now: at(22.4), calendar: calendar))
        precondition(Sleep.isDue(data, now: at(22.5), calendar: calendar))
        // Again: a block already under way is kept and waited for; with nothing planned, one pomodoro.
        data.deferSleep(at: at(22.25), calendar: calendar)
        precondition(data.plan[0].start == at(22) && data.sleepDeferral?.until == at(22.5))
        data.plan = []
        data.deferSleep(at: at(23), calendar: calendar)
        precondition(data.sleepDeferral?.until == at(23).addingTimeInterval(25 * 60))
        // 晚安 rounds bedtime up to 5 minutes, and can be taken back.
        data.sayGoodnight(at: at(1 + 32.0 / 60, plusDays: 1).addingTimeInterval(20), calendar: calendar)
        precondition(data.nights?.first?.bedtime == at(1 + 35.0 / 60, plusDays: 1))
        precondition(Sleep.tonight(data, now: at(2, plusDays: 1), calendar: calendar)?.day == day)
        precondition(Sleep.tonight(data, now: at(5, plusDays: 1), calendar: calendar) == nil)
        data.undoGoodnight(at: at(2, plusDays: 1), calendar: calendar)
        precondition(data.nights?.isEmpty == true && Sleep.tonight(data, now: at(2, plusDays: 1), calendar: calendar) == nil)
        precondition(Sleep.roundedUp(at(1.5), calendar: calendar) == at(1.5))
        // 晚安 records bedtime; the night shows as 8 hours until the wake-up time is known.
        data.sayGoodnight(at: at(23.5), calendar: calendar)
        precondition(!Sleep.isDue(data, now: at(23.6), calendar: calendar) && data.sleepDeferral == nil)
        var nights = Sleep.entries(data, from: at(0), to: at(24, plusDays: 1), now: at(23.6), calendar: calendar)
        precondition(nights.first == Sleep.Entry(day: day, start: at(23.5), end: at(7.5, plusDays: 1), recorded: true))
        // The first open after 04:00 asks for the wake-up time, once a day.
        // (At 03:00 it is still the day before, which had no wake-up time recorded in this test.)
        precondition(Sleep.needsWake(data, now: at(3, plusDays: 1), calendar: calendar))
        let nextDay = Meals.day(of: at(9, plusDays: 1), calendar: calendar)
        precondition(Sleep.needsWake(data, now: at(9, plusDays: 1), calendar: calendar))
        data.recordWake(at(7, plusDays: 1), day: nextDay)
        precondition(!Sleep.needsWake(data, now: at(9, plusDays: 1), calendar: calendar))
        nights = Sleep.entries(data, from: at(0), to: at(24, plusDays: 1), now: at(9, plusDays: 1), calendar: calendar)
        precondition(nights.first == Sleep.Entry(day: day, start: at(23.5), end: at(7, plusDays: 1), recorded: true))
        // The coming night is planned, not recorded.
        precondition(nights.last == Sleep.Entry(day: nextDay, start: at(22, plusDays: 1), end: at(6, plusDays: 2), recorded: false))
        // One record per day; old backups decode with the default sleep times.
        data.nights?.append(NightLog(day: day, bedtime: at(23.9)))
        do { try data.validate(); preconditionFailure("two goodnights in a day must be rejected") } catch DataError.invalid { }
        data.nights = nil
        let restored = try ParcelData.decode(data.encoded())
        precondition(restored.settings.sleepFrom == 22 * 60 && restored.wakes == data.wakes)
    }

    static func mealPlanChecks(calendar: Calendar, day: Date) throws {
        var data = ParcelData()
        let lunch = data.settings.meals[1]
        precondition(lunch.name == "午饭")
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: day)!
        // A plan shows on its meal, and skipping keeps it.
        data.setMealPlan(lunch.id, day: tomorrow, dish: " 番茄炒虾仁配饭 ", note: "海鲜今天要吃掉", at: day)
        var item = Meals.items(data, day: tomorrow, now: day, calendar: calendar)[1]
        precondition(item.plan?.dish == "番茄炒虾仁配饭" && item.plan?.note == "海鲜今天要吃掉")
        data.setMeal(lunch.id, day: tomorrow, .skipped, at: day)
        item = Meals.items(data, day: tomorrow, now: day, calendar: calendar)[1]
        precondition(item.status == .skipped && item.plan != nil)
        precondition(Meals.items(data, day: day, now: day, calendar: calendar)[1].plan == nil)
        // Changing replaces it; an empty dish takes it away.
        data.setMealPlan(lunch.id, day: tomorrow, dish: "出去吃", note: "  ", at: day)
        precondition(data.mealPlans?.count == 1 && data.mealPlans?.first?.dish == "出去吃" && data.mealPlans?.first?.note == nil)
        try data.validate()
        data.mealPlans?.append(MealPlan(slotID: lunch.id, day: tomorrow, dish: "又一个"))
        do { try data.validate(); preconditionFailure("two plans for one meal must be rejected") } catch DataError.invalid { }
        data.setMealPlan(lunch.id, day: tomorrow, dish: "", at: day)
        precondition(data.mealPlans?.isEmpty == true)

        // The assistant's drafts: date and meal name resolve against the user's meals.
        let suite = "ParcelTest-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        precondition(AssistantPreferences.load(defaults).tone.style == .standard)
        for style in AssistantTone.Style.allCases {
            let prefs = AssistantPreferences(tone: .init(style: style, emoji: .moderate, nudge: .gentle), name: "小圆")
            try prefs.save(defaults)
            precondition(AssistantPreferences.load(defaults) == prefs)
            precondition(prefs.addressed(prefs.tone.sample).hasPrefix("小圆，"))
            let bytes = try JSONEncoder().encode(prefs.tone)
            precondition(!String(decoding: bytes, as: UTF8.self).contains("小圆"))
        }
        let dateText = MealChange.dateString(tomorrow, calendar: calendar)
        var scratch = data
        let mixed = try JSONDecoder().decode(TaskParseResponse.self, from: Data("""
        {"tasks":[{"title":"画圆","estimateMinutes":25,"energy":"low","kind":"output","optional":false}],
        "reply":"待确认","meals":[{"date":"\(dateText)","meal":"午饭","dish":"面"}]}
        """.utf8))
        let tasks = try mixed.validatedTasks()
        let meals = try mixed.validatedMeals(scratch.settings, calendar: calendar)
        precondition(scratch == data)
        scratch.confirmDrafts(tasks: tasks, meals: meals, at: day)
        precondition(scratch.tasks.count == data.tasks.count + 1 && scratch.mealPlans?.first?.dish == "面")

        let response = try JSONDecoder().decode(TaskParseResponse.self, from: Data("""
        {"tasks":[],"reply":"ok","meals":[{"date":"\(dateText)","meal":"午饭","dish":"番茄炒虾仁配饭","note":null},
         {"date":"\(dateText)","meal":"晚饭","dish":null,"note":null}]}
        """.utf8))
        let changes = try response.validatedMeals(data.settings, calendar: calendar)
        precondition(scratch.mealPlans?.first?.dish == "面")
        scratch.confirmDrafts(tasks: [], meals: changes, at: day)
        precondition(scratch.mealPlans?.count == 1 && scratch.mealPlans?.first?.dish == "番茄炒虾仁配饭")
        precondition(changes.count == 2 && changes[0].slot.id == lunch.id && changes[0].day == tomorrow)
        precondition(changes[1].dish == nil && changes[0].draft(calendar: calendar) == response.meals?[0])
        let unknown = try JSONDecoder().decode(TaskParseResponse.self, from: Data("""
        {"tasks":[],"reply":"ok","meals":[{"date":"\(dateText)","meal":"下午茶","dish":"蛋糕","note":null}]}
        """.utf8))
        do { _ = try unknown.validatedMeals(data.settings, calendar: calendar); preconditionFailure("unknown meal") } catch AIError.invalidDraft { }
        // Older gateways send no meals at all.
        let old = try JSONDecoder().decode(TaskParseResponse.self, from: Data(#"{"tasks":[],"reply":"ok"}"#.utf8))
        let none = try old.validatedMeals(data.settings, calendar: calendar)
        precondition(none.isEmpty)
        // Context: meal names and plans from today on, nothing older.
        data.setMealPlan(lunch.id, day: tomorrow, dish: "番茄炒虾仁配饭", at: day)
        data.setMealPlan(lunch.id, day: calendar.date(byAdding: .day, value: -2, to: day)!, dish: "旧的", at: day)
        let context = MealChange.context(data, now: day.addingTimeInterval(12 * 3600), calendar: calendar)
        precondition(context.slots == ["早饭", "午饭", "晚饭"] && context.plans.map(\.dish) == ["番茄炒虾仁配饭"])
        // Assistant tasks get a category and a branch node, so they can be edited and saved like any other.
        var added = ParcelData()
        added.confirmDrafts(tasks: [WorkTask(title: "画海报", estimate: 50)], meals: [], at: day)
        precondition(added.tasks.first?.category == TaskCategory.unsorted)
        precondition(added.nodes.count == 1 && added.nodes.first?.taskID == added.tasks.first?.id)
        try added.validate()
        // Pomodoros follow the focus length in settings.
        added.settings.work = 50
        precondition(added.tasks[0].plannedPomodoros(work: 50) == 1 && added.plannedPomodoros(for: added.tasks[0]) == 1)
        added.records = [FocusRecord(taskID: added.tasks[0].id, date: day, seconds: 25 * 60)]
        precondition(added.pomodoroCount(for: added.tasks[0]) == "0.5" && added.progress(of: added.tasks[0]) == 0.5)
        added.settings.work = 25
        precondition(added.plannedPomodoros(for: added.tasks[0]) == 2 && added.pomodoroCount(for: added.tasks[0]) == "1")
        // 撤销重排 restores the plan before the last reschedule, once.
        let before = [PlanBlock(taskID: added.tasks[0].id, start: day, end: day.addingTimeInterval(1500))]
        added.plan = []
        added.previousPlan = before
        precondition(added.undoReschedule() && added.plan == before && added.previousPlan == nil)
        precondition(!added.undoReschedule() && added.plan == before)
        // Meal names stay within what the AI gateways accept.
        var longName = Settings()
        longName.meals[0].name = String(repeating: "饭", count: MealSlot.nameLimit + 1)
        precondition(!longName.isValid)
        var oldFile = ParcelData()
        oldFile.settings = longName
        let reopened = try ParcelData.decode(try JSONEncoder().encode(oldFile))
        precondition(reopened.settings.meals[0].name.count == MealSlot.nameLimit)

        // Adding: a new task fits the 大类 picked for it, and goes where that 大类 is.
        var filing = ParcelData()
        let study = CategoryList(name: "学习工作"), wish = CategoryList(name: "想做", isWish: true)
        filing.lists = [study, wish]
        filing.categories = [CategoryInfo(name: "单放"), CategoryInfo(name: "作业", listID: study.id), CategoryInfo(name: "展览", listID: wish.id),
                             CategoryInfo(name: "电影", listID: wish.id, type: .saved, planned: false), CategoryInfo(name: "待分类")]
        let tonight = WorkTask.endOfDay(day)
        var draft = filing.draft(in: "作业", due: tonight), held = false
        precondition(draft.due == tonight && draft.isOptional == nil && draft.kind == .other)
        draft.category = "展览"; filing.refile(&draft, wasLight: false, due: tonight, held: &held)
        precondition(draft.due == nil && draft.isOptional == true && held)
        draft.category = "电影"; filing.refile(&draft, wasLight: false, due: tonight, held: &held)
        precondition(filing.isLight(draft) && draft.kind == .chore && draft.due == nil)
        draft.category = "作业"; filing.refile(&draft, wasLight: true, due: tonight, held: &held)
        precondition(draft.due == tonight && draft.isOptional == nil && draft.kind == .other && !held && !filing.isLight(draft))
        // A deadline the user chose stays.
        draft.due = day; draft.category = "展览"; filing.refile(&draft, wasLight: false, due: tonight, held: &held)
        precondition(draft.due == day)
        precondition(filing.place(of: draft) == "想做 › 展览" && filing.place(of: WorkTask(category: "单放")) == "单放")
        // Moved to 想做 on its own, then to another 大类: it goes along. Overdue ones aren't deleted for being moved.
        let kept = WorkTask(category: "单放", isOptional: true)
        var elsewhere = kept; elsewhere.category = "作业"; filing.settle(&elsewhere, was: kept)
        precondition(elsewhere.isOptional == nil)
        let late = WorkTask(category: "作业", due: day)
        var wished = late; wished.isOptional = true; filing.settle(&wished, was: late, now: day.addingTimeInterval(86400))
        precondition(wished.isOptional == true && wished.due == nil)
        var film = WorkTask(category: "电影", isOptional: true, kind: .chore); let was = film
        film.category = "作业"; filing.settle(&film, was: was)
        precondition(film.kind == .other && film.isOptional == nil)
        // Steps go with their project.
        filing.tasks = [WorkTask(title: "布展", category: "展览", isOptional: true)]
        let step = WorkTask(category: "展览", parentTaskID: filing.tasks[0].id)
        precondition(filing.optional(for: step, was: nil) == true && filing.place(of: step) == "「布展」")
        // The menu goes by list, without 待分类 while it is empty.
        precondition(filing.categoryGroups(current: nil).map(\.list) == ["学习工作", "想做", "单独放"])
        precondition(filing.categoryGroups(current: nil).last?.names == ["单放"] && !filing.sidebarRows(folded: false).contains(.category("待分类")))
        precondition(filing.categoryGroups(current: "待分类").last?.names == ["单放", "待分类"])
        filing.tasks.append(WorkTask(title: "随手", category: "待分类"))
        precondition(filing.sidebarRows(folded: true).contains(.category("待分类")))

        // Only projects of the picked 大类 can be joined, and changing the 大类 leaves one of another.
        var picking = ParcelData()
        picking.lists = [CategoryList(name: "学习工作"), CategoryList(name: "生活"), CategoryList(name: "想做", isWish: true)]
        let studyList = picking.lists![0].id, lifeList = picking.lists![1].id, wishList = picking.lists![2].id
        picking.categories = [CategoryInfo(name: "学业", listID: studyList), CategoryInfo(name: "求职", listID: studyList),
                              CategoryInfo(name: "旅行与文化", listID: lifeList), CategoryInfo(name: "想试的菜谱", listID: wishList, type: .saved, planned: false),
                              CategoryInfo(name: "兴趣", listID: wishList)]
        let essay = WorkTask(title: "期末报告", category: "学业"), cv = WorkTask(title: "投递", category: "求职")
        let dish = WorkTask(title: "收藏的菜", category: "想试的菜谱", isOptional: true)
        picking.tasks = [essay, cv, dish]
        var part = WorkTask(category: "学业", parentTaskID: essay.id)
        precondition(picking.projects(for: part).map(\.id) == [essay.id] && picking.projects(for: WorkTask()).isEmpty)
        precondition(picking.projects(for: WorkTask(category: "想试的菜谱")).isEmpty)
        picking.leaveProject(&part); precondition(part.parentTaskID == essay.id)
        part.category = "求职"; picking.leaveProject(&part); precondition(part.parentTaskID == nil)

        // Guessing a 大类 from the words.
        precondition(picking.guessCategory(title: "伦敦 某某书店") == "旅行与文化")
        precondition(picking.guessCategory(title: "番茄炒蛋") == "想试的菜谱" && picking.guessCategory(title: "学做红烧肉") == "想试的菜谱")
        precondition(picking.guessCategory(title: "申请伦敦的实习") == "求职")
        precondition(picking.guessCategory(title: "改 CV") == "求职" && picking.guessCategory(title: "随便写点") == nil && picking.guessCategory(title: "") == nil)
        precondition(picking.guessCategory(title: "看这个", notes: "周末去看展览") == "旅行与文化")
        // Where similar tasks went before counts too; one word in common doesn't.
        precondition(picking.guessCategory(title: "色彩练习第二课") == nil)
        picking.tasks.append(WorkTask(title: "色彩练习第一课", category: "兴趣", isOptional: true))
        precondition(picking.guessCategory(title: "色彩练习第二课") == "兴趣" && picking.guessCategory(title: "色彩") == nil)
        // Two that fit alike: the open list's.
        picking.categories! += [CategoryInfo(name: "想去的城市", listID: wishList)]
        precondition(picking.guessCategory(title: "巴黎") == "旅行与文化" && picking.guessCategory(title: "巴黎", list: wishList) == "想去的城市")

        // Merging: the first one's settings, both one's tasks, any free name.
        var merging = picking
        merging.settings.categoryColors = ["学业": .purple, "求职": .gray]
        merging.tasks[0].order = 0; merging.tasks[1].order = 0
        precondition(!merging.mergeCategories("学业", "求职", as: "兴趣") && !merging.mergeCategories("学业", "学业", as: "学业"))
        precondition(!merging.mergeCategories("学业", "求职", as: " ") && !merging.mergeCategories("学业", "待分类", as: "学业"))
        precondition(merging.tasks == picking.tasks.enumerated().map { var t = $1; if $0 < 2 { t.order = 0 }; return t })
        var plain = merging
        precondition(plain.mergeCategories("学业", "求职", as: "学业") && plain.info("学业").listID == studyList)
        precondition(plain.shown(.category("学业")).map(\.title) == ["期末报告", "投递"] && !plain.categories!.contains { $0.name == "求职" })
        precondition(plain.settings.categoryColors == ["学业": .purple])
        // Under the other one's name, and under a new one.
        var other = merging
        precondition(other.mergeCategories("学业", "求职", as: "求职") && other.tasks.prefix(2).allSatisfy { $0.category == "求职" })
        precondition(other.settings.categoryColors == ["求职": .purple])
        var fresh = merging
        precondition(fresh.mergeCategories("学业", "求职", as: " 正事 ") && fresh.tasks.prefix(2).allSatisfy { $0.category == "正事" })
        // Into 想做: optional, and an overdue deadline is taken off so nothing gets deleted. Steps go along.
        merging.tasks[0].due = day
        merging.tasks.append(WorkTask(title: "查资料", category: "学业", parentTaskID: essay.id))
        precondition(merging.mergeCategories("兴趣", "学业", as: "兴趣", now: day.addingTimeInterval(86400)))
        precondition(merging.tasks.filter { $0.category == "兴趣" }.count == 3 && merging.tasks[0].isOptional == true && merging.tasks[0].due == nil)
        // Out of it: has to be done again.
        precondition(merging.mergeCategories("求职", "兴趣", as: "求职") && merging.tasks[0].isOptional == nil)
        merging.fileCategories()
        try merging.validate()

        // Old backups decode without plans.
        data.mealPlans = nil
        let restored = try ParcelData.decode(data.encoded())
        precondition(restored.mealPlans == nil)
    }
}

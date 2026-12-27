import Foundation

/// Tasks, fixed events and plans read from a file the user made (often with their own AI), shown for
/// confirmation before anything is saved. JSON carries everything; CSV carries tasks only.
/// The format is described in `TaskImport.guide`, which the app lets the user save and hand to their AI.
struct TaskImport: Equatable {
    /// First-level tasks and steps, steps right after their project.
    var tasks: [WorkTask] = []
    var events: [FixedEvent] = []
    var plans: [PlanLine] = []
    /// 大类 the app doesn't have yet. One it has keeps its settings.
    var categories: [NewCategory] = []
    /// Titles left out because an unfinished task with the same title and category already exists.
    var skipped: [String] = []

    struct PlanLine: Equatable {
        let scope: PlanScope
        let date: Date
        let text: String
    }

    struct NewCategory: Equatable {
        /// Without a list ID: the list goes by name until the import is applied, and is made if there is none.
        let info: CategoryInfo
        let list: String?
    }

    static let categoryLimit = 50
    static let categoryNameLimit = 30
    static let taskLimit = 500
    static let eventLimit = 500
    static let planLimit = 100

    var isEmpty: Bool { tasks.isEmpty && events.isEmpty && plans.isEmpty && categories.isEmpty }

    // MARK: Reading

    /// Reads a JSON or CSV file. `name` (the file name) only decides which, when the content can't.
    static func read(_ data: Data, name: String = "", into existing: ParcelData, now: Date = .now,
                     calendar: Calendar = .current) throws -> TaskImport {
        guard let text = String(data: data, encoding: .utf8) else { throw ImportError("文件不是 UTF-8 文本，请另存为 UTF-8 再导入。") }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let isJSON = trimmed.hasPrefix("{") || name.lowercased().hasSuffix(".json")
        let file = isJSON ? try json(trimmed) : try csv(trimmed)
        return try build(file, into: existing, now: now, calendar: calendar)
    }

    /// What the file says, before it is checked against the app's rules.
    struct File: Decodable {
        var tasks: [Task]?
        var events: [Event]?
        var plans: [Plan]?
        var categories: [Category]?

        struct Category: Decodable {
            var name: String
            var list: String?
            var type: String?
            var planned: Bool?
        }
        struct Task: Decodable {
            var title: String
            var category: String?
            var project: String?
            var pomodoros: Int?
            var due: String?
            var earliest: String?
            var priority: Flexible?
            var energy: String?
            var kind: String?
            var wish: Bool?
            var tags: [String]?
            var notes: String?
            var steps: [Task]?
        }
        struct Event: Decodable {
            var title: String
            var start: String
            var end: String
            var location: String?
            var notes: String?
            var reminders: [Int]?
            var alarm: Bool?
        }
        struct Plan: Decodable {
            var scope: String
            var text: String
            var date: String?
        }
    }

    /// A value written as a number or as text (`2`, `"2"`, `"高"`).
    struct Flexible: Decodable {
        let text: String
        init(_ text: String) { self.text = text }
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let number = try? container.decode(Int.self) { text = String(number) }
            else { text = try container.decode(String.self) }
        }
    }

    static func json(_ text: String) throws -> File {
        do { return try JSONDecoder().decode(File.self, from: Data(text.utf8)) }
        catch let DecodingError.keyNotFound(key, context) {
            throw ImportError("JSON 缺少「\(key.stringValue)」（位置：\(path(context))）。")
        } catch let DecodingError.typeMismatch(_, context) {
            throw ImportError("JSON 里「\(path(context))」的类型不对。")
        } catch {
            throw ImportError("读不懂这个 JSON。可以把格式说明发给你的 AI，让它重新生成。")
        }
    }

    private static func path(_ context: DecodingError.Context) -> String {
        context.codingPath.map { $0.intValue.map { "第 \($0 + 1) 项" } ?? $0.stringValue }.joined(separator: " › ")
    }

    /// Tasks from CSV. The first row names the columns, in Chinese or English (see `guide`).
    static func csv(_ text: String) throws -> File {
        let rows = parseCSV(text).filter { !$0.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } }
        guard let header = rows.first else { throw ImportError("CSV 是空的。") }
        let names: [String: String] = [
            "标题": "title", "title": "title", "大类": "category", "category": "category",
            "项目": "project", "project": "project", "番茄": "pomodoros", "pomodoros": "pomodoros",
            "截止": "due", "due": "due", "最早开始": "earliest", "earliest": "earliest",
            "优先级": "priority", "priority": "priority", "精力": "energy", "energy": "energy",
            "类型": "kind", "kind": "kind", "想做": "wish", "wish": "wish",
            "标签": "tags", "tags": "tags", "备注": "notes", "notes": "notes",
        ]
        let columns = header.map { names[$0.trimmingCharacters(in: .whitespaces).lowercased()] }
        guard columns.contains("title") else { throw ImportError("CSV 第一行需要有「标题」或「title」一列。") }
        var tasks: [File.Task] = []
        for (index, row) in rows.dropFirst().enumerated() {
            var values: [String: String] = [:]
            for (column, value) in zip(columns, row) {
                if let column { values[column] = value.trimmingCharacters(in: .whitespaces) }
            }
            func value(_ key: String) -> String? { values[key].flatMap { $0.isEmpty ? nil : $0 } }
            guard let title = value("title") else { throw ImportError("CSV 第 \(index + 2) 行没有标题。") }
            var pomodoros: Int?
            if let text = value("pomodoros") {
                guard let number = Int(text) else { throw ImportError("CSV 第 \(index + 2) 行的番茄数「\(text)」不是整数。") }
                pomodoros = number
            }
            let wish = value("wish").map { ["是", "true", "yes", "1", "想做"].contains($0.lowercased()) }
            let tags = value("tags").map { $0.split(whereSeparator: { ";；、|".contains($0) }).map { String($0).trimmingCharacters(in: .whitespaces) } }
            tasks.append(File.Task(title: title, category: value("category"), project: value("project"),
                                   pomodoros: pomodoros, due: value("due"), earliest: value("earliest"),
                                   priority: value("priority").map(Flexible.init), energy: value("energy"),
                                   kind: value("kind"), wish: wish, tags: tags, notes: value("notes")))
        }
        return File(tasks: tasks)
    }

    /// RFC 4180 CSV: commas, quoted fields, doubled quotes, line breaks inside quotes. A BOM is ignored.
    static func parseCSV(_ text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = ""
        var quoted = false
        var characters = Array(text)
        if characters.first == "\u{FEFF}" { characters.removeFirst() }
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if quoted {
                if character == "\"" {
                    if index + 1 < characters.count, characters[index + 1] == "\"" { field.append("\""); index += 1 }
                    else { quoted = false }
                } else { field.append(character) }
            } else if character == "\"" {
                quoted = true
            } else if character == "," {
                row.append(field); field = ""
            } else if character == "\n" || character == "\r\n" || character == "\r" {
                row.append(field); rows.append(row); row = []; field = ""
            } else {
                field.append(character)
            }
            index += 1
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }

    // MARK: Checking

    static func build(_ file: File, into existing: ParcelData, now: Date, calendar: Calendar) throws -> TaskImport {
        var result = TaskImport()
        let categories = file.categories ?? []
        guard categories.count <= categoryLimit else { throw ImportError("一次最多导入 \(categoryLimit) 个大类。") }
        for item in categories {
            guard let name = clean(item.name), name.count <= categoryNameLimit else {
                throw ImportError("有大类没有名字或名字太长（最多 \(categoryNameLimit) 字）。")
            }
            let list = clean(item.list)
            guard (list?.count ?? 0) <= categoryNameLimit else { throw ImportError("大类「\(name)」的列表名太长（最多 \(categoryNameLimit) 字）。") }
            guard existing.categories?.contains(where: { $0.name == name }) != true,
                  !result.categories.contains(where: { $0.info.name == name }) else { continue }
            // As when one is added by hand: things in 想做 are kept, not timed, and only 番茄钟 is scheduled.
            let wish = existing.list(named: list)?.isWish == true || existing.lists == nil && list == ParcelData.wishListName
            var info = CategoryInfo(name: name, type: wish ? .saved : .pomodoro)
            if let type = clean(item.type) {
                guard let value = CategoryType.allCases.first(where: { $0.label == type || $0.rawValue.lowercased() == type.lowercased() }) else {
                    throw ImportError("大类「\(name)」的类型「\(type)」看不懂，用 \(CategoryType.allCases.map(\.label).joined(separator: " / "))。")
                }
                info.type = value
            }
            info.planned = item.planned ?? (info.type == .pomodoro)
            result.categories.append(NewCategory(info: info, list: list))
        }
        let work = existing.settings.work
        let parentTitle = { (task: WorkTask) in task.parentTaskID.flatMap { id in existing.tasks.first { $0.id == id }?.title } }
        // Unfinished tasks already in the app, by category, project and title.
        var seen = Set(existing.tasks.filter { !existing.isDone($0) }.map { key($0.title, $0.category, parentTitle($0)) })
        var projects: [String: UUID] = [:]
        for task in existing.tasks where task.parentTaskID == nil && !existing.isDone(task) {
            projects[task.title] = task.id
        }

        func makeTask(_ item: File.Task, parent: WorkTask?, where place: String) throws -> WorkTask? {
            let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { throw ImportError("\(place)没有标题。") }
            guard title.count <= 160 else { throw ImportError("「\(title.prefix(20))…」标题太长（最多 160 字）。") }
            let category = clean(item.category) ?? parent?.category
            guard seen.insert(key(title, category, parent?.title)).inserted else {
                result.skipped.append(title)
                return nil
            }
            var task = WorkTask(title: title, category: category ?? TaskCategory.unsorted, parentTaskID: parent?.id)
            if let pomodoros = item.pomodoros {
                guard (1...400).contains(pomodoros) else { throw ImportError("「\(title)」的番茄数要在 1 到 400 之间。") }
                task.estimate = pomodoros * work
            }
            if let due = item.due { task.due = try date(due, endOfDay: true, calendar: calendar, for: title) }
            if let earliest = item.earliest { task.earliest = try date(earliest, endOfDay: false, calendar: calendar, for: title) }
            if let start = task.earliest, let end = task.due, start >= end {
                throw ImportError("「\(title)」的最早开始要早于截止。")
            }
            if let priority = item.priority?.text {
                guard let value = ["1": 1, "2": 2, "3": 3, "低": 1, "中": 2, "高": 3, "low": 1, "medium": 2, "high": 3][priority.lowercased()]
                else { throw ImportError("「\(title)」的优先级「\(priority)」看不懂，用 高 / 中 / 低。") }
                task.priority = value
            }
            if let energy = clean(item.energy) {
                guard let value = ["低": Energy.low, "中": .medium, "高": .high, "low": .low, "medium": .medium, "high": .high][energy.lowercased()]
                else { throw ImportError("「\(title)」的精力「\(energy)」看不懂，用 高 / 中 / 低。") }
                task.energy = value
            }
            if let kind = clean(item.kind) {
                let kinds: [String: TaskKind] = ["输入": .input, "输出": .output, "其他": .other, "生活": .chore,
                                                 "input": .input, "output": .output, "other": .other, "chore": .chore]
                guard let value = kinds[kind.lowercased()] else { throw ImportError("「\(title)」的类型「\(kind)」看不懂，用 输入 / 输出 / 其他 / 生活。") }
                task.kind = value
            }
            if item.wish == true { task.isOptional = true }
            for name in item.tags ?? [] where !name.isEmpty {
                guard let tag = TaskTag.allCases.first(where: { $0.label == name || $0.rawValue == name }) else {
                    throw ImportError("「\(title)」的标签「\(name)」不认识。可用：\(TaskTag.allCases.map(\.label).joined(separator: "、"))。")
                }
                task.setTag(tag, true)
            }
            if let notes = item.notes {
                guard notes.count <= 2000 else { throw ImportError("「\(title)」的备注太长（最多 2000 字）。") }
                task.notes = notes
            }
            return task
        }

        let items = file.tasks ?? []
        guard items.count + items.reduce(0, { $0 + ($1.steps?.count ?? 0) }) <= taskLimit else {
            throw ImportError("一次最多导入 \(taskLimit) 个任务。")
        }
        // Projects first, so a CSV row may name a project written further down.
        let rootItems = items.filter { clean($0.project) == nil }
        var roots: [(item: File.Task, task: WorkTask?)] = []
        for (index, item) in rootItems.enumerated() {
            let task = try makeTask(item, parent: nil, where: "第 \(index + 1) 个任务")
            if let task { projects[task.title] = task.id }
            roots.append((item, task))
        }
        func steps(of parent: WorkTask, _ list: [File.Task]) throws {
            for (index, step) in list.enumerated() {
                guard (step.steps ?? []).isEmpty else { throw ImportError("「\(step.title)」：步骤下面不能再有步骤（最多两层）。") }
                if let task = try makeTask(step, parent: parent, where: "「\(parent.title)」的第 \(index + 1) 个步骤") {
                    result.tasks.append(task)
                }
            }
        }
        for (item, task) in roots {
            if let task {
                result.tasks.append(task)
                try steps(of: task, item.steps ?? [])
            } else if let id = projects[item.title.trimmingCharacters(in: .whitespacesAndNewlines)],
                      let project = existing.tasks.first(where: { $0.id == id }) {
                // Already in the app: new steps go under it, steps it already has are skipped.
                try steps(of: project, item.steps ?? [])
            }
        }
        for item in items {
            guard let name = clean(item.project) else { continue }
            guard let parentID = projects[name] else { throw ImportError("「\(item.title)」的项目「\(name)」在文件和 App 里都找不到。") }
            let parent = result.tasks.first { $0.id == parentID } ?? existing.tasks.first { $0.id == parentID }
            guard let parent else { continue }
            guard (item.steps ?? []).isEmpty else { throw ImportError("「\(item.title)」：步骤下面不能再有步骤（最多两层）。") }
            if let task = try makeTask(item, parent: parent, where: "「\(item.title)」") {
                // Keep each step right after its project.
                let at = (result.tasks.lastIndex { $0.id == parentID || $0.parentTaskID == parentID }).map { $0 + 1 } ?? result.tasks.count
                result.tasks.insert(task, at: at)
            }
        }

        let events = file.events ?? []
        guard events.count <= eventLimit else { throw ImportError("一次最多导入 \(eventLimit) 个固定事件。") }
        for item in events {
            let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, title.count <= 160 else { throw ImportError("有固定事件没有标题或标题太长。") }
            let start = try date(item.start, endOfDay: false, calendar: calendar, for: title)
            let end = try date(item.end, endOfDay: false, calendar: calendar, for: title)
            guard start < end else { throw ImportError("固定事件「\(title)」的结束要晚于开始。") }
            guard !existing.events.contains(where: { $0.title == title && $0.start == start }) else {
                result.skipped.append(title)
                continue
            }
            var event = FixedEvent(title: title, start: start, end: end)
            event.location = clean(item.location)
            event.notes = clean(item.notes)
            guard (event.location?.count ?? 0) <= 200, (event.notes?.count ?? 0) <= 2000 else {
                throw ImportError("固定事件「\(title)」的地点（最多 200 字）或备注（最多 2000 字）太长。")
            }
            if let reminders = item.reminders {
                guard reminders.allSatisfy(FixedEvent.reminderChoices.contains) else {
                    throw ImportError("固定事件「\(title)」的提醒只能用这些分钟数：\(FixedEvent.reminderChoices.map(String.init).joined(separator: "、"))。")
                }
                event.reminders = Array(Set(reminders)).sorted()
            }
            if item.alarm == true { event.alarm = true }
            result.events.append(event)
        }

        let plans = file.plans ?? []
        guard plans.count <= planLimit else { throw ImportError("一次最多导入 \(planLimit) 条计划。") }
        for item in plans {
            let scopes: [String: PlanScope] = ["week": .week, "month": .month, "year": .year, "longterm": .longTerm,
                                               "周": .week, "月": .month, "年": .year, "三到五年": .longTerm]
            guard let scope = scopes[item.scope.lowercased()] else {
                throw ImportError("计划「\(item.text.prefix(20))」的 scope「\(item.scope)」看不懂，用 week / month / year / longTerm。")
            }
            let text = ParcelData.planLine(item.text)
            guard !text.isEmpty else { continue }
            let day = try item.date.map { try date($0, endOfDay: false, calendar: calendar, for: text) } ?? now
            result.plans.append(PlanLine(scope: scope, date: day, text: text))
        }

        // The result has to pass the same checks as anything typed in.
        var trial = existing
        _ = trial.apply(result, now: now, calendar: calendar)
        do { try trial.validate() } catch { throw ImportError("导入后数据没通过检查：\(error.localizedDescription)") }
        return result
    }

    private static func key(_ title: String, _ category: String?, _ project: String?) -> String {
        "\(category ?? TaskCategory.unsorted)|\(project ?? "")|\(title.trimmingCharacters(in: .whitespacesAndNewlines))"
    }

    private static func clean(_ text: String?) -> String? {
        text.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// "2026-12-31" (a due date means the end of that day), "2026-12-31 14:00", or ISO 8601.
    static func date(_ text: String, endOfDay: Bool, calendar: Calendar, for title: String) throws -> Date {
        let text = text.trimmingCharacters(in: .whitespaces)
        let iso = ISO8601DateFormatter()
        if let value = iso.date(from: text) { return value }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm", "yyyy/MM/dd HH:mm"] {
            formatter.dateFormat = format
            if let value = formatter.date(from: text) { return value }
        }
        for format in ["yyyy-MM-dd", "yyyy/MM/dd"] {
            formatter.dateFormat = format
            if let day = formatter.date(from: text) {
                return endOfDay ? calendar.date(bySettingHour: 23, minute: 59, second: 0, of: day) ?? day : day
            }
        }
        throw ImportError("「\(title)」的日期「\(text)」看不懂，用 2026-12-31 或 2026-12-31 14:00。")
    }

    // MARK: Guide

    /// What the user hands their own AI so it can write a file this app reads.
    /// With the user's own lists and 大类 at the end, so the AI files things under names the app has.
    static func guide(for data: ParcelData) -> String {
        let known = data.categories ?? []
        guard !known.isEmpty else { return guide }
        func line(_ name: String, _ own: [CategoryInfo]) -> String {
            "- \(name)：" + (own.isEmpty ? "还没有大类" : own.map { "\($0.name)（\($0.type.label)）" }.joined(separator: "、"))
        }
        let alone = known.filter { $0.listID == nil }
        let lines = (data.lists ?? []).map { list in line(list.name, known.filter { $0.listID == list.id }) }
            + (alone.isEmpty ? [] : [line("不在列表里", alone)])
        return guide + "\n\n## 我现在的列表和大类\n\n能放进这些大类的，就用一样的名字，不用再写进 `categories`。\n\n" + lines.joined(separator: "\n") + "\n"
    }

    static let guide = """
    # Parcel 导入格式

    把这份说明发给你的 AI（Claude、ChatGPT 等），再告诉它你的待办、课表和目标，让它按下面的格式生成一个 JSON 文件。然后在 Parcel 首页或任务页点「+ › 导入」，选这个文件，确认后就会加进来。也可以用 CSV，但 CSV 只能导入任务。

    任务页有两层：列表（开始时有「学习工作」「生活」「想做」）里放大类，大类里放任务。

    导入只会新增，不会删除或修改已有内容。同一个大类里已经有同名、还没完成的任务会被跳过，所以同一个文件导入两次也不会重复。

    ## JSON

    ```json
    {
      "categories": [
        { "name": "作品集", "list": "学习工作", "type": "番茄钟" },
        { "name": "想看的电影", "list": "想做", "type": "收藏" },
        { "name": "运动", "list": "生活", "type": "打卡" }
      ],
      "tasks": [
        {
          "title": "作品集排版",
          "category": "作品集",
          "pomodoros": 4,
          "due": "2026-12-31",
          "priority": "高",
          "energy": "高",
          "kind": "输出",
          "tags": ["在家做"],
          "notes": "先排三个项目",
          "steps": [
            { "title": "选封面图", "pomodoros": 1 },
            { "title": "排版项目一", "pomodoros": 3, "due": "2026-12-28" }
          ]
        },
        { "title": "看电影《某某》", "category": "想看的电影", "notes": "朋友推荐的" },
        { "title": "拉伸十分钟", "category": "运动" }
      ],
      "events": [
        { "title": "组会", "start": "2026-12-22 14:00", "end": "2026-12-22 15:30",
          "location": "三楼会议室", "reminders": [30, 5] }
      ],
      "plans": [
        { "scope": "week", "text": "交作品集初稿", "date": "2026-12-22" },
        { "scope": "year", "text": "拿到设计岗 offer" },
        { "scope": "longTerm", "text": "成为能独立带项目的设计师" }
      ]
    }
    ```

    四个部分都可以不写，只写需要的。

    ### categories（新的大类）

    只写 App 里还没有的大类；已经有的保持原样，写了也不会改。任务用到的大类没写在这里也能导入，会单独放在列表外面。

    | 字段 | 必填 | 说明 |
    |---|---|---|
    | name | 是 | 大类的名字，最多 30 字。任务的 `category` 要写得一模一样 |
    | list | 否 | 放进哪个列表。没有这个列表会新建，不写就单独放 |
    | type | 否 | 番茄钟（要花时间做的事，有进度和计时）/ 打卡（每天重复的习惯）/ 记次数（做一次记一次）/ 收藏（想看的、想去的，只存着）。不写的话，「想做」里的是收藏，其他是番茄钟 |
    | planned | 否 | 要不要自动排进日程，`true` / `false`。不写的话只有番茄钟会排；打卡和记次数暂时都不排 |

    ### tasks（任务）

    | 字段 | 必填 | 说明 |
    |---|---|---|
    | title | 是 | 标题，最多 160 字 |
    | category | 否 | 大类的名字，要和 App 里或上面 `categories` 里的一样。不写就放进「待分类」。步骤不写就跟项目同一个大类 |
    | pomodoros | 否 | 预计几个番茄（1–400），不写是 5 个 |
    | due | 否 | 截止日期。`2026-12-31` 表示那天结束前；也可以写 `2026-12-31 18:00` |
    | earliest | 否 | 最早哪天开始，格式同上 |
    | priority | 否 | 高 / 中 / 低 |
    | energy | 否 | 需要的精力：高 / 中 / 低 |
    | kind | 否 | 输入（看、学）/ 输出（写、做）/ 其他 / 生活（家务、杂事） |
    | wish | 否 | `true` 表示不是必须做的，会出现在「想做」里。大类已经在「想做」列表里就不用写 |
    | tags | 否 | 标签：Vibe coding 时可做、通勤可做、Token 消耗大、在家做、在学校做（地点只能选一个） |
    | notes | 否 | 备注，最多 2000 字。点开任务最先看到的就是它，背景、链接、要求都可以写在这里 |
    | steps | 否 | 拆成的步骤，字段同上，最多两层（步骤下面不能再有步骤） |

    有步骤的任务就是一个「项目」，排程时排的是它的步骤。打卡、记次数和收藏只需要标题、大类和备注，不用写番茄和步骤。

    「想做」里排进日程、又有截止日期的，过期几天后会自动删除，所以一般不要给它们写 due。

    ### events（固定事件，比如课、会、约好的事）

    | 字段 | 必填 | 说明 |
    |---|---|---|
    | title | 是 | 标题 |
    | start | 是 | 开始，`2026-12-22 14:00` |
    | end | 是 | 结束，要晚于开始 |
    | location | 否 | 地点，最多 200 字 |
    | notes | 否 | 备注，最多 2000 字 |
    | reminders | 否 | 提前几分钟提醒，可以写多个：0、5、10、15、30、60、120、1440。不写是 15 和 5，写 `[]` 是不提醒 |
    | alarm | 否 | `true` 表示开始时响闹钟 |

    每周重复的课要每一次各写一条。

    ### plans（计划和目标，每条一行，最多 60 字）

    | 字段 | 必填 | 说明 |
    |---|---|---|
    | scope | 是 | week（周计划）/ month（月计划）/ year（年度目标）/ longTerm（三到五年） |
    | text | 是 | 内容 |
    | date | 否 | 属于哪一周、哪个月、哪一年：写这段时间里的任意一天。不写就是现在 |

    每周、每月最多 10 条，每年和三到五年最多 5 条，超出的会跳过。

    ## CSV（只有任务）

    第一行是列名，中文英文都可以：标题、大类、项目、番茄、截止、最早开始、优先级、精力、类型、想做、标签、备注。只有「标题」必填。

    ```csv
    标题,大类,项目,番茄,截止,优先级,类型,标签
    作品集排版,作品集,,4,2026-12-31,高,输出,在家做
    选封面图,作品集,作品集排版,1,,,,
    ```

    - 「项目」填一个任务的标题，这一行就变成那个任务的步骤（那个任务可以在同一个文件里，也可以已经在 App 里）。
    - 「想做」填 是 / 否。多个标签用分号隔开。
    - 用 UTF-8 编码保存。
    - CSV 不能设置大类放在哪个列表，要设置请用 JSON。

    ## 给 AI 的提示

    - 只输出 JSON 本身，不要加解释，不要加注释。
    - 不确定的字段就不写，不要编。
    - 先用已有的大类；真的没有合适的，再在 `categories` 里加新的，不要加太多。
    - 番茄是 25 分钟左右的一段专注；一件事要做 2 小时就是 4–5 个番茄。
    """

    /// A small example file the user can try first.
    static let sample = """
    {
      "categories": [ { "name": "作品集", "list": "学习工作" } ],
      "tasks": [
        { "title": "作品集排版", "category": "作品集", "pomodoros": 4, "due": "2026-12-31", "kind": "输出",
          "steps": [ { "title": "选封面图", "pomodoros": 1 }, { "title": "排版项目一", "pomodoros": 3 } ] }
      ],
      "plans": [ { "scope": "week", "text": "交作品集初稿" } ]
    }
    """
}

struct ImportError: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

extension ParcelData {
    static let wishListName = "想做"

    func list(named name: String?) -> CategoryList? {
        guard let name else { return nil }
        return lists?.first { $0.name == name } ?? (name == Self.wishListName ? wishList : nil)
    }

    /// Adds what was read. Plans past a period's limit are left out; returns how many were.
    @discardableResult
    mutating func apply(_ file: TaskImport, now: Date = .now, calendar: Calendar = .current) -> Int {
        if !file.categories.isEmpty {
            // Makes the starting lists on a new phone, before anything asks for them by name.
            if lists == nil { fileCategories() }
            for item in file.categories {
                var info = item.info
                if let name = item.list, list(named: name) == nil { lists = (lists ?? []) + [CategoryList(name: name)] }
                info.listID = list(named: item.list)?.id
                if let index = categories?.firstIndex(where: { $0.name == info.name }) {
                    // Only just made with the starting lists above.
                    if !tasks.contains(where: { $0.category == info.name }) { categories?[index] = info }
                } else {
                    categories = (categories ?? []) + [info]
                }
            }
        }
        for task in file.tasks { addTask(task) }
        events.append(contentsOf: file.events)
        var dropped = 0
        for plan in file.plans {
            let exists = planItems(plan.scope, at: plan.date, calendar: calendar).contains { $0.text == plan.text }
            if exists { continue }
            if !addPlanItem(plan.text, scope: plan.scope, at: plan.date, now: now, calendar: calendar) { dropped += 1 }
        }
        if !file.tasks.isEmpty || !file.events.isEmpty { previousPlan = nil }
        return dropped
    }

    /// What 撤销上一次导入 would take away. An import stamps every row it adds with source `.import` and one
    /// `createdAt` (see `recordChanges`); editing, checking off or starting a row makes it the user's, so only
    /// rows left as imported come back out. A project keeps itself while one of its steps stays.
    struct LastImport: Equatable {
        var date: Date
        var tasks: [UUID]
        var events: [UUID]
        var plans: [UUID]
        var isEmpty: Bool { tasks.isEmpty && events.isEmpty && plans.isEmpty }
    }

    func lastImport() -> LastImport? {
        let stamps = tasks.filter { $0.source == .import }.map(\.createdAt)
            + events.filter { $0.source == .import }.map(\.createdAt)
            + (planItems ?? []).filter { $0.source == .import }.map(\.createdAt)
        guard let date = stamps.max() else { return nil }
        // Rows of one import share a stamp; a second's slack covers timestamps rounded by a sync.
        func fromIt(_ source: RecordSource, _ created: Date) -> Bool { source == .import && created >= date.addingTimeInterval(-1) }
        var taskIDs = Set(tasks.filter { fromIt($0.source, $0.createdAt) }.map(\.id))
        if let id = active?.taskID { taskIDs.remove(id) }
        if let id = active?.projectID { taskIDs.remove(id) }
        for task in tasks where !taskIDs.contains(task.id) {
            if let parent = task.parentTaskID { taskIDs.remove(parent) }
        }
        let result = LastImport(
            date: date,
            tasks: tasks.map(\.id).filter(taskIDs.contains),
            events: events.filter { fromIt($0.source, $0.createdAt) }.map(\.id),
            plans: (planItems ?? []).filter { fromIt($0.source, $0.createdAt) }.map(\.id))
        return result.isEmpty ? nil : result
    }

    /// Takes `lastImport()` out. Returns what went, or nil when there was nothing.
    @discardableResult
    mutating func undoLastImport() -> LastImport? {
        guard let last = lastImport() else { return nil }
        // Steps first, so no step is left behind as a task of its own.
        let ids = Set(last.tasks)
        for id in last.tasks where tasks.first(where: { $0.id == id })?.parentTaskID.map(ids.contains) == true {
            removeTask(id)
        }
        for id in last.tasks where tasks.contains(where: { $0.id == id }) { removeTask(id) }
        events.removeAll { last.events.contains($0.id) }
        planItems?.removeAll { last.plans.contains($0.id) }
        return last
    }
}

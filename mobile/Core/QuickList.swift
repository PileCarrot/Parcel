import Foundation

/// A line of 临时列表: small things to get out of one's head, too small to be tasks. Never planned or timed.
struct QuickItem: Codable, Identifiable, Equatable {
    static let textLimit = 200
    var id = UUID()
    var text: String
    var done = false
    /// Came from one of 常用列表; those stay folded away while any of its lines is here.
    var routine: Bool?

    /// Words that only fill a pause, at the start of something said.
    private static let fillers = ["呃", "嗯", "额", "啊", "哦", "那个", "就是", "然后", "还有", "接着", "对了"]

    /// The gateway's answer to what was said. Empty when there was nothing to do in it.
    static func lines(fromAI data: Data) throws -> [String] {
        struct Answer: Decodable { let items: [String] }
        guard let items = try? JSONDecoder().decode(Answer.self, from: data).items, items.count <= 30 else { throw AIError.invalidDraft }
        return items.compactMap { split($0, spoken: false).first }
    }

    /// What was said or pasted, one thing per line. For speech this only cuts at the pauses:
    /// it is what is left when the AI can't be used.
    static func split(_ text: String, spoken: Bool) -> [String] {
        let breaks: Set<Character> = spoken ? ["，", "。", "、", "；", "！", "？", ",", ";", "!", "?"] : []
        return text.split { $0.isNewline || breaks.contains($0) }.compactMap { part in
            var line = part.trimmingCharacters(in: .whitespaces)
            while spoken, let filler = fillers.first(where: line.hasPrefix) {
                line = String(line.dropFirst(filler.count)).trimmingCharacters(in: .whitespaces)
            }
            return line.isEmpty ? nil : String(line.prefix(textLimit))
        }
    }
}

/// One of 常用列表: steps done the same way every time, put into 临时列表 with one tap.
struct QuickRoutine: Codable, Identifiable, Equatable {
    static let limit = 30, nameLimit = 12
    var id = UUID()
    var name: String
    var steps: [String]

    /// Trimmed, one line per step, or nil when there is nothing to do in it.
    var tidied: QuickRoutine? {
        let name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.nameLimit))
        let steps = Array(steps.flatMap { QuickItem.split($0, spoken: false) }.prefix(Self.limit))
        return name.isEmpty || steps.isEmpty ? nil : QuickRoutine(id: id, name: name, steps: steps)
    }

    /// What a new user starts with, to change or delete.
    static let standard = [
        QuickRoutine(name: "洗澡", steps: ["拿好换洗衣服和浴巾", "打开热水", "洗头、洗澡", "擦干，吹头发", "脏衣服放进洗衣篮"]),
        QuickRoutine(name: "出门", steps: ["看一眼天气", "钥匙、手机、钱包", "带上水", "关灯关火关窗"]),
        QuickRoutine(name: "开始做事", steps: ["倒一杯水", "桌上清出一块空地", "手机放到够不着的地方", "打开要用的东西"]),
        QuickRoutine(name: "回到家", steps: ["钥匙放回原位", "洗手，换衣服", "把包里的东西拿出来", "坐下歇一会儿"]),
        QuickRoutine(name: "睡觉前", steps: ["手机充电", "刷牙洗脸", "拿出明天要穿的衣服", "关灯躺下"]),
    ]
}

extension ParcelData {
    static let quickLimit = 100

    /// The user's own once anything was changed; deleting them all leaves none.
    var routines: [QuickRoutine] { quickRoutines ?? QuickRoutine.standard }

    /// Everything in 临时列表 is ticked off. An empty one isn't finished: it is waiting for the first line.
    var quickFinished: Bool { quickList?.isEmpty == false && quickList!.allSatisfy(\.done) }

    /// The steps go on top of whatever is already there. False when the list is full.
    @discardableResult
    mutating func startRoutine(_ routine: QuickRoutine) -> Bool {
        let list = quickList ?? []
        guard list.count + routine.steps.count <= Self.quickLimit else { return false }
        quickList = routine.steps.map { QuickItem(text: $0, routine: true) } + list
        return true
    }

    /// Adds it, or replaces the one it was opened from.
    mutating func saveRoutine(_ routine: QuickRoutine) {
        guard let routine = routine.tidied else { return }
        var all = routines
        if let index = all.firstIndex(where: { $0.id == routine.id }) { all[index] = routine }
        else if all.count < QuickRoutine.limit { all.append(routine) }
        quickRoutines = all
    }

    /// False when the list is full; nothing is added then.
    @discardableResult
    mutating func addQuick(_ lines: [String]) -> Bool {
        let list = quickList ?? []
        guard list.count + lines.count <= Self.quickLimit else { return false }
        quickList = list + lines.map { QuickItem(text: $0) }
        return true
    }

    mutating func toggleQuick(_ id: UUID) {
        guard let index = quickList?.firstIndex(where: { $0.id == id }) else { return }
        quickList?[index].done.toggle()
    }

    mutating func editQuick(_ id: UUID, text: String) {
        guard let index = quickList?.firstIndex(where: { $0.id == id }), let line = QuickItem.split(text, spoken: false).first else { return }
        quickList?[index].text = line
    }
}

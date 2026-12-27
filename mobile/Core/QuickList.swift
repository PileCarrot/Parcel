import Foundation

/// A line of 临时列表: small things to get out of one's head, too small to be tasks. Never planned or timed.
struct QuickItem: Codable, Identifiable, Equatable {
    static let textLimit = 200
    var id = UUID()
    var text: String
    var done = false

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

extension ParcelData {
    static let quickLimit = 100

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

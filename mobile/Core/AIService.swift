import Foundation

struct ConversationTurn: Codable {
    enum Role: String, Codable { case user, assistant }
    let role: Role
    let text: String

    static func recent(_ history: [ConversationTurn]) -> [ConversationTurn] {
        var selected: [ConversationTurn] = []
        var remaining = 6000
        for message in history.suffix(12).reversed() {
            let count = message.text.unicodeScalars.count
            guard count <= 2000, count <= remaining else { break }
            selected.append(message)
            remaining -= count
        }
        return Array(selected.reversed())
    }
}

struct TaskParseResponse: Codable {
    struct Draft: Codable {
        let title: String
        let estimateMinutes: Int
        let due: String?
        let energy: String
        let kind: String
        let optional: Bool

        func makeTask() throws -> WorkTask {
            let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 160, (1...10100).contains(estimateMinutes),
                  let energy = ["low": Energy.low, "medium": .medium, "high": .high][energy],
                  let kind = ["input": TaskKind.input, "output": .output, "other": .other, "chore": .chore][kind]
            else { throw AIError.invalidDraft }
            var deadline: Date?
            if let due {
                let iso = ISO8601DateFormatter()
                guard let value = iso.date(from: due) else { throw AIError.invalidDraft }
                deadline = value
            }
            return WorkTask(title: name, estimate: estimateMinutes, isOptional: optional,
                            energy: energy, kind: kind, due: deadline)
        }
    }
    let tasks: [Draft]
    let reply: String
    var needsClarification: Bool? = nil
    var contextVersion: Int? = nil

    func validatedTasks() throws -> [WorkTask] {
        guard tasks.count <= 8, reply.count <= 2000 else { throw AIError.invalidDraft }
        return try tasks.map { try $0.makeTask() }
    }
}

enum AIError: LocalizedError {
    case invalidDraft, unavailable, tooLong, outdatedGateway
    var errorDescription: String? {
        switch self {
        case .invalidDraft: return "AI 返回的任务格式不正确，请重新描述。"
        case .unavailable: return "暂时连接不到 AI 服务，请检查本地网关和 API 额度。"
        case .tooLong: return "每次输入最多 2000 字。"
        case .outdatedGateway: return "本地网关版本较旧，请重启后再试。已保留你的输入和任务草稿。"
        }
    }
}

protocol AIService {
    func parse(_ text: String, focusMinutes: Int, now: Date, history: [ConversationTurn], pending: [TaskParseResponse.Draft]) async throws -> TaskParseResponse
}

struct GatewayAIService: AIService {
    private struct Request: Encodable {
        let text: String
        let focusMinutes: Int
        let now: String
        let recentConversation: [ConversationTurn]
        let pendingTasks: [TaskParseResponse.Draft]
    }
    // No API credentials in the app. Loopback works in the iOS simulator only.
    func parse(_ text: String, focusMinutes: Int, now: Date = .now, history: [ConversationTurn], pending: [TaskParseResponse.Draft]) async throws -> TaskParseResponse {
        guard text.unicodeScalars.count <= 2000 else { throw AIError.tooLong }
        #if DEBUG && targetEnvironment(simulator)
        let format = ISO8601DateFormatter()
        format.timeZone = .current
        var request = URLRequest(url: URL(string: "http://127.0.0.1:8765/parse")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 55
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Request(text: text, focusMinutes: focusMinutes, now: format.string(from: now), recentConversation: ConversationTurn.recent(history), pendingTasks: pending))
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw AIError.unavailable }
        let result = try JSONDecoder().decode(TaskParseResponse.self, from: data)
        guard result.contextVersion == 2 else { throw AIError.outdatedGateway }
        return result
        #else
        throw AIError.unavailable
        #endif
    }
}

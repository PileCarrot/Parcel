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
    case login, link, wait, storage, quota
    case invalidDraft, unavailable, tooLong, outdatedGateway
    var errorDescription: String? {
        switch self {
        case .login: return "登录已过期，请重新登录。"
        case .link: return "登录失败，请检查受邀邮箱或重新获取登录链接。"
        case .wait: return "邮件发送过于频繁，请稍后再试。"
        case .storage: return "无法保存登录信息，请解锁设备后重试。"
        case .quota: return "今日解析次数已用完，明天再试。你仍可以手动添加任务。"
        case .invalidDraft: return "AI 返回的任务格式不正确，请重新描述。"
        case .unavailable: return "暂时连接不到 AI 服务，请稍后重试。"
        case .tooLong: return "每次输入最多 2000 字。"
        case .outdatedGateway: return "解析服务版本不匹配。已保留你的输入和任务草稿。"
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
    var accessToken: String? = nil
    func parse(_ text: String, focusMinutes: Int, now: Date = .now, history: [ConversationTurn], pending: [TaskParseResponse.Draft]) async throws -> TaskParseResponse {
        guard text.unicodeScalars.count <= 2000 else { throw AIError.tooLong }
        let format = ISO8601DateFormatter()
        format.timeZone = .current
        var request: URLRequest
        if let accessToken {
            request = URLRequest(url: URL(string: ParcelAuth.base + "/functions/v1/parse")!)
            request.setValue("Bearer " + accessToken, forHTTPHeaderField:"Authorization")
            request.setValue(ParcelAuth.publishable, forHTTPHeaderField:"apikey")
        } else {
            #if DEBUG && targetEnvironment(simulator)
            request = URLRequest(url: URL(string: "http://127.0.0.1:8765/parse")!)
            #else
            throw AIError.login
            #endif
        }
        request.httpMethod = "POST"
        request.timeoutInterval = 55
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Request(text: text, focusMinutes: focusMinutes, now: format.string(from: now), recentConversation: ConversationTurn.recent(history), pendingTasks: pending))
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AIError.unavailable }
        if http.statusCode == 401 { throw AIError.login }
        if http.statusCode == 429 { throw AIError.quota }
        guard http.statusCode == 200 else { throw AIError.unavailable }
        let result = try JSONDecoder().decode(TaskParseResponse.self, from: data)
        guard result.contextVersion == 2 else { throw AIError.outdatedGateway }
        return result

    }
}

import CryptoKit
import Security

enum ParcelAuth {
    static let base = "https://eqrwymylblbcehfeseka.supabase.co"
    static let publishable = "sb_publishable_Z9HemUNuJFZqxl_M-vWXiA_ccq3UOs7"
    static let callback = "com.pilecarrot.parcel.mobile://auth/callback"

    struct Session: Codable {
        let access_token: String
        let refresh_token: String
        let expires_in: Int
    }

    static func request(_ path: String, body: [String: Any]) async throws -> Data {
        var req = URLRequest(url: URL(string: base + "/auth/v1/" + path)!)
        req.httpMethod = "POST"
        req.setValue(publishable, forHTTPHeaderField: "apikey")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: req)
        guard let http = response as? HTTPURLResponse else { throw AIError.unavailable }
        if http.statusCode == 429 { throw AIError.wait }
        guard (200..<300).contains(http.statusCode) else {
            if path.contains("refresh_token"), [400,401,403].contains(http.statusCode) { throw AIError.login }
            throw AIError.link
        }
        return data
    }

    static func query(_ name: String) -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:"com.pilecarrot.parcel.staging",
         kSecAttrAccount as String:name]
    }
    static func stored(_ name: String) -> String? {
        var q = query(name)
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data:data, encoding:.utf8)
    }
    static func save(_ name: String, _ value: String) throws {
        let q = query(name)
        let attrs: [String:Any] = [kSecValueData as String:Data(value.utf8),
            kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(q.merging(attrs) { _,new in new } as CFDictionary,nil)
        }
        guard status == errSecSuccess else { throw AIError.storage }
    }
    static func clear(_ name: String) {
        SecItemDelete(query(name) as CFDictionary)
    }
}

import SwiftUI

/// Chat window for the AI scheduling assistant. The AI is not connected yet: messages stay in
/// this window and get a placeholder reply.
struct AssistantView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var messages: [Message] = [
        Message(fromUser: false, text: "想做什么、什么时候要交、现在状态怎么样，直接告诉我。我来把它变成任务，再帮你排进日历。"),
    ]
    @State private var draft = ""
    @FocusState private var typing: Bool

    private struct Message: Identifiable {
        let id = UUID()
        let fromUser: Bool
        let text: String
    }

    private let suggestions = ["下周五前交申请，大概要 8 个番茄", "今天有点累，帮我减点量", "明天下午有课，3 点到 5 点"]

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(messages) { bubble($0) }
                        if messages.count == 1 {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(suggestions, id: \.self) { text in
                                    Button(text) { send(text) }
                                        .font(.subheadline)
                                        .padding(.horizontal, 14).padding(.vertical, 9)
                                        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                                        .foregroundStyle(Orbital.ink)
                                }
                            }
                            .padding(.top, 4)
                        }
                    }
                    .padding()
                }
                .onChange(of: messages.count) {
                    if let last = messages.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
            .background(Color(.systemGroupedBackground))
            .safeAreaInset(edge: .bottom) { inputBar }
            .navigationTitle("排程助手").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
        }
    }

    private func bubble(_ message: Message) -> some View {
        HStack {
            if message.fromUser { Spacer(minLength: 48) }
            Text(message.text)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(message.fromUser ? Orbital.mint : Color(.secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 18))
            if !message.fromUser { Spacer(minLength: 48) }
        }
        .id(message.id)
    }

    private var inputBar: some View {
        HStack(spacing: 10) {
            Button { } label: {
                Image(systemName: "mic.fill").font(.title3).frame(width: 40, height: 40)
            }
            .disabled(true)
            .accessibilityLabel("语音输入（还没接入）")
            TextField("说说你的安排…", text: $draft, axis: .vertical)
                .lineLimit(1...4)
                .focused($typing)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
                .onSubmit { send(draft) }
            Button { send(draft) } label: {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 34))
            }
            .tint(Orbital.ink)
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("发送")
        }
        .padding(.horizontal).padding(.vertical, 8)
        .background(.bar)
    }

    private func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        messages.append(Message(fromUser: true, text: text))
        messages.append(Message(fromUser: false, text: "AI 还没接入，这句话暂时不会变成任务。接入后，我会在这里把它整理成任务，你确认后再自动重排。"))
        draft = ""
    }
}

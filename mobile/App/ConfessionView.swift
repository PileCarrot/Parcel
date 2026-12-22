import SwiftUI

/// 忏悔室: one short line at a time, about what hurts or what is wanted. A pomodoro shows one back.
struct ConfessionView: View {
    static let showKey = "parcel.confessions.show"
    @EnvironmentObject private var store: ParcelStore
    @AppStorage(showKey) private var show = true
    @State private var text = ""
    @FocusState private var writing: Bool

    private var words: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var fits: Bool { !words.isEmpty && words.count <= Confession.limit }

    private func save() {
        guard fits else { return }
        let words = words
        if store.change({ $0.confess(words) }) { text = "" }
    }

    private func toggleHidden(_ item: Confession) {
        store.change { data in
            guard let index = data.confessions?.firstIndex(where: { $0.id == item.id }) else { return }
            data.confessions?[index].hidden = item.hidden == true ? nil : true
        }
    }

    var body: some View {
        List {
            Section {
                TextField("现在最想说的一句", text: $text, axis: .vertical)
                    .lineLimit(2...4)
                    .focused($writing)
                HStack {
                    Text("\(words.count)/\(Confession.limit)").font(.caption.monospacedDigit())
                        .foregroundStyle(words.count > Confession.limit ? Orbital.orange : .secondary)
                    Spacer()
                    Button("放进去", action: save).disabled(!fits)
                }
            } footer: {
                Text("难受、迷茫、野心，或者给自己的建议，都可以。只存在这台手机和你导出的备份里，不同步，也不发给 AI。")
            }
            Section {
                Toggle("专注时拿一句出来", isOn: $show)
            } footer: {
                Text("每个番茄换一句。最近写的、陪你做完番茄多的，会更常出现。")
            }
            Section {
                ForEach((store.data.confessions ?? []).sorted { $0.at > $1.at }) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.text).foregroundStyle(item.hidden == true ? .secondary : .primary)
                        HStack(spacing: 8) {
                            Text(item.at, format: .dateTime.year().month().day().hour().minute())
                            if item.finished > 0 { Text("陪你做完 \(item.finished) 个番茄") }
                            if item.hidden == true { Text("不拿出来") }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    .swipeActions(edge: .trailing) {
                        Button("删除", role: .destructive) {
                            store.change { $0.confessions?.removeAll { $0.id == item.id } }
                        }
                    }
                    .swipeActions(edge: .leading) {
                        Button(item.hidden == true ? "可以拿出来" : "别拿出来") { toggleHidden(item) }.tint(Orbital.deep)
                    }
                }
            } footer: {
                if store.data.confessions?.isEmpty == false { Text("向右滑可以让某一句只留在这里，向左滑删除。") }
            }
        }
        .navigationTitle("忏悔室").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { writing = false }
            }
        }
    }
}

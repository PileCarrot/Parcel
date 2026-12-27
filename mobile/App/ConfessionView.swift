import SwiftUI

/// What the user calls 忏悔室 and the icon it has. Kept on this device.
enum ConfessionRoom {
    static let showKey = "parcel.confessions.show", nameKey = "parcel.confessions.name", iconKey = "parcel.confessions.icon"
    static let defaultName = "忏悔室", defaultIcon = "window.casement"
    static let nameLimit = 8
    static let icons = ["window.casement", "door.left.hand.open", "building.columns", "house", "envelope", "tree", "book.closed", "moon.stars"]

    static func shown(_ name: String) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? defaultName : name
    }
    static var name: String { shown(UserDefaults.standard.string(forKey: nameKey) ?? "") }
    static var icon: String { UserDefaults.standard.string(forKey: iconKey) ?? defaultIcon }
}

/// 忏悔室: one short line at a time, about what hurts or what is wanted. A pomodoro shows one back.
struct ConfessionView: View {
    @EnvironmentObject private var store: ParcelStore
    @AppStorage(ConfessionRoom.nameKey) private var name = ""
    @Binding var text: String
    @FocusState private var writing: Bool
    @AppStorage(FocusSound.key) private var sound = FocusSound.off
    @Environment(\.scenePhase) private var phase
    @StateObject private var dictation = Dictation()
    /// What was in the box when dictation started; nil when what is heard no longer belongs in it.
    @State private var before: String?

    private var words: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var fits: Bool { !words.isEmpty && words.count <= Confession.limit }

    private func save() {
        guard fits else { return }
        let words = words
        before = nil
        dictation.stop()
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
                    Button { Task { await dictation.toggle() } } label: {
                        Image(systemName: dictation.listening ? "stop.circle.fill" : "mic.circle")
                            .font(.system(size: 28))
                            .foregroundStyle(dictation.listening ? Orbital.orange : Orbital.link)
                            .symbolEffect(.pulse, isActive: dictation.listening)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(dictation.listening ? "停止听写" : "语音输入")
                    Button("放进去", action: save).disabled(!fits).frame(minHeight: 44)
                }
                // Two buttons in one row: each takes only its own taps.
                .buttonStyle(.borderless)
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
                        }.tint(.red)
                    }
                    .swipeActions(edge: .leading) {
                        Button(item.hidden == true ? "可以拿出来" : "别拿出来") { toggleHidden(item) }.tint(Orbital.deep)
                    }
                }
            } footer: {
                if store.data.confessions?.isEmpty == false { Text("向右滑可以让某一句只留在这里，向左滑删除。") }
            }
        }
        .onChange(of: dictation.listening) { _, on in
            if on { before = text } else { FocusAudio.shared.sync(store.data.active, sound: sound) }
        }
        .onChange(of: dictation.text) { _, words in if let before, !words.isEmpty { text = before + words } }
        .onChange(of: phase) { if phase != .active { dictation.stop() } }
        .onDisappear { dictation.stop() }
        .alert("语音输入", isPresented: Binding(get: { dictation.problem != nil }, set: { if !$0 { dictation.problem = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(dictation.problem ?? "") }
        .navigationTitle(ConfessionRoom.shown(name)).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(destination: ConfessionSettingsView()) { Label("设置", systemImage: "gearshape") }
                    .tint(Orbital.ink)
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { writing = false }
            }
        }
    }
}

struct ConfessionSettingsView: View {
    @AppStorage(ConfessionRoom.showKey) private var show = true
    @AppStorage(ConfessionRoom.nameKey) private var name = ""
    @AppStorage(ConfessionRoom.iconKey) private var icon = ConfessionRoom.defaultIcon

    var body: some View {
        Form {
            Section("名字") {
                TextField(ConfessionRoom.defaultName, text: $name)
                    .onChange(of: name) { _, value in
                        if value.count > ConfessionRoom.nameLimit { name = String(value.prefix(ConfessionRoom.nameLimit)) }
                    }
            }
            Section("图标") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 12) {
                    ForEach(ConfessionRoom.icons, id: \.self) { symbol in
                        Button { icon = symbol } label: {
                            Image(systemName: symbol).font(.title2)
                                .frame(maxWidth: .infinity, minHeight: 52)
                                .background(icon == symbol ? Orbital.mint.opacity(0.5) : Color(.tertiarySystemFill),
                                            in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(icon == symbol ? .isSelected : [])
                    }
                }
                .padding(.vertical, 6)
            }
            Section {
                Toggle("首页和专注时拿一句出来", isOn: $show)
            } footer: {
                Text("每个番茄换一句。写下的话只存在这台手机和你导出的备份里，不同步，也不发给 AI。")
            }
        }
        .navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
    }
}

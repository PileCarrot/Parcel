import SwiftUI

enum Orbital {
    static let paper = Color(red: 0.96, green: 0.95, blue: 0.92)
    static let mint = Color(red: 0.60, green: 0.86, blue: 0.80)
    static let orange = Color(red: 0.95, green: 0.48, blue: 0.25)
    static let ink = Color(red: 0.10, green: 0.13, blue: 0.12)
}

@main
struct ParcelApp: App {
    @UIApplicationDelegateAdaptor(ParcelNotifications.self) private var notifications
    @StateObject private var store = ParcelStore()
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingFocus = false

    var body: some Scene {
        WindowGroup {
            TabView {
                NavigationStack { TodayView(start: start, resumeFocus: { showingFocus = true }) }
                    .tabItem { Label("今日", systemImage: "calendar") }
                NavigationStack { TasksView(start: start) }
                    .tabItem { Label("任务", systemImage: "checklist") }
                NavigationStack { HistoryView() }
                    .tabItem { Label { Text("日志") } icon: { Image(uiImage: UIImage(systemName: "book") ?? UIImage()) } }
            }
            .fullScreenCover(isPresented: $showingFocus) {
                NavigationStack { FocusView() }
            }
            .environmentObject(store)
            .task(id: scenePhase == .active ? store.data.active?.deadline : nil) {
                guard scenePhase == .active, let session = store.data.active, let deadline = session.deadline else { return }
                do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
                catch { return }
                guard !Task.isCancelled, store.data.active == session else { return }
                store.finish()
            }
            .tint(Orbital.ink)
            .preferredColorScheme(.light)
            .alert("Parcel", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
                Button("好", role: .cancel) { store.error = nil }
            } message: { Text(store.error ?? "") }
        }
    }

    private func start(_ task: WorkTask) {
        if store.data.active == nil { store.start(.work, task: task) }
        if store.data.active?.taskID == task.id { showingFocus = true }
        else if store.data.active != nil { store.error = "已有任务正在计时，请从今日页返回倒计时" }
    }
}

struct OptionalDateField: View {
    let title: String
    @Binding var date: Date?

    var body: some View {
        Toggle(title, isOn: Binding(get: { date != nil }, set: { date = $0 ? Date() : nil }))
        if date != nil {
            DatePicker(title, selection: Binding(get: { date ?? .now }, set: { date = $0 }))
        }
    }
}

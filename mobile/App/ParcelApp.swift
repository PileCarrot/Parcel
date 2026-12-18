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
    @State private var tab = Tab.today
    @State private var showingAssistant = false

    private enum Tab { case today, calendar, assistant, tasks, history }

    private var asksWake: Bool { store.canEdit && Sleep.needsWake(store.data, now: .now, calendar: .current) }

    var body: some Scene {
        WindowGroup {
            TabView(selection: Binding(get: { tab }, set: { new in
                // The middle tab is only a placeholder under the round button: it opens the assistant.
                if new == .assistant { showingAssistant = true } else { tab = new }
            })) {
                NavigationStack { TodayView(start: start, resumeFocus: { showingFocus = true }) }
                    .tabItem { Label("今日", systemImage: "sun.max") }.tag(Tab.today)
                NavigationStack { CalendarView(start: start) }
                    .tabItem { Label("日历", systemImage: "calendar") }.tag(Tab.calendar)
                Color.clear
                    .tabItem { Text(" ") }.tag(Tab.assistant)
                    .accessibilityHidden(true)
                NavigationStack { TasksView(start: start) }
                    .tabItem { Label("任务", systemImage: "checklist") }.tag(Tab.tasks)
                NavigationStack { HistoryView() }
                    .tabItem { Label { Text("日志") } icon: { Image(uiImage: UIImage(systemName: "book") ?? UIImage()) } }
                    .tag(Tab.history)
            }
            .overlay(alignment: .bottom) {
                Button { showingAssistant = true } label: {
                    Image(systemName: "bubble.left.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(Orbital.ink)
                        .frame(width: 58, height: 58)
                        .background(Orbital.mint, in: Circle())
                        .shadow(color: .black.opacity(0.10), radius: 5, y: 2)
                }
                .accessibilityLabel("AI 排程助手")
                .padding(.bottom, 6)
                .ignoresSafeArea(.keyboard)
                .opacity(asksWake ? 0 : 1)
            }
            .allowsHitTesting(!asksWake)
            .accessibilityHidden(asksWake)
            // The first open of each day asks for the wake-up time before anything else.
            .overlay {
                if asksWake { WakeView().transition(.opacity) }
            }
            .sheet(isPresented: $showingAssistant) { AssistantView() }
            .fullScreenCover(isPresented: $showingFocus) {
                NavigationStack { FocusView() }
            }
            .environmentObject(store)
            .onChange(of: scenePhase, initial: true) { if scenePhase == .active { store.tidy() } }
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

    /// Starting a task with subtasks starts the step to do now.
    private func start(_ task: WorkTask) {
        var target = task
        if !store.data.subtasks(of: task).isEmpty {
            guard let step = store.data.currentStep(of: task) else {
                store.error = "现在没有可以开始的二级任务"
                return
            }
            target = step
        }
        if store.data.active == nil { store.start(.work, task: target) }
        if store.data.active?.taskID == target.id { showingFocus = true }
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

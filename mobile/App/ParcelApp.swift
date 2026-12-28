import SwiftUI

enum Orbital {
    static let paper = Color(red: 0.96, green: 0.95, blue: 0.92)
    static let mint = Color(red: 0.60, green: 0.86, blue: 0.80)
    static let orange = Color(red: 0.95, green: 0.48, blue: 0.25)
    static let ink = Color(red: 0.10, green: 0.13, blue: 0.12)
    /// Words that can be tapped and have no button shape of their own. Also the app's tint.
    static let link = Color(red: 0.0, green: 0.35, blue: 0.85)
}

/// A choice in a form. Its arrows already show it can be tapped, so it isn't blue.
struct MenuPicker<Title: StringProtocol, Value: Hashable, Content: View>: View {
    private let title: Title
    private let selection: Binding<Value>
    private let content: Content

    init(_ title: Title, selection: Binding<Value>, @ViewBuilder content: () -> Content) {
        (self.title, self.selection, self.content) = (title, selection, content())
    }

    var body: some View { Picker(title, selection: selection) { content }.tint(Orbital.ink) }
}

@main
struct ParcelApp: App {
    init() {
        // The system's back arrow would take the app's blue.
        let ink = UIColor(Orbital.ink)
        let arrow = UIImage(systemName: "chevron.backward", withConfiguration: UIImage.SymbolConfiguration(weight: .semibold))?
            .withTintColor(ink, renderingMode: .alwaysOriginal)
        let bar = UINavigationBar.appearance()
        let solid = UINavigationBarAppearance(), clear = UINavigationBarAppearance()
        solid.configureWithDefaultBackground()
        clear.configureWithTransparentBackground()
        for look in [solid, clear] {
            look.setBackIndicatorImage(arrow, transitionMaskImage: arrow)
            look.backButtonAppearance.normal.titleTextAttributes = [.foregroundColor: ink]
        }
        bar.standardAppearance = solid
        bar.scrollEdgeAppearance = clear
    }

    @UIApplicationDelegateAdaptor(ParcelNotifications.self) private var notifications
    @StateObject private var login = CloudLogin()
    @StateObject private var store = ParcelStore.shared
    @StateObject private var autoSync = AutoSync()
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingFocus = false
    /// Set when the timer is opened from the Today card, which it then grows out of.
    @State private var focusZoom: Namespace.ID?
    @State private var zoomFromCard = false
    /// Picked to start: the 启动清单 shows first, and the timer starts when it is done or skipped.
    @State private var launching: WorkTask?
    @AppStorage(LaunchView.enabledKey) private var launchEnabled = true
    @State private var tab = Tab.today
    @State private var showingAssistant = false
    @State private var showingSettings = false
    @State private var calendarMode = CalendarView.Mode.day
    @State private var calendarDay = Calendar.current.startOfDay(for: .now)
    @AppStorage(FocusSound.key) private var focusSound = FocusSound.off

    private enum Tab { case today, calendar, assistant, tasks, history }

    /// 暂时跳过 on the wake-up screen: holds while the app is in use and for half an hour after leaving it.
    @AppStorage("parcel.wakeSkippedUntil") private var wakeSkippedUntil = 0.0
    private static let wakeSkip: TimeInterval = 30 * 60

    private func skipWake() {
        withAnimation { wakeSkippedUntil = Date.now.timeIntervalSince1970 + Self.wakeSkip }
    }

    /// A skip in force counts its half hour from when the app is left.
    private func extendWakeSkip() {
        let now = Date.now.timeIntervalSince1970
        if now < wakeSkippedUntil { wakeSkippedUntil = max(wakeSkippedUntil, now + Self.wakeSkip) }
    }

    private var asksWake: Bool {
        store.canEdit && !store.welcoming && Date.now.timeIntervalSince1970 >= wakeSkippedUntil
            && Sleep.needsWake(store.data, now: .now, calendar: .current)
    }

    /// The tab bar and the round assistant button over it; `body` adds what sits above them.
    private var tabs: some View {
        TabView(selection: Binding(get: { tab }, set: { new in
            // The middle tab is only a placeholder under the round button: it opens the assistant.
            if new == .assistant { showingAssistant = true } else { tab = new }
        })) {
            NavigationStack {
                TodayView(start: { zoomFromCard = true; start($0) },
                          resumeFocus: { zoomFromCard = true; showingFocus = true },
                          zoomSource: { focusZoom = $0 },
                          openSettings: { showingSettings = true },
                          openWeekPlan: {
                              calendarMode = .week
                              calendarDay = Calendar.current.startOfDay(for: .now)
                              tab = .calendar
                          })
            }
                .tint(Orbital.link)
                .tabItem { Label("今日", systemImage: "sun.max") }.tag(Tab.today)
            NavigationStack { CalendarView(mode: $calendarMode, day: $calendarDay, start: { zoomFromCard = false; start($0) }) }
                .tint(Orbital.link)
                .tabItem { Label("日历", systemImage: "calendar") }.tag(Tab.calendar)
            Color.clear
                .tint(Orbital.link)
                .tabItem { Label { Text("小P") } icon: { Image(uiImage: UIImage()) } }.tag(Tab.assistant)
                .accessibilityHidden(true)
            NavigationStack { TasksView(start: { zoomFromCard = false; start($0) }) }
                .tint(Orbital.link)
                .tabItem { Label("任务", systemImage: "checklist") }.tag(Tab.tasks)
            NavigationStack { HistoryView(visible: tab == .history) }
                .tint(Orbital.link)
                .tabItem { Label("日志", systemImage: "book") }
                .tag(Tab.history)
        }
        // The chosen tab stays dark; only what is on the pages is blue.
        .tint(Orbital.ink)
        .overlay(alignment: .bottom) {
            // 小P opens the assistant; its name sits under it like the other tabs.
            // Fills the height, or the keyboard would push it up over what is being typed.
            VStack {
                Spacer()
                Button { showingAssistant = true } label: {
                    CatAvatar(size: 58)
                        .shadow(color: .black.opacity(0.10), radius: 5, y: 2)
                }
                .accessibilityLabel("AI 排程助手")
            }
            .padding(.bottom, 20)
            .ignoresSafeArea(.keyboard)
            .opacity(asksWake || store.welcoming ? 0 : 1)
        }
        .allowsHitTesting(!asksWake && !store.welcoming)
        .accessibilityHidden(asksWake || store.welcoming || showingSettings)
    }

    var body: some Scene {
        WindowGroup {
            tabs
            .modifier(SettingsDrawer(showing: $showingSettings))
            .overlay(alignment: .bottom) { NoticeBanner(store: store) }
            // The first open of each day asks for the wake-up time before anything else.
            .overlay {
                if asksWake {
                    WakeView(skip: skipWake)
                        .transition(.opacity)
                }
            }
            .overlay { if store.welcoming { WelcomeView().transition(.opacity) } }
            .sheet(isPresented: $showingAssistant) { AssistantView().environmentObject(login) }
            .onOpenURL { url in
                guard url.absoluteString.hasPrefix(ParcelAuth.callback) else { return }
                // Signing in goes on where it was started; the assistant is only for a link opened out of nowhere.
                if login.forms == 0 && !store.welcoming { showingAssistant = true }
                Task { await login.receive(url) }
            }
            .fullScreenCover(isPresented: $showingFocus, onDismiss: { launching = nil }) {
                focusScreen.modifier(FocusZoom(space: zoomFromCard ? focusZoom : nil))
            }
            .environmentObject(store)
            .environmentObject(login)
            .environmentObject(autoSync)
            .onChange(of: scenePhase, initial: true) { if scenePhase == .active { store.tidy() } }
            .onChange(of: scenePhase) { if scenePhase == .background { extendWakeSkip() } }
            .modifier(SyncTriggers(store: store, login: login, autoSync: autoSync, phase: scenePhase))
            .onChange(of: store.data.active, initial: true) { FocusAudio.shared.sync(store.data.active, sound: focusSound) }
            .onChange(of: store.data.active) { old, new in celebrate(after: old, now: new) }
            // Under the timer screen the timer shows its own.
            .overlay { if !showingFocus { CelebrationOverlay() } }
            .overlay { SparksOverlay() }
            .onChange(of: focusSound) { FocusAudio.shared.sync(store.data.active, sound: focusSound) }
            .task(id: scenePhase == .active ? store.data.active?.deadline : nil) {
                guard scenePhase == .active, let session = store.data.active, let deadline = session.deadline else { return }
                do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
                catch { return }
                guard !Task.isCancelled, store.data.active == session else { return }
                store.finish(source: .system)
            }
            .tint(Orbital.link)
            .background(KeyboardDismissal())
            .preferredColorScheme(.light)
            .alert("Parcel", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
                Button("好", role: .cancel) { store.error = nil }
            } message: { Text(store.error ?? "") }
        }
    }

    /// A focus session turned into a rest: well done. The chime rings unless the time ran out a while ago,
    /// in the background, where the notification already rang it.
    private func celebrate(after old: FocusSession?, now new: FocusSession?) {
        guard old?.mode == .work, let new, new.mode != .work else { return }
        let today = store.data.records.filter { Calendar.current.isDateInToday($0.date) }.count
        Celebration.shared.show(count: max(1, today))
        if (old?.deadline).map({ Date.now.timeIntervalSince($0) < 10 }) ?? true { FocusAudio.shared.chime() }
    }

    /// Starting a task with subtasks starts the step to do now.
    @ViewBuilder private var focusScreen: some View {
        NavigationStack {
            if let task = launching {
                LaunchView(task: task, begin: { begin(task) }, cancel: { showingFocus = false })
            } else {
                FocusView()
            }
        }
    }

    /// The 启动清单 is done: the timer starts on the same screen.
    private func begin(_ task: WorkTask) {
        store.start(.work, task: task)
        if store.data.active?.taskID == task.id { withAnimation(.easeInOut(duration: 0.4)) { launching = nil } }
        else { showingFocus = false }
    }

    private func start(_ task: WorkTask) {
        var target = task
        if !store.data.subtasks(of: task).isEmpty {
            guard let step = store.data.currentStep(of: task) else {
                store.error = "现在没有可以开始的二级任务"
                return
            }
            target = step
        }
        if store.data.active == nil || store.data.active?.mode != .work {
            if launchEnabled {
                launching = target
                showingFocus = true
                return
            }
            UserDefaults.standard.set("", forKey: FocusGoal.key)
            store.start(.work, task: target)
        }
        if store.data.active?.taskID == target.id { showingFocus = true }
        else if store.data.active != nil { store.error = "已有任务正在计时，请从今日页返回倒计时" }
    }
}

/// Settings opened from the gear at the top left: they push in from that side, the page under them gives way to the
/// right, and they leave the same way. Like the system's own pushes this still slides with 减弱动态效果 on, unless
/// 首选交叉淡出过渡效果 is on too.
private struct SettingsDrawer: ViewModifier {
    @Binding var showing: Bool
    @State private var mounted = false
    /// 0 out of sight on the left, 1 in place.
    @State private var progress: CGFloat = 0
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        let fades = UIAccessibility.prefersCrossFadeTransitions
        ZStack {
            content
                .offset(x: fades ? 0 : progress * width * 0.3)
                .allowsHitTesting(!showing)
            if mounted {
                NavigationStack { SettingsView(close: { showing = false }) }
                    .offset(x: fades ? 0 : (progress - 1) * width)
                    .opacity(fades ? progress : 1)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .task(id: showing) {
            if showing {
                // Laid out off screen first: building the page takes a moment, and would swallow the slide.
                mounted = true
                try? await Task.sleep(for: .milliseconds(30))
                guard !Task.isCancelled else { return }
                withAnimation(.smooth(duration: 0.4)) { progress = 1 }
            } else if mounted {
                withAnimation(.smooth(duration: 0.35)) { progress = 0 } completion: { if !showing { mounted = false } }
            }
        }
    }
}

/// When automatic sync runs: opening or leaving the app, signing in, and a few seconds after a change.
private struct SyncTriggers: ViewModifier {
    @ObservedObject var store: ParcelStore
    @ObservedObject var login: CloudLogin
    let autoSync: AutoSync
    let phase: ScenePhase

    func body(content: Content) -> some View {
        content
            .onChange(of: phase, initial: true) { if phase != .inactive { autoSync.request(store, login) } }
            .onChange(of: store.data) {
                if store.data != store.lastSynced { autoSync.request(store, login, after: .seconds(5)) }
                // A repeating task finished on another device came in.
                if store.data.repeatsAreBehind() { store.tidy() }
            }
            .onChange(of: login.signedIn) { autoSync.request(store, login) }
    }
}

struct OptionalDateField: View {
    let title: String
    @Binding var date: Date?
    /// What it is set to when switched on.
    var initial: () -> Date = { Date() }

    var body: some View {
        Toggle(title, isOn: Binding(get: { date != nil }, set: { date = $0 ? initial() : nil }))
        if date != nil {
            DatePicker(title, selection: Binding(get: { date ?? .now }, set: { date = $0 }))
        }
    }
}

import CryptoKit
@MainActor
final class CloudLogin: ObservableObject {
    @Published var signedIn = ParcelAuth.stored("refresh") != nil
    @Published var notice = ""
    @Published var busy = false
    private var current: ParcelAuth.Session?
    /// How many sign-in forms are on screen.
    var forms = 0

    /// Signed in by email, but the phone holds another account's data: waits for the user's word.
    struct Pending {
        let session: ParcelAuth.Session
        let account: ParcelAuth.Account
        var email: String? { account.email }
    }
    @Published private(set) var switching: Pending?
    @Published private(set) var email = ParcelAuth.stored("email")
    private var expires = Date.distantPast

    private static let mailKey = "parcel.login.sends"
    @Published var retryAt = max(UserDefaults.standard.double(forKey:"parcel.login.retry"),
        ParcelAuth.nextSend(UserDefaults.standard.array(forKey:CloudLogin.mailKey) as? [Double] ?? [], now: Date().timeIntervalSince1970))
    private var expiryTask: Task<Void,Never>?

    func flash(_ text: String) {
        expiryTask?.cancel()
        notice = text
        expiryTask = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(12)) } catch { return }
            if self?.notice == text { self?.notice = "" }
        }
    }

    private func deferSend(_ until: Double) {
        retryAt = until
        UserDefaults.standard.set(until,forKey:"parcel.login.retry")
    }

    func sendLink(_ email: String) async {
        guard Date().timeIntervalSince1970 >= retryAt else { return }
        notice = ""
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let verifier = UUID().uuidString + UUID().uuidString
            let hash = Data(SHA256.hash(data:Data(verifier.utf8))).base64EncodedString()
                .replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_")
                .replacingOccurrences(of:"=",with:"")
            let body: [String:Any] = ["email":email.trimmingCharacters(in:.whitespacesAndNewlines),
                "create_user":false,"code_challenge":hash,"code_challenge_method":"s256"]
            _ = try await ParcelAuth.request("otp?redirect_to=" + ParcelAuth.callback, body:body)
            let now = Date().timeIntervalSince1970
            let previous = UserDefaults.standard.array(forKey:Self.mailKey) as? [Double] ?? []
            let sends = previous.filter { $0 > now - 3600 } + [now]
            UserDefaults.standard.set(sends,forKey:Self.mailKey)
            deferSend(ParcelAuth.nextSend(sends,now:now))
            try ParcelAuth.save("verifier",verifier)
            flash("邮件已发送。请在 10 分钟内使用最新链接。")
        } catch MailThrottle.retry(let seconds) {
            deferSend(Date().timeIntervalSince1970 + Double(seconds))
        } catch MailThrottle.hourly {
            flash("项目每小时的发信额度已用完。可使用最近 10 分钟内未打开的链接，或稍后再试。")
            deferSend(Date().timeIntervalSince1970 + 30)
        } catch { notice = error.localizedDescription }
    }

    func receive(_ url: URL) async {
        guard !busy, !signedIn, url.absoluteString.hasPrefix(ParcelAuth.callback + "?"),
              let verifier = ParcelAuth.stored("verifier") else { return }
        busy = true
        defer { busy = false }
        do {
            guard let code = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?
                .first(where:{$0.name == "code"})?.value else { throw AIError.link }
            try signIn(try await exchange("pkce", ["auth_code":code,"code_verifier":verifier]))
            ParcelAuth.clear("verifier")
            notice = ""
        } catch { notice = error.localizedDescription }
    }

    /// The 6–8 digit code in the sign-in email, for when opening the link on this device is awkward.
    /// Needs the email template to show {{ .Token }}.
    func verify(_ email: String, code: String) async {
        let digits = code.filter(\.isNumber)
        guard !busy, !signedIn, (6...8).contains(digits.count) else { return }
        busy = true
        defer { busy = false }
        do {
            let data = try await ParcelAuth.request("verify", body:["type":"email",
                "email":email.trimmingCharacters(in:.whitespacesAndNewlines),"token":digits])
            try signIn(data)
            ParcelAuth.clear("verifier")
            notice = ""
        } catch AIError.wait {
            flash("试得太频繁了，等一分钟再输。")
        } catch AIError.storage {
            notice = AIError.storage.localizedDescription
        } catch is URLError {
            flash("连不上网络，请稍后再试。")
        } catch {
            flash("验证码不对或已过期。用最新一封邮件里的验证码，10 分钟内有效。")
        }
    }

    private func exchange(_ grant:String, _ body:[String:String]) async throws -> Data {
        try await ParcelAuth.request("token?grant_type=" + grant,body:body)
    }

    /// A new sign-in. Another account's data on the phone must not be mixed in, so that asks first.
    private func signIn(_ data: Data) throws {
        let session = try JSONDecoder().decode(ParcelAuth.Session.self,from:data)
        guard let account = ParcelAuth.account(session.access_token) else { throw AIError.link }
        if let owner = ParcelStore.shared.owner, owner != account.id {
            switching = Pending(session: session, account: account)
            return
        }
        _ = try adopt(session)
    }

    func confirmSwitch() {
        guard let switching else { return }
        do {
            try ParcelStore.shared.switchAccount(to: switching.account.id)
            _ = try adopt(switching.session)
            self.switching = nil
            notice = ""
        } catch { notice = error.localizedDescription }
    }

    func cancelSwitch() {
        switching = nil
        notice = ""
    }

    private func adopt(_ session: ParcelAuth.Session) throws -> String {
        try ParcelAuth.save("refresh",session.refresh_token)
        if let account = ParcelAuth.account(session.access_token) {
            ParcelStore.shared.claim(for: account.id)
            email = account.email
            if let email { try? ParcelAuth.save("email", email) }
        }
        expires = Date().addingTimeInterval(Double(session.expires_in)-60)
        current = session
        signedIn = true
        return session.access_token
    }

    func access() async throws -> String {
        // Someone else is refreshing (sync and the assistant can ask at once): use what they get.
        while busy { try await Task.sleep(for: .milliseconds(100)) }
        if let current, expires > Date() { return current.access_token }
        guard let token = ParcelAuth.stored("refresh") else { throw AIError.login }
        busy = true
        defer { busy = false }
        do {
            let data = try await exchange("refresh_token",["refresh_token":token])
            // Signed out while waiting: don't sign back in.
            guard signedIn, ParcelAuth.stored("refresh") == token else { throw AIError.login }
            return try adopt(try JSONDecoder().decode(ParcelAuth.Session.self, from: data))
        }
        catch AIError.login { signOut(); throw AIError.login }
    }

    func signOut() {
        ParcelAuth.clear("refresh")
        ParcelAuth.clear("verifier")
        ParcelAuth.clear("email")
        email = nil
        current = nil
        notice = ""
        signedIn = false
    }
}

/// `ParcelStore.notice` as a small capsule above the tab bar for two seconds. It needs no tap.
private struct NoticeBanner: View {
    @ObservedObject var store: ParcelStore

    var body: some View {
        ZStack {
            if let notice = store.notice {
                Label(notice, systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18).padding(.vertical, 11)
                    .background(Orbital.ink.opacity(0.9), in: Capsule())
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: notice) {
                        UIAccessibility.post(notification: .announcement, argument: notice)
                        try? await Task.sleep(for: .seconds(2))
                        withAnimation { store.notice = nil }
                    }
            }
        }
        .animation(.spring(duration: 0.3), value: store.notice)
        .padding(.bottom, 110)
        .allowsHitTesting(false)
    }
}

/// The timer grows out of the Today card when it was opened there; otherwise it slides up as before.
struct FocusZoom: ViewModifier {
    static let id = "focus-card"
    let space: Namespace.ID?

    func body(content: Content) -> some View {
        if let space { content.navigationTransition(.zoom(sourceID: Self.id, in: space)) } else { content }
    }
}

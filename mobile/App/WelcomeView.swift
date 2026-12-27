import SwiftUI

/// The pages for people new to Parcel: the welcome pages, 账号 in Settings and the yes to AI. Written, but kept out of
/// the daily app until the rest has settled; change `enabled` to bring them in. Signing in stays in 小P meanwhile.
enum Onboarding {
    #if DEBUG
    /// To look at them before then: launch a debug build with `-onboarding YES`.
    static let enabled = UserDefaults.standard.bool(forKey: "onboarding")
    #else
    static let enabled = false
    #endif
}

/// Signing in by email, as Form sections: the welcome pages, Settings and the assistant all show the same ones.
struct LoginSections: View {
    @EnvironmentObject private var login: CloudLogin
    @Environment(\.openURL) private var openURL
    @State private var email = ""
    @State private var code = ""
    @State private var link = ""
    @State private var pasting = false

    private var digits: Int { code.filter(\.isNumber).count }

    var body: some View {
        Group {
            if let other = login.switching { switchSection(other) } else { signIn }
        }
        .onAppear { login.forms += 1 }
        .onDisappear { login.forms -= 1 }
    }

    @ViewBuilder private var signIn: some View {
        Section {
            TextField("邮箱", text: $email)
                .keyboardType(.emailAddress).textContentType(.emailAddress)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            TimelineView(.periodic(from: .now, by: 1)) { tick in
                let seconds = max(0, Int(ceil(login.retryAt - tick.date.timeIntervalSince1970)))
                Button(seconds > 0 ? "\(seconds) 秒后可以重发" : "发送登录邮件") {
                    Task { await login.sendLink(email) }
                }
                .disabled(login.busy || !email.contains("@") || seconds > 0)
            }
            TextField("邮件里的验证码", text: $code)
                .keyboardType(.numberPad).textContentType(.oneTimeCode)
            Button("登录") { Task { await login.verify(email, code: code); code = "" } }
                .disabled(login.busy || !email.contains("@") || !(6...8).contains(digits))
            if login.busy { ProgressView() }
            if !login.notice.isEmpty { Text(login.notice).font(.callout) }
        } header: { Text("用邮箱登录") } footer: {
            Text("内测期间，用报名时填的邮箱。同一个账号用于同步和小P，不用设密码。")
        }
        Section {
            DisclosureGroup("邮件里只有链接？", isExpanded: $pasting) {
                Text("在这台手机上点开邮件里的链接就会登录。打不开时，复制链接粘贴到这里：")
                    .font(.footnote).foregroundStyle(.secondary)
                SecureField("粘贴登录链接", text: $link)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .privacySensitive()
                Button("用链接登录") {
                    guard let url = ParcelAuth.mailURL(link) else {
                        login.flash("请复制 Parcel 邮件中登录按钮的完整链接。")
                        return
                    }
                    link = ""
                    openURL(url) { ok in
                        if !ok { login.flash("无法打开链接，请在这台设备的 Safari 中打开。") }
                    }
                }
                .disabled(login.busy || link.isEmpty)
            }
        } footer: {
            Text("登录后，任务、分支、固定事件、专注记录和目标会自动同步到云端，可以在设置里关掉。饮食和睡眠默认不上传；「我的说明书」和\(ConfessionRoom.name)不会同步。")
        }
    }

    private func switchSection(_ other: CloudLogin.Pending) -> some View {
        Section {
            Button("换到 \(other.email ?? "这个账号")") { login.confirmSwitch() }
            Button("取消", role: .cancel) { login.cancelSwitch() }
            if !login.notice.isEmpty { Text(login.notice).font(.callout) }
        } header: { Text("这台手机上是另一个账号的数据") } footer: {
            Text("换过去以后，现在的任务和记录会收起来，不会混进新账号。它们留在这台手机上，换回原来的账号就会回来。")
        }
    }
}

/// The user's yes to sending what they tell 小P to DeepSeek. Asked once per account on this phone.
enum AIConsent {
    static let key = "parcel.ai.consent"
    static var given: Bool { !Onboarding.enabled || UserDefaults.standard.bool(forKey: key) }
}

struct AIConsentView: View {
    @AppStorage(AIConsent.key) private var consent = false
    let decline: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                CatAvatar(size: 72)
                Text("小P 会用到 DeepSeek").font(.title2.bold())
                Text("你和小P说的话，还有对临时列表说的话，会发给 DeepSeek（一家 AI 公司）来理解。同意之前什么都不会发。")
                VStack(alignment: .leading, spacing: 10) {
                    Label("会发送：最近的对话、待确认的草稿、没完成的计划和目标", systemImage: "arrow.up.circle")
                    Label("你打开开关才发送：饭点和饮食计划、「我的说明书」", systemImage: "switch.2")
                    Label("不会发送：专注记录、睡眠、\(ConfessionRoom.name)里的话", systemImage: "lock")
                }
                .font(.subheadline)
                Text("在对话里主动说到的内容都会发送，别写不想给别人看的事。").font(.footnote).foregroundStyle(.secondary)
                Button { consent = true } label: { WelcomeView.wide("同意，开始聊") }.buttonStyle(.plain)
                Button("先不用小P", action: decline)
                    .font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 44)
            }
            .padding(24)
        }
        .background(Color(.systemGroupedBackground))
    }
}

/// The first open on a new phone: what Parcel is, signing in, and a first plan. Every page can be skipped.
/// A phone that already has Parcel data never sees it.
struct WelcomeView: View {
    @EnvironmentObject private var store: ParcelStore
    @EnvironmentObject private var login: CloudLogin
    /// Kept, as reading the sign-in email can take the user out of the app for a while.
    @AppStorage("parcel.welcome.step") private var step = 0
    @State private var wake = 7 * 60 + 30
    @State private var sleep = 23 * 60
    @State private var title = ""
    @State private var estimate = 25

    static func wide(_ text: String) -> some View {
        Text(text).font(.headline).foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(Color(red: 0.09, green: 0.24, blue: 0.18), in: RoundedRectangle(cornerRadius: 16))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if step > 0 {
                    Button("上一步", systemImage: "chevron.backward") { go(step - 1) }.labelStyle(.iconOnly)
                        .frame(width: 44, height: 44)
                }
                Spacer()
                Button("全部跳过") { store.finishWelcome() }
                    .font(.subheadline).foregroundStyle(.secondary).frame(minHeight: 44)
            }
            .padding(.horizontal, 20)
            switch step {
            case 0: intro
            case 1: account
            default: firstPlan
            }
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .onChange(of: login.signedIn) { if login.signedIn && step == 1 { go(2) } }
    }

    private func go(_ to: Int) { withAnimation { step = to } }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 22) {
            Spacer()
            CatAvatar(size: 96, face: .happy)
            Text("计划没做完，\n不算失败").font(.largeTitle.bold())
            VStack(alignment: .leading, spacing: 16) {
                Label("说一句要做什么，Parcel 帮你排进今天", systemImage: "text.bubble")
                Label("累了或来劲了，动一下状态条就重新排", systemImage: "slider.horizontal.3")
                Label("一次只看一件事，点一下就开始", systemImage: "timer")
            }
            Spacer()
            Button { go(1) } label: { Self.wide("开始") }.buttonStyle(.plain)
        }
        .padding(24)
    }

    private var account: some View {
        VStack(spacing: 0) {
            Form {
                if login.signedIn {
                    Label("已登录", systemImage: "checkmark.circle.fill")
                } else {
                    LoginSections()
                }
            }
            Button { go(2) } label: {
                Text(login.signedIn ? "下一步" : "先不登录，直接用").font(.headline).frame(maxWidth: .infinity, minHeight: 50)
            }
            .disabled(login.busy)
            Text("不登录也能用任务、排程和番茄钟。和小P聊天、同步需要登录，以后在设置里也能登录。")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(.horizontal, 24).padding(.bottom, 12)
        }
    }

    private var firstPlan: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    DatePicker("一般几点起床", selection: time($wake), displayedComponents: .hourAndMinute)
                    DatePicker("一般几点睡觉", selection: time($sleep), displayedComponents: .hourAndMinute)
                } header: { Text("作息") } footer: { Text("大概就行，Parcel 会照着它安排。以后在设置里能改。") }
                if store.data.tasks.isEmpty {
                    Section {
                        TextField("比如：整理笔记", text: $title)
                        Picker("大概要多久", selection: $estimate) {
                            Text("25 分钟").tag(25)
                            Text("1 小时").tag(60)
                            Text("2 小时").tag(120)
                        }
                    } header: { Text("第一件想做的事") } footer: { Text("可以不填。写小一点，越容易开始越好。") }
                }
            }
            Button { finish() } label: { Self.wide("排好，进入 Parcel") }.buttonStyle(.plain)
                .disabled(wake == sleep)
                .padding(.horizontal, 24)
            Text("接下来系统会问要不要通知：饭点、睡觉和番茄钟结束时提醒你。")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(.horizontal, 24).padding(.vertical, 12)
        }
    }

    private func finish() {
        guard store.change({ $0.beginPlanning(wake: wake, sleep: sleep, title: title, estimate: estimate) }) else { return }
        store.finishWelcome()
    }

    private func time(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding(get: {
            Calendar.current.date(bySettingHour: minutes.wrappedValue / 60, minute: minutes.wrappedValue % 60, second: 0, of: .now) ?? .now
        }, set: {
            let parts = Calendar.current.dateComponents([.hour, .minute], from: $0)
            minutes.wrappedValue = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        })
    }
}

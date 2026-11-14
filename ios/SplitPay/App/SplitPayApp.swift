import SwiftData
import SwiftUI

@main
struct SplitPayApp: App {
    @State private var services: AppServices

    init() {
        let demo = DebugOptions.demo
        let container: ModelContainer
        do {
            container = try ModelContainer(for: Ledger.self, Member.self, Expense.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: demo))
        } catch {
            fatalError("无法打开本地数据库: \(error)")
        }
        let profile: Profile
        if demo, let defaults = UserDefaults(suiteName: "app.lishuyu.splitpay.demo") {
            defaults.removePersistentDomain(forName: "app.lishuyu.splitpay.demo")
            profile = Profile(defaults: defaults)
        } else {
            profile = Profile()
        }
        let services = AppServices(container: container, profile: profile)
        if demo { DemoData.seed(into: container.mainContext, profile: profile) }
        _services = State(initialValue: services)
        Log.app.info("launch demo=\(demo) api=\(Bundle.main.object(forInfoDictionaryKey: "SplitPayAPIBaseURL") as? String ?? "-", privacy: .public)")
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(services)
                .modelContainer(services.container)
        }
    }
}

struct RootView: View {
    @Environment(AppServices.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = DebugOptions.route == "settleTab" ? 1 : (["settings", "paywall", "zelle"].contains(DebugOptions.route ?? "") ? 2 : 0)

    var body: some View {
        @Bindable var profile = app.profile
        TabView(selection: $tab) {
            Tab("账本", systemImage: "book.pages", value: 0) { LedgerListView() }
            Tab("结算", systemImage: "arrow.left.arrow.right.circle", value: 1) { SettleView() }
            Tab("我的", systemImage: "person.crop.circle", value: 2) { SettingsView() }
        }
        .sheet(isPresented: Binding(get: { !profile.onboarded }, set: { _ in })) {
            OnboardingView().interactiveDismissDisabled()
        }
        .onOpenURL { url in
            guard url.scheme == "splitpay", url.host == "join",
                  let code = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "code" })?.value else { return }
            Log.app.info("opened with join link")
            tab = 0
            app.pendingJoinCode = code
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task {
                await app.sync.syncAll()
                await app.store.refreshQuota()
            }
        }
        .task {
            guard !DebugOptions.demo else { return }
            app.store.start()
            await app.sync.syncAll()
        }
    }
}

/// 第一次打开：只问名字（记账时显示）和可选的 Zelle 收款账号。
struct OnboardingView: View {
    @Environment(AppServices.self) private var app
    @State private var name = ""
    @State private var zelle = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: "receipt")
                .font(.system(size: 44, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .padding(.top, 48)
            Text("拍小票，\n和同学把账算清").font(.system(size: 34, weight: .bold)).padding(.top, 20)
            Text("拍一张小票自动记账，谁付了多少、谁该给谁转多少一目了然，最后用 Zelle 一次结清。")
                .font(.body).foregroundStyle(.secondary).padding(.top, 12)

            VStack(alignment: .leading, spacing: 8) {
                Text("你的名字").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                TextField("同学们怎么称呼你", text: $name)
                    .textContentType(.givenName)
                    .focused($nameFocused)
                    .submitLabel(.done)
                    .padding(14)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                Text("Zelle 收款账号（可以以后再填）").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 10)
                TextField("邮箱或手机号", text: $zelle)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(14)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .padding(.top, 32)

            Spacer(minLength: 16)
            Button("开始记账") {
                app.profile.name = name.trimmingCharacters(in: .whitespaces)
                app.profile.zelleHandle = zelle.trimmingCharacters(in: .whitespaces)
                app.profile.onboarded = true
                Log.app.info("onboarding finished, zelle set: \(!zelle.isEmpty)")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            .padding(.bottom, 12)
        }
        .padding(.horizontal, 24)
        .background(Theme.paper.ignoresSafeArea())
        .onAppear { nameFocused = true }
    }
}

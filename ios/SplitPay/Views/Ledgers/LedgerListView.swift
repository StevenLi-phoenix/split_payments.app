import SwiftData
import SwiftUI

struct NewLedgerRequest: Identifiable {
    let kind: LedgerKind
    var id: String { kind.rawValue }
}

struct LedgerListView: View {
    @Environment(AppServices.self) private var app
    @Environment(\.modelContext) private var context
    @Query(sort: \Ledger.createdAt, order: .reverse) private var ledgers: [Ledger]
    @Query private var members: [Member]
    @Query private var expenses: [Expense]

    @State private var path: [String] = []
    @State private var newLedger: NewLedgerRequest?
    @State private var showJoin = false
    @State private var didRoute = false

    private var summaries: [LedgerSummary] {
        LedgerSummary.build(ledgers: ledgers, members: members, expenses: expenses)
    }

    var body: some View {
        let all = summaries
        let groups = all.filter { $0.ledger.kind == .group }
        let personal = all.filter { $0.ledger.kind == .personal }
        NavigationStack(path: $path) {
            Group {
                if all.isEmpty {
                    emptyState
                } else {
                    List {
                        Section {
                            OverviewCard(summaries: all)
                                .listRowInsets(EdgeInsets())
                                .listRowBackground(Color.clear)
                        }
                        if !groups.isEmpty {
                            Section("多人账本") {
                                ForEach(groups, id: \.ledger.id) { summary in
                                    NavigationLink(value: summary.ledger.id) { LedgerRow(summary: summary) }.cardRow()
                                }
                            }
                        }
                        if !personal.isEmpty {
                            Section("个人往来") {
                                ForEach(personal, id: \.ledger.id) { summary in
                                    NavigationLink(value: summary.ledger.id) { LedgerRow(summary: summary) }.cardRow()
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .paperBackground()
                    .safeAreaInset(edge: .bottom) { quickScanBar(all) }
                }
            }
            .navigationTitle("账本")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("新建多人账本", systemImage: "person.3") { newLedger = NewLedgerRequest(kind: .group) }
                        Button("新建个人往来", systemImage: "person.2") { newLedger = NewLedgerRequest(kind: .personal) }
                        Divider()
                        Button("用邀请码加入", systemImage: "qrcode.viewfinder") { showJoin = true }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("新建或加入账本")
                }
            }
            .navigationDestination(for: String.self) { LedgerDetailView(ledgerID: $0) }
        }
        .sheet(item: $newLedger) { request in
            NewLedgerSheet(kind: request.kind) { ledger in path = [ledger.id] }
        }
        .sheet(isPresented: $showJoin) {
            JoinLedgerSheet(initialCode: app.pendingJoinCode ?? "") { ledger in path = [ledger.id] }
                .onDisappear { app.pendingJoinCode = nil }
        }
        .onChange(of: app.pendingJoinCode) { _, code in
            if code != nil { showJoin = true }
        }
        .onAppear(perform: applyDebugRoute)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "receipt").font(.system(size: 52, weight: .light)).foregroundStyle(Color.accentColor)
            Text("还没有账本").font(.title2.weight(.semibold))
            Text("和同学出去玩、合租、聚餐，建一个多人账本；\n只是和某个人借钱还钱，建一个个人往来。")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            VStack(spacing: 10) {
                Button("新建多人账本") { newLedger = NewLedgerRequest(kind: .group) }.buttonStyle(PrimaryButtonStyle())
                Button("新建个人往来") { newLedger = NewLedgerRequest(kind: .personal) }.buttonStyle(SecondaryButtonStyle())
                Button("我有邀请码") { showJoin = true }.font(.subheadline.weight(.medium)).padding(.top, 6)
            }
            .padding(.top, 14)
            Spacer()
            Spacer()
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.paper.ignoresSafeArea())
    }

    /// 首页直接拍小票：只有一个账本就直接进，多个就先选记到哪个账本。
    @ViewBuilder
    private func quickScanBar(_ all: [LedgerSummary]) -> some View {
        Group {
            if all.count == 1, let only = all.first {
                Button { startScan(in: only.ledger.id) } label: { Label("拍小票", systemImage: "camera.viewfinder") }
                    .buttonStyle(PrimaryButtonStyle())
            } else {
                Menu {
                    ForEach(all, id: \.ledger.id) { summary in
                        Button(summary.ledger.name, systemImage: summary.ledger.kind == .group ? "person.3" : "person.2") { startScan(in: summary.ledger.id) }
                    }
                } label: {
                    Label("拍小票", systemImage: "camera.viewfinder")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .foregroundStyle(Theme.paper)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(LinearGradient(colors: [Theme.paper.opacity(0), Theme.paper], startPoint: .top, endPoint: .center).ignoresSafeArea(edges: .bottom))
    }

    private func startScan(in ledgerID: String) {
        ScanIntent.shared.ledgerID = ledgerID
        path = [ledgerID]
    }

    private func applyDebugRoute() {
        guard !didRoute, let route = DebugOptions.route else { return }
        didRoute = true
        switch route {
        case "ledger", "editor", "invite", "settle", "members", "balances", "scan":
            if let first = ledgers.last(where: { $0.kind == .group }) { path = [first.id] }
        case "personal":
            if let first = ledgers.first(where: { $0.kind == .personal }) { path = [first.id] }
        case "new": newLedger = NewLedgerRequest(kind: .group)
        case "join": showJoin = true
        default: break
        }
    }
}

/// 首页点“拍小票”后，进入账本详情时要自动打开扫描。
@MainActor
final class ScanIntent {
    static let shared = ScanIntent()
    var ledgerID: String?

    func consume(_ id: String) -> Bool {
        guard ledgerID == id else { return false }
        ledgerID = nil
        return true
    }
}

private struct OverviewCard: View {
    let summaries: [LedgerSummary]

    var body: some View {
        let byCurrency = Dictionary(grouping: summaries, by: { $0.ledger.currency })
        let currencies = byCurrency.keys.sorted { (byCurrency[$0]?.count ?? 0) > (byCurrency[$1]?.count ?? 0) }
        VStack(alignment: .leading, spacing: 14) {
            ForEach(currencies, id: \.self) { currency in
                let nets = (byCurrency[currency] ?? []).map(\.myNet)
                let receivable = nets.filter { $0 > 0 }.reduce(0, +)
                let payable = -nets.filter { $0 < 0 }.reduce(0, +)
                HStack(alignment: .top, spacing: 0) {
                    figure("别人欠我", receivable, currency, Theme.positive)
                    Divider().frame(height: 44).padding(.horizontal, 16)
                    figure("我欠别人", payable, currency, Theme.negative)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func figure(_ title: String, _ cents: Int, _ currency: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Text(Money.format(cents, currency: currency))
                .font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(cents == 0 ? Color.secondary : color)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct LedgerRow: View {
    let summary: LedgerSummary

    var body: some View {
        let ledger = summary.ledger
        HStack(spacing: 12) {
            Image(systemName: ledger.kind == .group ? "person.3.fill" : "person.2.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(Theme.memberColor(ledger.colorIndex), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(ledger.name).font(.body.weight(.medium)).lineLimit(1)
                    if ledger.isShared {
                        Image(systemName: "person.2.wave.2").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("已共享")
                    }
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            NetLabel(cents: summary.myNet, currency: ledger.currency)
        }
        .padding(.vertical, 4)
    }

    private var subtitle: String {
        if summary.ledger.kind == .personal {
            return summary.expenses.isEmpty ? "还没有往来" : "\(summary.expenses.count) 笔往来"
        }
        return "\(summary.members.count) 人 · \(summary.expenseCount) 笔 · \(Money.format(summary.spentCents, currency: summary.ledger.currency))"
    }
}

// MARK: - 新建账本

struct NewLedgerSheet: View {
    let kind: LedgerKind
    let onCreated: (Ledger) -> Void

    @Environment(AppServices.self) private var app
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var others: [String] = ["", ""]
    @State private var personName = ""
    @State private var personZelle = ""
    @State private var currency = "USD"
    @FocusState private var focus: Int?

    private var validOthers: [String] { others.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
    private var canCreate: Bool {
        kind == .group ? !name.trimmingCharacters(in: .whitespaces).isEmpty && !validOthers.isEmpty : !personName.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                if kind == .group {
                    Section("账本名称") {
                        TextField("比如：纽约周末、室友水电", text: $name).focused($focus, equals: -1)
                    }
                    Section {
                        HStack {
                            Avatar(name: app.profile.displayName, colorIndex: 0, size: 28)
                            Text(app.profile.displayName)
                            Spacer()
                            Text("我").font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(others.indices, id: \.self) { index in
                            HStack {
                                Avatar(name: others[index].isEmpty ? "?" : others[index], colorIndex: index + 1, size: 28, filled: !others[index].isEmpty)
                                TextField("同学的名字", text: $others[index])
                                    .focused($focus, equals: index)
                                    .submitLabel(.next)
                                    .onSubmit {
                                        if index == others.count - 1 { others.append("") }
                                        focus = index + 1
                                    }
                            }
                        }
                        Button("再加一个人", systemImage: "plus") {
                            others.append("")
                            focus = others.count - 1
                        }
                    } header: {
                        Text("成员")
                    } footer: {
                        Text("同学不需要装 App：你来记账，他们用邀请链接在网页上看账单。装了 App 的同学可以用邀请码一起记。")
                    }
                } else {
                    Section {
                        TextField("对方的名字", text: $personName).focused($focus, equals: -1)
                        TextField("对方的 Zelle 账号（可选）", text: $personZelle)
                            .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                    } header: {
                        Text("和谁的往来")
                    } footer: {
                        Text("借出、借入、帮忙垫付都记在这里，随时能看到谁欠谁多少，最后一次结清。")
                    }
                }
                Section("币种") {
                    Picker("币种", selection: $currency) {
                        ForEach(supportedCurrencies, id: \.self) { Text($0).tag($0) }
                    }
                }
            }
            .paperBackground()
            .navigationTitle(kind == .group ? "新建多人账本" : "新建个人往来")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("创建", action: create).disabled(!canCreate) }
            }
            .onAppear {
                currency = app.profile.defaultCurrency
                focus = -1
            }
        }
    }

    private func create() {
        let ledger: Ledger
        if kind == .group {
            ledger = context.createLedger(name: name.trimmingCharacters(in: .whitespaces), kind: .group, currency: currency,
                                          memberNames: validOthers, myName: app.profile.displayName, myZelle: app.profile.zelleHandle)
        } else {
            let person = personName.trimmingCharacters(in: .whitespaces)
            ledger = context.createLedger(name: person, kind: .personal, currency: currency, memberNames: [person],
                                          myName: app.profile.displayName, myZelle: app.profile.zelleHandle)
            if let other = context.members(in: ledger.id).last, !personZelle.trimmingCharacters(in: .whitespaces).isEmpty {
                other.zelle = personZelle.trimmingCharacters(in: .whitespaces)
                context.saveLogged("personZelle")
            }
        }
        dismiss()
        onCreated(ledger)
    }
}

// MARK: - 用邀请码加入

struct JoinLedgerSheet: View {
    var initialCode: String
    let onJoined: (Ledger) -> Void

    @Environment(AppServices.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var joining = false
    @State private var errorText: String?
    @FocusState private var focused: Bool

    private var cleaned: String { code.uppercased().filter { $0.isLetter || $0.isNumber } }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("输入同学发来的 8 位邀请码，加入后你们看到的是同一本账，谁记的都会同步。")
                    .font(.subheadline).foregroundStyle(.secondary)
                TextField("邀请码", text: $code)
                    .font(.system(size: 30, weight: .semibold, design: .monospaced))
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.center)
                    .focused($focused)
                    .padding(.vertical, 18)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .onSubmit(join)
                if let errorText {
                    Label(errorText, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(Theme.negative)
                }
                Button(action: join) {
                    if joining { ProgressView().tint(Theme.paper) } else { Text("加入账本") }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(cleaned.count < 6 || joining)
                Spacer()
            }
            .padding(20)
            .background(Theme.paper.ignoresSafeArea())
            .navigationTitle("加入账本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .onAppear {
                code = initialCode
                focused = true
                if cleaned.count >= 6 { join() }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func join() {
        guard cleaned.count >= 6, !joining else { return }
        joining = true
        errorText = nil
        Task {
            do {
                let ledger = try await app.sync.join(code: cleaned)
                dismiss()
                onJoined(ledger)
            } catch {
                errorText = error.localizedDescription
            }
            joining = false
        }
    }
}

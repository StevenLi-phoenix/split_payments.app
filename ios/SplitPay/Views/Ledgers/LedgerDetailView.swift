import SwiftData
import SwiftUI

enum DetailSheet: Identifiable {
    case newExpense(ExpenseDraft)
    case editExpense(String)
    case invite
    case members
    case whoAmI
    case settle(SettleRequest)

    var id: String {
        switch self {
        case .newExpense(let draft): "new-\(draft.id)"
        case .editExpense(let id): "edit-\(id)"
        case .invite: "invite"
        case .members: "members"
        case .whoAmI: "whoami"
        case .settle(let request): "settle-\(request.id)"
        }
    }
}

private enum DetailTab: String, CaseIterable {
    case entries = "账目"
    case balances = "余额"
    case settle = "结清"
}

struct LedgerDetailView: View {
    let ledgerID: String

    @Environment(AppServices.self) private var app
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Query private var ledgers: [Ledger]
    @Query private var members: [Member]
    @Query private var expenses: [Expense]

    @State private var tab: DetailTab = .entries
    @State private var sheet: DetailSheet?
    @State private var showScan = false
    @State private var pendingDraft: ExpenseDraft?
    @State private var confirmDelete = false
    @State private var showRename = false
    @State private var renameText = ""
    @State private var didRoute = false

    init(ledgerID: String) {
        self.ledgerID = ledgerID
        _ledgers = Query(filter: #Predicate<Ledger> { $0.id == ledgerID })
        _members = Query(filter: #Predicate<Member> { $0.ledgerID == ledgerID && !$0.isRemoved }, sort: \Member.createdAt)
        _expenses = Query(filter: #Predicate<Expense> { $0.ledgerID == ledgerID && !$0.isRemoved }, sort: \Expense.date, order: .reverse)
    }

    var body: some View {
        if let ledger = ledgers.first {
            content(ledger, LedgerSummary(ledger: ledger, members: members, expenses: expenses))
        } else {
            ContentUnavailableView("账本不存在", systemImage: "book.closed", description: Text("它可能已经被删除。"))
        }
    }

    private func content(_ ledger: Ledger, _ summary: LedgerSummary) -> some View {
        List {
            Section {
                BalanceStrip(summary: summary)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                if let error = app.sync.errors[ledgerID] {
                    Label("同步失败：\(error)", systemImage: "exclamationmark.icloud")
                        .font(.footnote).foregroundStyle(Theme.negative).cardRow()
                }
                if ledger.myMemberID == nil || summary.member(ledger.myMemberID ?? "") == nil {
                    Button { sheet = .whoAmI } label: {
                        Label("告诉我们你是哪位成员，才能算出你的应收应付", systemImage: "person.crop.circle.badge.questionmark").font(.footnote)
                    }
                    .cardRow()
                }
                Picker("视图", selection: $tab) {
                    ForEach(DetailTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            switch tab {
            case .entries: entries(summary)
            case .balances: balances(summary)
            case .settle: settle(summary)
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .paperBackground()
        .navigationTitle(ledger.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar(ledger) }
        .safeAreaInset(edge: .bottom) { bottomBar(ledger) }
        .refreshable { await app.sync.sync(ledgerID) }
        .sheet(item: $sheet) { sheetContent($0, ledger: ledger, summary: summary) }
        .fullScreenCover(isPresented: $showScan, onDismiss: {
            // 扫描界面完全收起后再弹出编辑器，避免两个弹层打架
            if let draft = pendingDraft {
                pendingDraft = nil
                sheet = .newExpense(draft)
            }
        }) {
            ScanFlowView(currency: ledger.currency) { draft in pendingDraft = draft }
        }
        .alert("重命名账本", isPresented: $showRename) {
            TextField("名称", text: $renameText)
            Button("取消", role: .cancel) {}
            Button("保存") {
                let name = renameText.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { return }
                ledger.name = name
                context.touch(ledger)
                context.saveLogged("rename")
                app.sync.syncSoon(ledgerID)
            }
        }
        .confirmationDialog(ledger.isShared ? "退出并删除这个账本？" : "删除这个账本？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(ledger.isShared ? "退出并从本机删除" : "删除账本和全部账目", role: .destructive) {
                dismiss()
                Task { await app.sync.leaveAndDelete(ledger) }
            }
        } message: {
            Text(ledger.isShared ? "其他成员的数据不受影响，之后可以用邀请码重新加入。" : "删除后无法恢复。")
        }
        .task(id: ledgerID) {
            // 共享账本打开期间定时同步，别人记的账十几秒内出现
            while !Task.isCancelled {
                await app.sync.sync(ledgerID)
                try? await Task.sleep(for: .seconds(12))
            }
        }
        .onAppear { onAppear(ledger, summary) }
    }

    // MARK: 账目

    @ViewBuilder
    private func entries(_ summary: LedgerSummary) -> some View {
        if expenses.isEmpty {
            Section {
                VStack(spacing: 8) {
                    Image(systemName: "camera.viewfinder").font(.system(size: 34, weight: .light)).foregroundStyle(Color.accentColor)
                    Text("还没有账目").font(.headline)
                    Text(summary.ledger.kind == .group ? "拍一张小票，或者手动记一笔。" : "记下第一笔借款或垫付。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                .cardRow()
            }
        } else {
            let days = Dictionary(grouping: expenses) { Calendar.current.startOfDay(for: $0.date) }
            ForEach(days.keys.sorted(by: >), id: \.self) { day in
                Section(day.formatted(.dateTime.month().day().weekday().locale(Locale(identifier: "zh_CN")))) {
                    ForEach(days[day] ?? []) { expense in
                        Button {
                            if expense.kind == .expense { sheet = .editExpense(expense.id) }
                        } label: {
                            ExpenseRow(expense: expense, summary: summary)
                        }
                        .buttonStyle(.plain)
                        .cardRow()
                        .swipeActions(edge: .trailing) {
                            Button("删除", systemImage: "trash", role: .destructive) {
                                context.remove(expense)
                                app.sync.syncSoon(ledgerID)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: 余额

    @ViewBuilder
    private func balances(_ summary: LedgerSummary) -> some View {
        Section {
            ForEach(summary.members) { member in
                let totals = summary.totals[member.id] ?? MemberTotals()
                HStack(spacing: 12) {
                    Avatar(name: member.name, colorIndex: member.colorIndex)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(member.id == summary.ledger.myMemberID ? "\(member.name)（我）" : member.name).font(.body.weight(.medium))
                        Text("付了 \(Money.format(totals.paid, currency: summary.ledger.currency)) · 应摊 \(Money.format(totals.owed, currency: summary.ledger.currency))")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    NetLabel(cents: totals.net, currency: summary.ledger.currency)
                }
                .padding(.vertical, 3)
                .cardRow()
            }
        } footer: {
            Text("共 \(summary.expenseCount) 笔，合计 \(Money.format(summary.spentCents, currency: summary.ledger.currency))。应收/应付已经扣掉了记录过的转账。")
        }
    }

    // MARK: 结清

    @ViewBuilder
    private func settle(_ summary: LedgerSummary) -> some View {
        if summary.transfers.isEmpty {
            Section {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.seal").font(.system(size: 34, weight: .light)).foregroundStyle(Theme.positive)
                    Text("都结清了").font(.headline)
                    Text("现在没有人需要转账。").font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                .cardRow()
            }
        } else {
            Section {
                ForEach(summary.transfers) { transfer in
                    Button {
                        sheet = .settle(SettleRequest(transfer: transfer, summary: summary))
                    } label: {
                        TransferRow(transfer: transfer, summary: summary)
                    }
                    .buttonStyle(.plain)
                    .cardRow()
                }
            } header: {
                Text("最少 \(summary.transfers.count) 笔转账就能两清")
            } footer: {
                Text("点一笔查看 Zelle 收款信息，转完后标记结清。")
            }
        }
    }

    // MARK: 工具栏和底栏

    @ToolbarContentBuilder
    private func toolbar(_ ledger: Ledger) -> some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button { sheet = .invite } label: { Image(systemName: "person.badge.plus") }
                .accessibilityLabel("邀请同学")
        }
        ToolbarItem(placement: .secondaryAction) {
            Button("成员", systemImage: "person.2") { sheet = .members }
        }
        ToolbarItem(placement: .secondaryAction) {
            Button("重命名", systemImage: "pencil") {
                renameText = ledger.name
                showRename = true
            }
        }
        if ledger.isShared, let code = ledger.inviteCode {
            ToolbarItem(placement: .secondaryAction) {
                Button("网页版账单", systemImage: "safari") {
                    if let url = URL(string: "https://split.lishuyu.app/j/\(code)") { openURL(url) }
                }
            }
        }
        ToolbarItem(placement: .secondaryAction) {
            Button(ledger.isShared ? "退出并删除" : "删除账本", systemImage: "trash", role: .destructive) { confirmDelete = true }
        }
    }

    private func bottomBar(_ ledger: Ledger) -> some View {
        HStack(spacing: 10) {
            Button { showScan = true } label: { Label("拍小票", systemImage: "camera.viewfinder") }
                .buttonStyle(PrimaryButtonStyle())
            Button { sheet = .newExpense(ExpenseDraft()) } label: {
                Label(ledger.kind == .personal ? "记一笔往来" : "手动记一笔", systemImage: "square.and.pencil")
            }
            .buttonStyle(SecondaryButtonStyle())
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(LinearGradient(colors: [Theme.paper.opacity(0), Theme.paper], startPoint: .top, endPoint: .center).ignoresSafeArea(edges: .bottom))
    }

    @ViewBuilder
    private func sheetContent(_ sheet: DetailSheet, ledger: Ledger, summary: LedgerSummary) -> some View {
        switch sheet {
        case .newExpense(let draft):
            ExpenseEditorView(ledger: ledger, members: members, draft: draft, editing: nil)
        case .editExpense(let id):
            if let expense = expenses.first(where: { $0.id == id }) {
                ExpenseEditorView(ledger: ledger, members: members, draft: ExpenseDraft(), editing: expense)
            }
        case .invite:
            InviteSheet(ledger: ledger)
        case .members:
            MembersSheet(ledger: ledger, summary: summary)
        case .whoAmI:
            WhoAmISheet(ledger: ledger, members: members)
        case .settle(let request):
            SettleSheet(request: request)
        }
    }

    private func onAppear(_ ledger: Ledger, _ summary: LedgerSummary) {
        if ScanIntent.shared.consume(ledgerID) { showScan = true }
        guard !didRoute else { return }
        didRoute = true
        switch DebugOptions.route {
        case "editor":
            var draft = ExpenseDraft()
            draft.title = "Trader Joe's"
            draft.amountCents = 4003
            draft.category = "groceries"
            draft.taxCents = 102
            draft.splitMode = .itemized
            draft.items = [LineItem(name: "ORG BANANAS", cents: 129), LineItem(name: "MANDARIN CHICKEN", cents: 549, assignees: [members.first?.id ?? ""]),
                           LineItem(name: "GREEK YOGURT", quantity: 2, cents: 798), LineItem(name: "SOURDOUGH BREAD", cents: 399)]
            sheet = .newExpense(draft)
        case "invite": sheet = .invite
        case "members": sheet = .members
        case "balances": tab = .balances
        case "settle":
            tab = .settle
            if let transfer = summary.transfers.first(where: { $0.to == ledger.myMemberID }) ?? summary.transfers.first {
                sheet = .settle(SettleRequest(transfer: transfer, summary: summary))
            }
        case "scan": showScan = true
        default: break
        }
    }
}

// MARK: - 子视图

private struct BalanceStrip: View {
    let summary: LedgerSummary

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(summary.members) { member in
                    let net = summary.totals[member.id]?.net ?? 0
                    VStack(spacing: 6) {
                        Avatar(name: member.name, colorIndex: member.colorIndex, size: 40)
                        Text(member.id == summary.ledger.myMemberID ? "我" : member.name).font(.caption.weight(.medium)).lineLimit(1)
                        NetLabel(cents: net, currency: summary.ledger.currency, compact: true)
                    }
                    .frame(minWidth: 76)
                    .padding(.vertical, 12)
                    .padding(.horizontal, 6)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.vertical, 2)
        }
    }
}

private struct ExpenseRow: View {
    let expense: Expense
    let summary: LedgerSummary

    var body: some View {
        let currency = summary.ledger.currency
        HStack(spacing: 12) {
            Image(systemName: expense.kind == .transfer ? "arrow.right" : Category.find(expense.category).symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(expense.kind == .transfer ? Theme.positive : Color.accentColor)
                .frame(width: 36, height: 36)
                .background((expense.kind == .transfer ? Theme.positive : Color.accentColor).opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium)).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(Money.format(expense.amountCents, currency: currency)).font(.callout.weight(.semibold).monospacedDigit())
                if let effect = myEffect, effect != 0, expense.kind == .expense {
                    Text((effect > 0 ? "我应收 " : "我应付 ") + Money.format(abs(effect), currency: currency))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(effect > 0 ? Theme.positive : Theme.negative)
                }
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }

    private var title: String {
        if expense.kind == .transfer {
            return "\(summary.name(expense.payerID)) → \(summary.name(expense.shares.first?.memberID ?? ""))"
        }
        return expense.title.isEmpty ? "未命名" : expense.title
    }

    private var subtitle: String {
        if expense.kind == .transfer { return "转账结清" }
        let count = expense.shares.filter { $0.cents != 0 }.count
        let payer = expense.payerID == summary.ledger.myMemberID ? "我" : summary.name(expense.payerID)
        return count == 1 ? "\(payer) 付 · \(summary.name(expense.shares.first { $0.cents != 0 }?.memberID ?? "")) 承担" : "\(payer) 付 · \(count) 人分"
    }

    /// 这笔账让“我”的余额变化了多少
    private var myEffect: Int? {
        guard let me = summary.ledger.myMemberID else { return nil }
        let paid = expense.payerID == me ? expense.amountCents : 0
        let share = expense.shares.first { $0.memberID == me }?.cents ?? 0
        return paid - share
    }
}

struct TransferRow: View {
    let transfer: Transfer
    let summary: LedgerSummary

    var body: some View {
        let me = summary.ledger.myMemberID
        HStack(spacing: 10) {
            if let from = summary.member(transfer.from) { Avatar(name: from.name, colorIndex: from.colorIndex, size: 32) }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(transfer.from == me ? "我" : summary.name(transfer.from)).font(.body.weight(.medium))
                    Image(systemName: "arrow.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(transfer.to == me ? "我" : summary.name(transfer.to)).font(.body.weight(.medium))
                }
                if transfer.from == me || transfer.to == me {
                    Text(transfer.from == me ? "你需要转出" : "你会收到").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Text(Money.format(transfer.cents, currency: summary.ledger.currency))
                .font(.callout.weight(.semibold).monospacedDigit())
                .foregroundStyle(transfer.to == me ? Theme.positive : (transfer.from == me ? Theme.negative : Color.primary))
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}

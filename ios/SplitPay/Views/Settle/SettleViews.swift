import SwiftData
import SwiftUI

/// 要结清的一笔：某个账本里 from 应该付给 to 多少
struct SettleItem: Identifiable, Hashable {
    let id = UUID()
    var ledgerID: String
    var ledgerName: String
    var fromID: String
    var toID: String
    var cents: Int
}

enum SettlePerspective: Hashable {
    case iPay
    case iReceive
    case others(from: String, to: String) // 我只是帮忙记账，转账双方都不是我
}

/// 结清弹层要处理的内容：可能是一个账本里的一笔，也可能是和同一个人跨多个账本合并后的净额
struct SettleRequest: Identifiable, Hashable {
    let id = UUID()
    var counterpartName: String
    var counterpartColor: Int
    /// 收款人的 Zelle 账号（我付款时是对方的；别人之间转账时是收款方的）
    var payeeZelle: String
    /// 收款人的成员记录（账号为空时可以当场补上）
    var payeeMemberID: String?
    var perspective: SettlePerspective
    var currency: String
    /// 净额，恒为非负；0 表示互相抵消
    var netCents: Int
    var items: [SettleItem]

    init(transfer: Transfer, summary: LedgerSummary) {
        let me = summary.ledger.myMemberID
        let from = summary.member(transfer.from)
        let to = summary.member(transfer.to)
        if transfer.from == me {
            perspective = .iPay
            counterpartName = to?.name ?? "对方"
            counterpartColor = to?.colorIndex ?? 0
        } else if transfer.to == me {
            perspective = .iReceive
            counterpartName = from?.name ?? "对方"
            counterpartColor = from?.colorIndex ?? 0
        } else {
            perspective = .others(from: from?.name ?? "?", to: to?.name ?? "?")
            counterpartName = to?.name ?? "对方"
            counterpartColor = to?.colorIndex ?? 0
        }
        payeeZelle = to?.zelle ?? ""
        payeeMemberID = transfer.to == me ? nil : transfer.to
        currency = summary.ledger.currency
        netCents = transfer.cents
        items = [SettleItem(ledgerID: summary.ledger.id, ledgerName: summary.ledger.name, fromID: transfer.from, toID: transfer.to, cents: transfer.cents)]
    }

    init(counterparty: Counterparty) {
        counterpartName = counterparty.name
        counterpartColor = counterparty.colorIndex
        payeeZelle = counterparty.zelle
        payeeMemberID = counterparty.memberIDs.first
        perspective = counterparty.net >= 0 ? .iReceive : .iPay
        currency = counterparty.currency
        netCents = abs(counterparty.net)
        items = counterparty.items
    }
}

/// 和同一个人（按名字）在所有账本里的往来合并
struct Counterparty: Identifiable {
    var id: String { currency + "|" + key }
    var key: String
    var name: String
    var colorIndex: Int
    var zelle: String
    var currency: String
    var memberIDs: [String]
    var items: [SettleItem]
    /// >0 对方欠我；<0 我欠对方
    var net: Int

    static func build(from summaries: [LedgerSummary]) -> [Counterparty] {
        var byKey: [String: Counterparty] = [:]
        for summary in summaries {
            guard let me = summary.ledger.myMemberID else { continue }
            for transfer in summary.transfers where transfer.from == me || transfer.to == me {
                let otherID = transfer.from == me ? transfer.to : transfer.from
                guard let other = summary.member(otherID) else { continue }
                let key = other.name.trimmingCharacters(in: .whitespaces).lowercased()
                let id = summary.ledger.currency + "|" + key
                var entry = byKey[id] ?? Counterparty(key: key, name: other.name, colorIndex: other.colorIndex, zelle: "", currency: summary.ledger.currency,
                                                      memberIDs: [], items: [], net: 0)
                if entry.zelle.isEmpty { entry.zelle = other.zelle }
                entry.memberIDs.append(other.id)
                entry.items.append(SettleItem(ledgerID: summary.ledger.id, ledgerName: summary.ledger.name, fromID: transfer.from, toID: transfer.to, cents: transfer.cents))
                entry.net += transfer.to == me ? transfer.cents : -transfer.cents
                byKey[id] = entry
            }
        }
        return byKey.values.sorted { abs($0.net) != abs($1.net) ? abs($0.net) > abs($1.net) : $0.name < $1.name }
    }
}

// MARK: - 结算页（跨账本）

struct SettleView: View {
    @Environment(AppServices.self) private var app
    @Query private var ledgers: [Ledger]
    @Query private var members: [Member]
    @Query private var expenses: [Expense]
    @State private var request: SettleRequest?
    @State private var didRoute = false

    var body: some View {
        let parties = Counterparty.build(from: LedgerSummary.build(ledgers: ledgers, members: members, expenses: expenses))
        let receivable = parties.filter { $0.net > 0 }
        let payable = parties.filter { $0.net < 0 }
        let cancelling = parties.filter { $0.net == 0 }
        NavigationStack {
            Group {
                if parties.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "checkmark.seal").font(.system(size: 52, weight: .light)).foregroundStyle(Theme.positive)
                        Text("没有要结的账").font(.title2.weight(.semibold))
                        Text("所有账本里，你和别人都两清了。").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.paper.ignoresSafeArea())
                } else {
                    List {
                        if app.profile.zelleHandle.isEmpty, app.profile.zelleQRPayload.isEmpty, !receivable.isEmpty {
                            Section {
                                Label("去「我的」里填上 Zelle 收款账号，催款时对方可以直接扫码转给你。", systemImage: "qrcode")
                                    .font(.footnote).foregroundStyle(.secondary).cardRow()
                            }
                        }
                        section("要收的钱", receivable, footer: "同一个人在多个账本里的往来已经合并成一个数。")
                        section("要付的钱", payable, footer: nil)
                        section("可以互相抵消", cancelling, footer: "你们在不同账本里互相欠的钱正好相等，标记一下就两清，不用转账。")
                    }
                    .listStyle(.insetGrouped)
                    .paperBackground()
                }
            }
            .navigationTitle("结算")
        }
        .sheet(item: $request) { SettleSheet(request: $0) }
        .onAppear {
            guard !didRoute, DebugOptions.route == "settleSheet", let first = parties.first else { return }
            didRoute = true
            request = SettleRequest(counterparty: first)
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ parties: [Counterparty], footer: String?) -> some View {
        if !parties.isEmpty {
            Section {
                ForEach(parties) { party in
                    Button { request = SettleRequest(counterparty: party) } label: { CounterpartyRow(party: party) }
                        .buttonStyle(.plain)
                        .cardRow()
                }
            } header: {
                HStack {
                    Text(title)
                    Spacer()
                    let total = parties.reduce(0) { $0 + abs($1.net) }
                    if total > 0, Set(parties.map(\.currency)).count == 1 {
                        Text(Money.format(total, currency: parties[0].currency)).monospacedDigit()
                    }
                }
            } footer: {
                if let footer { Text(footer) }
            }
        }
    }
}

private struct CounterpartyRow: View {
    let party: Counterparty

    var body: some View {
        HStack(spacing: 12) {
            Avatar(name: party.name, colorIndex: party.colorIndex)
            VStack(alignment: .leading, spacing: 2) {
                Text(party.name).font(.body.weight(.medium))
                Text(Array(Set(party.items.map(\.ledgerName))).sorted().joined(separator: "、")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if party.net == 0 {
                Text("可抵消").font(.subheadline).foregroundStyle(.secondary)
            } else {
                Text(Money.format(abs(party.net), currency: party.currency))
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .foregroundStyle(party.net > 0 ? Theme.positive : Theme.negative)
            }
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}

// MARK: - 结清弹层（Zelle）

struct SettleSheet: View {
    let request: SettleRequest

    @Environment(AppServices.self) private var app
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var amountCents: Int
    @State private var payeeZelle: String
    @State private var copied: String?

    init(request: SettleRequest) {
        self.request = request
        _amountCents = State(initialValue: request.netCents)
        _payeeZelle = State(initialValue: request.payeeZelle)
    }

    private var amountText: String { Money.format(amountCents, currency: request.currency) }
    /// 只有单笔时才允许改金额（先转一部分）
    private var canEditAmount: Bool { request.items.count == 1 && request.netCents > 0 }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    header
                    switch request.perspective {
                    case .iPay: payCard
                    case .iReceive: if request.netCents > 0 { receiveCard }
                    case .others: payCard
                    }
                    if request.items.count > 1 { breakdown }
                    Button(action: markSettled) { Text(confirmLabel) }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(request.netCents > 0 && (amountCents <= 0 || amountCents > request.netCents))
                    Text("标记后会在账本里记一笔转账，所有成员都能看到。").font(.footnote).foregroundStyle(.secondary)
                }
                .padding(20)
            }
            .background(Theme.paper.ignoresSafeArea())
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("结清")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
        .presentationDetents([.large])
    }

    private var header: some View {
        VStack(spacing: 8) {
            Avatar(name: request.counterpartName, colorIndex: request.counterpartColor, size: 56)
            Text(headline).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if request.netCents == 0 {
                Text("互相抵消，不用转账").font(.title2.weight(.semibold))
            } else if canEditAmount {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(request.currency).font(.title3.weight(.medium)).foregroundStyle(.secondary)
                    CentsField(placeholder: "0.00", cents: $amountCents)
                        .font(.system(size: 44, weight: .semibold, design: .rounded))
                        .fixedSize()
                }
                if amountCents != request.netCents {
                    Text("全部是 \(Money.format(request.netCents, currency: request.currency))，这次只结一部分").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text(amountText).font(.system(size: 44, weight: .semibold, design: .rounded).monospacedDigit())
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private var headline: String {
        switch request.perspective {
        case .iPay: "你需要转给 \(request.counterpartName)"
        case .iReceive: "\(request.counterpartName) 需要转给你"
        case .others(let from, let to): "\(from) 需要转给 \(to)"
        }
    }

    private var confirmLabel: String {
        if request.netCents == 0 { return "标记为已抵消" }
        switch request.perspective {
        case .iPay: return "我已经转了，标记结清"
        case .iReceive: return "我已经收到，标记结清"
        case .others: return "他们已经转了，标记结清"
        }
    }

    /// 付款方视角：对方的 Zelle 账号 + 复制
    private var payCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("用 Zelle 转账").font(.headline)
            HStack {
                TextField("\(request.counterpartName) 的 Zelle 邮箱或手机号", text: $payeeZelle)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit(savePayeeZelle)
                if !payeeZelle.isEmpty {
                    copyButton("账号", payeeZelle)
                }
            }
            .padding(12)
            .background(Theme.paper, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            HStack {
                Text(amountText).monospacedDigit()
                Spacer()
                copyButton("金额", Money.plain(amountCents))
            }
            .padding(12)
            .background(Theme.paper, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            Text("Zelle 在各家银行的 App 里：复制账号 → 打开银行 App 的 Zelle → 粘贴收款人和金额。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    /// 收款方视角：我的收款码 + 催款消息
    private var receiveCard: some View {
        VStack(spacing: 14) {
            if let content = app.profile.zelleQRContent, let image = Zelle.qrImage(content) {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 190, height: 190)
                    .padding(10)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityLabel("我的 Zelle 收款码")
                Text("让 \(request.counterpartName) 用银行 App 的 Zelle 扫这个码").font(.footnote).foregroundStyle(.secondary)
                if !app.profile.zelleHandle.isEmpty {
                    HStack {
                        Text(app.profile.zelleHandle).font(.subheadline)
                        copyButton("账号", app.profile.zelleHandle)
                    }
                }
            } else {
                Label("还没有设置 Zelle 收款账号。到「我的」里填上，这里就会显示你的收款码。", systemImage: "qrcode")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ShareLink(item: Zelle.reminder(to: request.counterpartName, amount: amountText,
                                           ledgerNames: Array(Set(request.items.map(\.ledgerName))).sorted(),
                                           handle: app.profile.zelleHandle, link: webLink)) {
                Label("发消息提醒 \(request.counterpartName)", systemImage: "message")
            }
            .buttonStyle(SecondaryButtonStyle())
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var breakdown: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("包含这些账本").font(.headline)
            ForEach(request.items) { item in
                HStack {
                    Text(item.ledgerName)
                    Spacer()
                    Text((countsTowardNet(item) ? "+" : "−") + Money.format(item.cents, currency: request.currency))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    /// 这一笔的方向和净额方向一致记 +，相反（被抵消掉的）记 −。
    /// 不同账本里的成员 ID 不同，方向靠“这一笔里我是不是付款方”判断。
    private func countsTowardNet(_ item: SettleItem) -> Bool {
        let iAmPayer = context.ledger(item.ledgerID)?.myMemberID == item.fromID
        return iAmPayer == (request.perspective == .iPay)
    }

    private var webLink: String? {
        guard let first = request.items.first, let code = context.ledger(first.ledgerID)?.inviteCode else { return nil }
        return "https://split.lishuyu.app/j/\(code)"
    }

    private func copyButton(_ what: String, _ value: String) -> some View {
        Button(copied == what ? "已复制" : "复制\(what)", systemImage: copied == what ? "checkmark" : "doc.on.doc") {
            UIPasteboard.general.string = value
            copied = what
        }
        .font(.subheadline.weight(.medium))
        .labelStyle(.titleAndIcon)
        .buttonStyle(.borderless)
    }

    private func savePayeeZelle() {
        let value = payeeZelle.trimmingCharacters(in: .whitespaces)
        guard value != request.payeeZelle, let id = request.payeeMemberID, let member = context.member(id) else { return }
        member.zelle = value
        context.touch(member)
        context.saveLogged("payeeZelle")
        app.sync.syncSoon(member.ledgerID)
    }

    private func markSettled() {
        savePayeeZelle()
        for item in request.items {
            let cents = canEditAmount ? amountCents : item.cents
            guard cents > 0 else { continue }
            context.recordTransfer(ledgerID: item.ledgerID, from: item.fromID, to: item.toID, cents: cents)
            app.sync.syncSoon(item.ledgerID)
        }
        Log.data.info("settled \(request.items.count) item(s), net \(request.netCents)")
        dismiss()
    }
}

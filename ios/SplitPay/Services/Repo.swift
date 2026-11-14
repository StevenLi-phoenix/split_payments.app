import Foundation
import SwiftData

/// 所有本地写操作都走这里：负责盖时间戳、打 dirty 标记（等待同步）。
extension ModelContext {
    func ledger(_ id: String) -> Ledger? {
        (try? fetch(FetchDescriptor<Ledger>(predicate: #Predicate { $0.id == id })))?.first
    }

    func member(_ id: String) -> Member? {
        (try? fetch(FetchDescriptor<Member>(predicate: #Predicate { $0.id == id })))?.first
    }

    func expense(_ id: String) -> Expense? {
        (try? fetch(FetchDescriptor<Expense>(predicate: #Predicate { $0.id == id })))?.first
    }

    func members(in ledgerID: String, includeRemoved: Bool = false) -> [Member] {
        let all = (try? fetch(FetchDescriptor<Member>(predicate: #Predicate { $0.ledgerID == ledgerID }, sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        return includeRemoved ? all : all.filter { !$0.isRemoved }
    }

    func expenses(in ledgerID: String, includeRemoved: Bool = false) -> [Expense] {
        let all = (try? fetch(FetchDescriptor<Expense>(predicate: #Predicate { $0.ledgerID == ledgerID }, sortBy: [SortDescriptor(\.date, order: .reverse)]))) ?? []
        return includeRemoved ? all : all.filter { !$0.isRemoved }
    }

    /// 时间戳只增不减：即使本机时钟偏慢，新的修改也一定比已同步的版本新。
    private func bump(_ previous: Int) -> Int { max(Clock.nowMs(), previous + 1) }

    func touch(_ ledger: Ledger) {
        ledger.updatedAt = bump(ledger.updatedAt)
        ledger.dirty = true
    }

    func touch(_ member: Member) {
        member.updatedAt = bump(member.updatedAt)
        member.dirty = true
    }

    func touch(_ expense: Expense) {
        expense.updatedAt = bump(expense.updatedAt)
        expense.dirty = true
    }

    func saveLogged(_ what: String) {
        do {
            try save()
        } catch {
            Log.data.error("save failed (\(what, privacy: .public)): \(error.localizedDescription, privacy: .public)")
        }
    }

    @discardableResult
    func createLedger(name: String, kind: LedgerKind, currency: String, memberNames: [String], myName: String, myZelle: String) -> Ledger {
        let count = (try? fetchCount(FetchDescriptor<Ledger>())) ?? 0
        let ledger = Ledger(name: name, kind: kind, currency: currency, colorIndex: count)
        insert(ledger)
        let me = Member(ledgerID: ledger.id, name: myName, zelle: myZelle, colorIndex: 0)
        insert(me)
        ledger.myMemberID = me.id
        for (index, raw) in memberNames.enumerated() {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let member = Member(ledgerID: ledger.id, name: trimmed, colorIndex: index + 1)
            // createdAt 决定显示顺序，错开 1ms 保证稳定
            member.createdAt = me.createdAt.addingTimeInterval(Double(index + 1) / 1000)
            insert(member)
        }
        saveLogged("createLedger")
        Log.data.info("ledger created kind=\(kind.rawValue, privacy: .public) members=\(memberNames.count + 1)")
        return ledger
    }

    @discardableResult
    func addMember(to ledger: Ledger, name: String, zelle: String = "") -> Member {
        let existing = members(in: ledger.id, includeRemoved: true)
        let member = Member(ledgerID: ledger.id, name: name, zelle: zelle, colorIndex: existing.count)
        insert(member)
        saveLogged("addMember")
        return member
    }

    /// 删除一笔账：打墓碑，等同步把删除带给其他人。
    func remove(_ expense: Expense) {
        expense.isRemoved = true
        touch(expense)
        saveLogged("removeExpense")
    }

    func remove(_ member: Member) {
        member.isRemoved = true
        touch(member)
        saveLogged("removeMember")
    }

    /// 结清：记一笔 from → to 的转账。
    @discardableResult
    func recordTransfer(ledgerID: String, from: String, to: String, cents: Int, note: String = "") -> Expense {
        let transfer = Expense(ledgerID: ledgerID, kind: .transfer, title: "转账", amountCents: cents, payerID: from, category: "other", note: note,
                               splitMode: .exact, shares: [Share(memberID: to, cents: cents)])
        insert(transfer)
        saveLogged("recordTransfer")
        Log.data.info("transfer recorded cents=\(cents)")
        return transfer
    }

    /// 从本机彻底删掉一个账本的所有数据。
    func purgeLedger(_ ledger: Ledger) {
        let id = ledger.id
        for expense in expenses(in: id, includeRemoved: true) {
            ImageStore.delete(expense.receiptFileList)
            delete(expense)
        }
        for member in members(in: id, includeRemoved: true) { delete(member) }
        delete(ledger)
        saveLogged("purgeLedger")
    }
}

// MARK: - 账本汇总（列表页和结算页共用）

struct LedgerSummary {
    let ledger: Ledger
    let members: [Member]
    let expenses: [Expense]
    let totals: [String: MemberTotals]
    let transfers: [Transfer]

    init(ledger: Ledger, members: [Member], expenses: [Expense]) {
        self.ledger = ledger
        self.members = members
        self.expenses = expenses
        let ids = members.map(\.id)
        totals = SplitEngine.totals(memberIDs: ids, entries: expenses.map(\.entry))
        transfers = SplitEngine.simplify(totals.mapValues(\.net))
    }

    var myNet: Int { ledger.myMemberID.flatMap { totals[$0]?.net } ?? 0 }
    var spentCents: Int { expenses.filter { $0.kind == .expense }.reduce(0) { $0 + $1.amountCents } }
    var expenseCount: Int { expenses.filter { $0.kind == .expense }.count }

    func member(_ id: String) -> Member? { members.first { $0.id == id } }
    func name(_ id: String) -> String { member(id)?.name ?? "已移除" }

    /// 把全部数据按账本分组，一次遍历算出每个账本的汇总。
    static func build(ledgers: [Ledger], members: [Member], expenses: [Expense]) -> [LedgerSummary] {
        let membersByLedger = Dictionary(grouping: members.filter { !$0.isRemoved }, by: \.ledgerID)
        let expensesByLedger = Dictionary(grouping: expenses.filter { !$0.isRemoved }, by: \.ledgerID)
        return ledgers.map { ledger in
            LedgerSummary(ledger: ledger,
                          members: (membersByLedger[ledger.id] ?? []).sorted { $0.createdAt < $1.createdAt },
                          expenses: expensesByLedger[ledger.id] ?? [])
        }
    }
}

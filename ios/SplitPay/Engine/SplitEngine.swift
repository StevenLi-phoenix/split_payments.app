import Foundation

/// 一笔账的纯数值形式（与存储、界面无关）
struct LedgerEntry: Hashable {
    var kind: ExpenseKind
    var amountCents: Int
    var payerID: String
    var shares: [Share]
}

struct MemberTotals: Hashable {
    var paid = 0 // 垫付了多少
    var owed = 0 // 应摊多少
    var net = 0 // >0 别人欠 TA；<0 TA 欠别人
}

struct Transfer: Hashable, Identifiable {
    var from: String
    var to: String
    var cents: Int
    var id: String { "\(from)>\(to)" }
}

/// 分账与结算的全部算法。金额都是整数分，任何拆分都保证“各份之和 == 总额”。
/// 服务端网页版账单用同一套公式（backend/src/balance.ts）。
enum SplitEngine {
    /// 均分：余下的零头分给排在前面的人，每人最多多 1 分。
    static func equalShares(amount: Int, participants: [String]) -> [Share] {
        guard !participants.isEmpty else { return [] }
        let parts = splitEvenly(amount, count: participants.count)
        return zip(participants, parts).map { Share(memberID: $0, cents: $1) }
    }

    /// 把 total 拆成 count 份，差额不超过 1 分；支持负数（折扣行）。
    static func splitEvenly(_ total: Int, count: Int) -> [Int] {
        guard count > 0 else { return [] }
        let base = total / count // 向零取整
        var remainder = total - base * count
        let step = remainder >= 0 ? 1 : -1
        var out = Array(repeating: base, count: count)
        var index = 0
        while remainder != 0 {
            out[index] += step
            remainder -= step
            index += 1
        }
        return out
    }

    /// 按权重分摊 total（最大余数法），权重全为 0 时均分。
    static func prorate(_ total: Int, weights: [Int]) -> [Int] {
        guard !weights.isEmpty else { return [] }
        let positive = weights.map { max(0, $0) }
        let weightSum = positive.reduce(0, +)
        guard weightSum > 0 else { return splitEvenly(total, count: weights.count) }
        let sign = total < 0 ? -1 : 1
        let magnitude = abs(total)
        var out = positive.map { magnitude * $0 / weightSum }
        let remainders = positive.enumerated().map { (index: $0.offset, rem: (magnitude * $0.element) % weightSum) }
        var left = magnitude - out.reduce(0, +)
        for entry in remainders.sorted(by: { $0.rem != $1.rem ? $0.rem > $1.rem : $0.index < $1.index }) where left > 0 {
            out[entry.index] += 1
            left -= 1
        }
        return out.map { $0 * sign }
    }

    /// 按小票项目分：每行在它的分摊人之间均分；总额与各行之和的差（税、小费、折扣）按各人小计的比例分摊。
    static func itemizedShares(amount: Int, items: [LineItem], participants: [String]) -> [Share] {
        guard !participants.isEmpty else { return [] }
        var subtotal = Dictionary(uniqueKeysWithValues: participants.map { ($0, 0) })
        for item in items {
            let assigned = item.assignees.filter { subtotal[$0] != nil }
            let people = assigned.isEmpty ? participants : participants.filter { assigned.contains($0) }
            for (person, part) in zip(people, splitEvenly(item.cents, count: people.count)) {
                subtotal[person, default: 0] += part
            }
        }
        let itemsSum = items.reduce(0) { $0 + $1.cents }
        let extras = prorate(amount - itemsSum, weights: participants.map { subtotal[$0] ?? 0 })
        return zip(participants, extras).map { person, extra in
            Share(memberID: person, cents: (subtotal[person] ?? 0) + extra)
        }
    }

    /// 付款人 +金额，每个分摊人 −自己那份。转账（结清）用同一个公式，只是不计入“垫付/应摊”。
    static func totals(memberIDs: [String], entries: [LedgerEntry]) -> [String: MemberTotals] {
        var out = Dictionary(uniqueKeysWithValues: memberIDs.map { ($0, MemberTotals()) })
        for entry in entries where entry.amountCents > 0 && !entry.payerID.isEmpty {
            let isTransfer = entry.kind == .transfer
            out[entry.payerID, default: MemberTotals()].net += entry.amountCents
            if !isTransfer { out[entry.payerID, default: MemberTotals()].paid += entry.amountCents }
            for share in entry.shares {
                out[share.memberID, default: MemberTotals()].net -= share.cents
                if !isTransfer { out[share.memberID, default: MemberTotals()].owed += share.cents }
            }
        }
        return out
    }

    /// 最少转账方案（贪心）：每次让欠得最多的人付给被欠得最多的人，最多 n-1 笔。
    static func simplify(_ nets: [String: Int]) -> [Transfer] {
        var creditors = nets.filter { $0.value > 0 }.map { (id: $0.key, cents: $0.value) }
        var debtors = nets.filter { $0.value < 0 }.map { (id: $0.key, cents: -$0.value) }
        let order: ((id: String, cents: Int), (id: String, cents: Int)) -> Bool = { $0.cents != $1.cents ? $0.cents > $1.cents : $0.id < $1.id }
        creditors.sort(by: order)
        debtors.sort(by: order)
        var out: [Transfer] = []
        var i = 0
        var j = 0
        while i < creditors.count, j < debtors.count {
            let cents = min(creditors[i].cents, debtors[j].cents)
            if cents > 0 { out.append(Transfer(from: debtors[j].id, to: creditors[i].id, cents: cents)) }
            creditors[i].cents -= cents
            debtors[j].cents -= cents
            if creditors[i].cents == 0 { i += 1 }
            if debtors[j].cents == 0 { j += 1 }
        }
        return out
    }

    static func transfers(memberIDs: [String], entries: [LedgerEntry]) -> [Transfer] {
        simplify(totals(memberIDs: memberIDs, entries: entries).mapValues(\.net))
    }
}

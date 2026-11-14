import Foundation
import SwiftData

/// 启动参数（只用于截图和自测）：
///   -uiDemo 1            用内存数据库 + 演示数据，不碰真实数据、不联网同步
///   -uiRoute <name>      启动后直接打开某个界面（ledger / personal / editor / invite / settle / settleTab / settings / paywall / zelle / scan）
///   -debugScanImage <p>  扫描流程直接用这张图片（模拟器没有相机）
enum DebugOptions {
    #if DEBUG
    private static let arguments = ProcessInfo.processInfo.arguments
    #else
    private static let arguments: [String] = [] // 发布版忽略所有调试参数
    #endif

    private static func value(_ flag: String) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    static let demo = arguments.contains("-uiDemo")
    static let route = value("-uiRoute")
    static let scanImagePath = value("-debugScanImage")
}

@MainActor
enum DemoData {
    static func seed(into context: ModelContext, profile: Profile) {
        profile.name = "Sam"
        profile.zelleHandle = "sam@example.com"
        profile.onboarded = true

        let trip = context.createLedger(name: "纽约周末", kind: .group, currency: "USD", memberNames: ["Mia", "阿哲", "小周"],
                                        myName: profile.displayName, myZelle: profile.zelleHandle)
        trip.isShared = true
        trip.inviteCode = "K7WQ2MHD"
        let members = context.members(in: trip.id)
        let (me, mia, zhe, zhou) = (members[0].id, members[1].id, members[2].id, members[3].id)
        mia_zelle(context, mia)
        let all = [me, mia, zhe, zhou]
        let day: TimeInterval = 86400

        func add(_ title: String, _ cents: Int, payer: String, daysAgo: Double, category: String, among: [String]? = nil) {
            let people = among ?? all
            context.insert(Expense(ledgerID: trip.id, title: title, amountCents: cents, payerID: payer, date: Date().addingTimeInterval(-daysAgo * day),
                                   category: category, shares: SplitEngine.equalShares(amount: cents, participants: people)))
        }
        add("Airbnb 两晚", 48600, payer: me, daysAgo: 2.4, category: "lodging")
        add("Joe's Pizza", 6240, payer: mia, daysAgo: 2.1, category: "food")
        add("Uber 去机场", 5830, payer: zhe, daysAgo: 0.2, category: "transport", among: [me, zhe, zhou])
        add("MoMA 门票", 12000, payer: zhou, daysAgo: 1.3, category: "entertainment")

        let items = [
            LineItem(name: "ORG BANANAS", cents: 129),
            LineItem(name: "MANDARIN CHICKEN", cents: 549, assignees: [me, zhe]),
            LineItem(name: "GREEK YOGURT", quantity: 2, cents: 798, assignees: [mia]),
            LineItem(name: "SOURDOUGH BREAD", cents: 399),
            LineItem(name: "DARK CHOC PB CUPS", cents: 449, assignees: [zhou, mia]),
            LineItem(name: "SPARKLING WATER 12PK", cents: 699),
            LineItem(name: "FROZEN DUMPLINGS", cents: 379, assignees: [me]),
            LineItem(name: "AVOCADOS BAG", cents: 499),
        ]
        context.insert(Expense(ledgerID: trip.id, title: "Trader Joe's", amountCents: 4003, payerID: me, date: Date().addingTimeInterval(-1.1 * day),
                               category: "groceries", splitMode: .itemized,
                               shares: SplitEngine.itemizedShares(amount: 4003, items: items, participants: all), items: items, taxCents: 102))
        context.recordTransfer(ledgerID: trip.id, from: mia, to: me, cents: 5000)

        let loan = context.createLedger(name: "Kevin", kind: .personal, currency: "USD", memberNames: ["Kevin"],
                                        myName: profile.displayName, myZelle: profile.zelleHandle)
        let pair = context.members(in: loan.id)
        let (meInLoan, kevin) = (pair[0].id, pair[1].id)
        context.insert(Expense(ledgerID: loan.id, title: "借给 Kevin 交房租", amountCents: 30000, payerID: meInLoan, date: Date().addingTimeInterval(-9 * day),
                               shares: [Share(memberID: kevin, cents: 30000)]))
        context.insert(Expense(ledgerID: loan.id, title: "Kevin 帮我带的教材", amountCents: 8450, payerID: kevin, date: Date().addingTimeInterval(-4 * day),
                               category: "shopping", shares: [Share(memberID: meInLoan, cents: 8450)]))
        context.insert(Expense(ledgerID: loan.id, title: "火锅", amountCents: 9620, payerID: meInLoan, date: Date().addingTimeInterval(-1.5 * day),
                               category: "food", shares: SplitEngine.equalShares(amount: 9620, participants: [meInLoan, kevin])))

        let roommates = context.createLedger(name: "室友水电", kind: .group, currency: "USD", memberNames: ["Mia", "Jason"],
                                             myName: profile.displayName, myZelle: profile.zelleHandle)
        let mates = context.members(in: roommates.id).map(\.id)
        context.insert(Expense(ledgerID: roommates.id, title: "ConEd 十月电费", amountCents: 13260, payerID: mates[1], date: Date().addingTimeInterval(-6 * day),
                               category: "utilities", shares: SplitEngine.equalShares(amount: 13260, participants: mates)))
        context.insert(Expense(ledgerID: roommates.id, title: "Spectrum 网费", amountCents: 6999, payerID: mates[2], date: Date().addingTimeInterval(-3 * day),
                               category: "utilities", shares: SplitEngine.equalShares(amount: 6999, participants: mates)))
        context.saveLogged("demo")
    }

    private static func mia_zelle(_ context: ModelContext, _ id: String) {
        context.member(id)?.zelle = "mia.chen@example.com"
    }
}

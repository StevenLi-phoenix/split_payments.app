import SwiftData
import XCTest
@testable import SplitPay

/// 两台“设备”对真实后端跑一遍同步。默认跳过；要跑时：
///   TEST_RUNNER_SPLITPAY_LIVE_TESTS=1 xcodebuild … test -only-testing:SplitPayTests/SyncLiveTests
/// 设备名以 e2e- 开头，方便事后从 D1 清掉。
@MainActor
final class SyncLiveTests: XCTestCase {
    private struct Device {
        let container: ModelContainer // 必须持有：容器释放后 context 就不能用了
        let api: API
        let context: ModelContext
        let sync: SyncService
    }

    private func makeDevice(_ tag: String) throws -> Device {
        let container = try ModelContainer(for: Ledger.self, Member.self, Expense.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let api = API(account: "e2e-\(tag)-\(UUID().uuidString)", deviceName: "e2e-ios-\(tag)")
        return Device(container: container, api: api, context: container.mainContext, sync: SyncService(context: container.mainContext, api: api))
    }

    func testTwoDevicesShareEditConflictAndDelete() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SPLITPAY_LIVE_TESTS"] == "1", "live backend test, opt in with SPLITPAY_LIVE_TESTS=1")
        let a = try makeDevice("a")
        let b = try makeDevice("b")
        defer { Task { await a.api.forgetDevice(); await b.api.forgetDevice() } }

        // A 建账本、记一笔、开启共享
        let ledger = a.context.createLedger(name: "集成测试", kind: .group, currency: "USD", memberNames: ["Bo", "Cy"], myName: "Ann", myZelle: "ann@example.com")
        let membersA = a.context.members(in: ledger.id)
        let dinner = Expense(ledgerID: ledger.id, title: "晚饭", amountCents: 3000, payerID: membersA[0].id,
                             shares: SplitEngine.equalShares(amount: 3000, participants: membersA.map(\.id)))
        a.context.insert(dinner)
        a.context.saveLogged("test")
        try await a.sync.share(ledger)
        XCTAssertNil(a.sync.errors[ledger.id])
        let code = try XCTUnwrap(ledger.inviteCode)
        XCTAssertEqual(code.count, 8)
        XCTAssertFalse(ledger.dirty)
        XCTAssertFalse(dinner.dirty, "pushed records are clean after the echo")
        XCTAssertGreaterThanOrEqual(ledger.cursor, 5)

        // B 用邀请码加入，拿到全部数据
        let joined = try await b.sync.join(code: code.lowercased())
        XCTAssertEqual(joined.id, ledger.id)
        XCTAssertEqual(joined.name, "集成测试")
        XCTAssertTrue(joined.isShared)
        let membersB = b.context.members(in: joined.id)
        XCTAssertEqual(membersB.map(\.name), ["Ann", "Bo", "Cy"])
        XCTAssertEqual(membersB.first?.zelle, "ann@example.com")
        let dinnerB = try XCTUnwrap(b.context.expense(dinner.id))
        XCTAssertEqual(dinnerB.amountCents, 3000)
        XCTAssertEqual(dinnerB.shares.map(\.cents), [1000, 1000, 1000])
        XCTAssertFalse(dinnerB.dirty)

        // B 记一笔按项目分的账，A 拉到
        let items = [LineItem(name: "奶茶", cents: 600, assignees: [membersB[1].id]), LineItem(name: "披萨", cents: 2400)]
        let lunch = Expense(ledgerID: joined.id, title: "午饭", amountCents: 3300, payerID: membersB[1].id, splitMode: .itemized,
                            shares: SplitEngine.itemizedShares(amount: 3300, items: items, participants: membersB.map(\.id)), items: items, taxCents: 300)
        b.context.insert(lunch)
        b.context.saveLogged("test")
        await b.sync.sync(joined.id)
        XCTAssertNil(b.sync.errors[joined.id])
        await a.sync.sync(ledger.id)
        let lunchA = try XCTUnwrap(a.context.expense(lunch.id))
        XCTAssertEqual(lunchA.title, "午饭")
        XCTAssertEqual(lunchA.splitMode, .itemized)
        XCTAssertEqual(lunchA.items.map(\.name), ["奶茶", "披萨"])
        XCTAssertEqual(lunchA.items.first?.assignees, [membersB[1].id])
        XCTAssertEqual(lunchA.shares.reduce(0) { $0 + $1.cents }, 3300)
        XCTAssertEqual(lunchA.taxCents, 300)

        // 两边余额算出来一样
        let summaryA = LedgerSummary(ledger: ledger, members: a.context.members(in: ledger.id), expenses: a.context.expenses(in: ledger.id))
        let summaryB = LedgerSummary(ledger: joined, members: b.context.members(in: joined.id), expenses: b.context.expenses(in: joined.id))
        XCTAssertEqual(summaryA.totals, summaryB.totals)
        XCTAssertEqual(summaryA.transfers, summaryB.transfers)
        XCTAssertFalse(summaryA.transfers.isEmpty)

        // 冲突：两边都改了“晚饭”，后改的（B）赢
        dinner.title = "晚饭（A 改）"
        a.context.touch(dinner)
        a.context.saveLogged("test")
        try await Task.sleep(for: .milliseconds(20))
        dinnerB.title = "晚饭（B 改）"
        dinnerB.amountCents = 3600
        dinnerB.shares = SplitEngine.equalShares(amount: 3600, participants: membersB.map(\.id))
        b.context.touch(dinnerB)
        b.context.saveLogged("test")
        await a.sync.sync(ledger.id)
        await b.sync.sync(joined.id)
        await a.sync.sync(ledger.id)
        XCTAssertEqual(dinner.title, "晚饭（B 改）")
        XCTAssertEqual(dinner.amountCents, 3600)
        XCTAssertEqual(dinnerB.title, "晚饭（B 改）")
        XCTAssertFalse(dinner.dirty)
        XCTAssertFalse(dinnerB.dirty)

        // A 删除午饭、改账本名，B 同步后看到
        a.context.remove(lunchA)
        ledger.name = "集成测试（改名）"
        a.context.touch(ledger)
        a.context.saveLogged("test")
        await a.sync.sync(ledger.id)
        await b.sync.sync(joined.id)
        XCTAssertEqual(b.context.expense(lunch.id)?.isRemoved, true)
        XCTAssertEqual(b.context.expenses(in: joined.id).map(\.id), [dinner.id])
        XCTAssertEqual(joined.name, "集成测试（改名）")

        // B 记一笔结清转账，A 看到后余额归零的方向一致
        let transfer = try XCTUnwrap(LedgerSummary(ledger: joined, members: b.context.members(in: joined.id), expenses: b.context.expenses(in: joined.id)).transfers.first)
        b.context.recordTransfer(ledgerID: joined.id, from: transfer.from, to: transfer.to, cents: transfer.cents)
        await b.sync.sync(joined.id)
        await a.sync.sync(ledger.id)
        let afterA = LedgerSummary(ledger: ledger, members: a.context.members(in: ledger.id), expenses: a.context.expenses(in: ledger.id))
        XCTAssertEqual(afterA.totals[transfer.from]?.net, 0)
        XCTAssertFalse(afterA.transfers.contains { $0.from == transfer.from })

        // B 退出：本机数据清空，A 不受影响
        await b.sync.leaveAndDelete(joined)
        XCTAssertNil(b.context.ledger(ledger.id))
        XCTAssertTrue(b.context.members(in: ledger.id, includeRemoved: true).isEmpty)
        await a.sync.sync(ledger.id)
        XCTAssertNil(a.sync.errors[ledger.id])
        XCTAssertEqual(a.context.expenses(in: ledger.id).count, 2)
    }
}

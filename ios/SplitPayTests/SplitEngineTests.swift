import XCTest
@testable import SplitPay

final class SplitEngineTests: XCTestCase {
    private func sum(_ shares: [Share]) -> Int { shares.reduce(0) { $0 + $1.cents } }
    private func cents(_ shares: [Share], _ id: String) -> Int { shares.first { $0.memberID == id }?.cents ?? 0 }

    // MARK: 均分

    func testEqualSplitDistributesRemainderCents() {
        let shares = SplitEngine.equalShares(amount: 1000, participants: ["a", "b", "c"])
        XCTAssertEqual(shares.map(\.cents), [334, 333, 333])
        XCTAssertEqual(sum(shares), 1000)
    }

    func testEqualSplitAlwaysSumsToAmount() {
        for amount in [1, 2, 99, 100, 101, 4003, 99_999] {
            for count in 1...7 {
                let shares = SplitEngine.equalShares(amount: amount, participants: (0..<count).map { "m\($0)" })
                XCTAssertEqual(sum(shares), amount, "amount \(amount) among \(count)")
                XCTAssertLessThanOrEqual((shares.map(\.cents).max() ?? 0) - (shares.map(\.cents).min() ?? 0), 1)
            }
        }
    }

    func testEqualSplitWithNoParticipantsIsEmpty() {
        XCTAssertTrue(SplitEngine.equalShares(amount: 500, participants: []).isEmpty)
    }

    func testSplitEvenlyHandlesNegativeTotals() {
        XCTAssertEqual(SplitEngine.splitEvenly(-100, count: 3), [-34, -33, -33])
        XCTAssertEqual(SplitEngine.splitEvenly(-100, count: 3).reduce(0, +), -100)
    }

    // MARK: 按比例分摊

    func testProrateUsesLargestRemainder() {
        XCTAssertEqual(SplitEngine.prorate(100, weights: [1, 1, 1]), [34, 33, 33])
        XCTAssertEqual(SplitEngine.prorate(102, weights: [3000, 1000]), [77, 25])
        XCTAssertEqual(SplitEngine.prorate(-50, weights: [1, 3]), [-13, -37])
        XCTAssertEqual(SplitEngine.prorate(10, weights: [0, 0]), [5, 5])
        XCTAssertEqual(SplitEngine.prorate(0, weights: [5, 5]), [0, 0])
    }

    func testProrateAlwaysSumsToTotal() {
        for total in [-777, -1, 0, 1, 102, 9999] {
            for weights in [[1], [1, 2, 3], [129, 549, 798, 399], [0, 7, 0]] {
                XCTAssertEqual(SplitEngine.prorate(total, weights: weights).reduce(0, +), total, "total \(total) weights \(weights)")
            }
        }
    }

    // MARK: 按小票项目分

    func testItemizedSplitsAssignedItemsAndProratesTax() {
        // 小票：A 的 10.00，B 的 30.00，共享的 20.00；税 6.00，总额 66.00
        let items = [
            LineItem(name: "a", cents: 1000, assignees: ["a"]),
            LineItem(name: "b", cents: 3000, assignees: ["b"]),
            LineItem(name: "shared", cents: 2000),
        ]
        let shares = SplitEngine.itemizedShares(amount: 6600, items: items, participants: ["a", "b"])
        // 小计 A 20.00 / B 40.00，税按 1:2 分 → 2.00 / 4.00
        XCTAssertEqual(cents(shares, "a"), 2200)
        XCTAssertEqual(cents(shares, "b"), 4400)
        XCTAssertEqual(sum(shares), 6600)
    }

    func testItemizedTraderJoesReceiptSumsExactly() {
        let all = ["me", "mia", "zhe", "zhou"]
        let items = [
            LineItem(name: "ORG BANANAS", cents: 129),
            LineItem(name: "MANDARIN CHICKEN", cents: 549, assignees: ["me", "zhe"]),
            LineItem(name: "GREEK YOGURT", quantity: 2, cents: 798, assignees: ["mia"]),
            LineItem(name: "SOURDOUGH BREAD", cents: 399),
            LineItem(name: "DARK CHOC PB CUPS", cents: 449, assignees: ["zhou", "mia"]),
            LineItem(name: "SPARKLING WATER 12PK", cents: 699),
            LineItem(name: "FROZEN DUMPLINGS", cents: 379, assignees: ["me"]),
            LineItem(name: "AVOCADOS BAG", cents: 499),
        ]
        let shares = SplitEngine.itemizedShares(amount: 4003, items: items, participants: all)
        XCTAssertEqual(sum(shares), 4003)
        XCTAssertEqual(shares.count, 4)
        XCTAssertTrue(shares.allSatisfy { $0.cents > 0 })
        // mia 独占酸奶，应该比只分公共项目的人多
        XCTAssertGreaterThan(cents(shares, "mia"), cents(shares, "zhe"))
    }

    func testItemizedIgnoresAssigneesWhoAreNotParticipating() {
        let items = [LineItem(name: "x", cents: 900, assignees: ["ghost"])]
        let shares = SplitEngine.itemizedShares(amount: 900, items: items, participants: ["a", "b", "c"])
        XCTAssertEqual(shares.map(\.cents), [300, 300, 300])
    }

    func testItemizedWithDiscountProratesNegativeDifference() {
        let items = [LineItem(name: "a", cents: 3000, assignees: ["a"]), LineItem(name: "b", cents: 1000, assignees: ["b"])]
        let shares = SplitEngine.itemizedShares(amount: 3600, items: items, participants: ["a", "b"])
        XCTAssertEqual(cents(shares, "a"), 2700)
        XCTAssertEqual(cents(shares, "b"), 900)
    }

    func testItemizedWithNoItemsFallsBackToEqual() {
        let shares = SplitEngine.itemizedShares(amount: 1001, items: [], participants: ["a", "b"])
        XCTAssertEqual(shares.map(\.cents), [501, 500])
    }

    // MARK: 余额

    func testTotalsCreditPayerAndDebitSharers() {
        let entries = [
            LedgerEntry(kind: .expense, amountCents: 3000, payerID: "a", shares: SplitEngine.equalShares(amount: 3000, participants: ["a", "b", "c"])),
            LedgerEntry(kind: .expense, amountCents: 900, payerID: "b", shares: SplitEngine.equalShares(amount: 900, participants: ["a", "b"])),
        ]
        let totals = SplitEngine.totals(memberIDs: ["a", "b", "c"], entries: entries)
        XCTAssertEqual(totals["a"], MemberTotals(paid: 3000, owed: 1450, net: 1550))
        XCTAssertEqual(totals["b"], MemberTotals(paid: 900, owed: 1450, net: -550))
        XCTAssertEqual(totals["c"], MemberTotals(paid: 0, owed: 1000, net: -1000))
        XCTAssertEqual(totals.values.reduce(0) { $0 + $1.net }, 0)
    }

    func testTransferSettlesDebtWithoutCountingAsSpending() {
        let entries = [
            LedgerEntry(kind: .expense, amountCents: 2000, payerID: "a", shares: SplitEngine.equalShares(amount: 2000, participants: ["a", "b"])),
            LedgerEntry(kind: .transfer, amountCents: 1000, payerID: "b", shares: [Share(memberID: "a", cents: 1000)]),
        ]
        let totals = SplitEngine.totals(memberIDs: ["a", "b"], entries: entries)
        XCTAssertEqual(totals["a"]?.net, 0)
        XCTAssertEqual(totals["b"]?.net, 0)
        XCTAssertEqual(totals["b"]?.paid, 0)
        XCTAssertTrue(SplitEngine.transfers(memberIDs: ["a", "b"], entries: entries).isEmpty)
    }

    func testLoanIsAnExpenseBorneEntirelyByTheBorrower() {
        let entries = [LedgerEntry(kind: .expense, amountCents: 30000, payerID: "me", shares: [Share(memberID: "kevin", cents: 30000)])]
        let transfers = SplitEngine.transfers(memberIDs: ["me", "kevin"], entries: entries)
        XCTAssertEqual(transfers, [Transfer(from: "kevin", to: "me", cents: 30000)])
    }

    // MARK: 结清方案

    func testSimplifySettlesEveryoneWithFewTransfers() {
        let nets = ["a": 5000, "b": -2000, "c": -2500, "d": -500, "e": 0]
        let transfers = SplitEngine.simplify(nets)
        XCTAssertLessThanOrEqual(transfers.count, 3)
        var after = nets
        for transfer in transfers {
            after[transfer.from, default: 0] += transfer.cents
            after[transfer.to, default: 0] -= transfer.cents
        }
        XCTAssertTrue(after.values.allSatisfy { $0 == 0 })
    }

    func testSimplifyIsDeterministic() {
        let nets = ["a": 100, "b": 100, "c": -100, "d": -100]
        XCTAssertEqual(SplitEngine.simplify(nets), SplitEngine.simplify(nets))
        XCTAssertEqual(SplitEngine.simplify(nets), [Transfer(from: "c", to: "a", cents: 100), Transfer(from: "d", to: "b", cents: 100)])
    }

    func testSimplifyWithNothingOwedIsEmpty() {
        XCTAssertTrue(SplitEngine.simplify(["a": 0, "b": 0]).isEmpty)
        XCTAssertTrue(SplitEngine.simplify([:]).isEmpty)
    }

    // MARK: 金额

    func testMoneyParseAndFormat() {
        XCTAssertEqual(Money.parse("12.34"), 1234)
        XCTAssertEqual(Money.parse("12"), 1200)
        XCTAssertEqual(Money.parse("12.5"), 1250)
        XCTAssertEqual(Money.parse("$1,234.56"), 123456)
        XCTAssertEqual(Money.parse("0.1"), 10)
        XCTAssertEqual(Money.parse("19.999"), 2000)
        XCTAssertNil(Money.parse(""))
        XCTAssertNil(Money.parse("abc"))
        XCTAssertEqual(Money.format(123456, currency: "USD"), "$1,234.56")
        XCTAssertEqual(Money.plain(4003), "40.03")
        XCTAssertEqual(Money.plain(5), "0.05")
    }

    // MARK: Zelle

    func testZellePayloadRoundTrips() {
        let payload = Zelle.payload(name: "Sam Lee", token: "sam@example.com")
        XCTAssertTrue(payload.hasPrefix("https://enroll.zellepay.com/qr-codes?data="))
        let parsed = Zelle.parse(payload)
        XCTAssertEqual(parsed?.name, "Sam Lee")
        XCTAssertEqual(parsed?.token, "sam@example.com")
        XCTAssertNil(Zelle.parse("https://example.com/?data=abc"))
        XCTAssertNil(Zelle.parse("not a url"))
        XCTAssertNotNil(Zelle.qrImage(payload))
    }
}

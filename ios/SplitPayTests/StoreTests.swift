import StoreKit
import StoreKitTest
import XCTest
@testable import SplitPay

/// 用 Products.storekit 在本地走一遍购买流程（不连 App Store）。
@MainActor
final class StoreTests: XCTestCase {
    private var session: SKTestSession!

    override func setUp() async throws {
        // 不调用 resetToDefaultState()：它是异步生效的，紧接着请求商品会拿到空列表
        session = try SKTestSession(configurationFileNamed: "Products")
        session.disableDialogs = true
        session.clearTransactions()
    }

    override func tearDown() async throws {
        session.clearTransactions()
    }

    func testProductsLoadFromConfiguration() async throws {
        let products = try await Product.products(for: Store.productIDs)
        XCTAssertEqual(Set(products.map(\.id)), Set(Store.productIDs))
        XCTAssertTrue(products.allSatisfy { $0.type == .autoRenewable })
    }

    func testStoreLoadsProductsSortedByPrice() async {
        let store = Store(syncsWithServer: false)
        await store.loadProducts()
        XCTAssertEqual(store.loadState, .loaded)
        XCTAssertEqual(store.products.map(\.id), ["app.lishuyu.splitpay.pro.monthly", "app.lishuyu.splitpay.pro.yearly"])
    }

    func testPurchaseGrantsLocalEntitlement() async throws {
        let store = Store(syncsWithServer: false)
        await store.loadProducts()
        XCTAssertFalse(store.hasLocalEntitlement)
        let monthly = try XCTUnwrap(store.products.first)
        let purchased = try await store.purchase(monthly)
        XCTAssertTrue(purchased)
        XCTAssertTrue(store.hasLocalEntitlement)
        XCTAssertNil(store.purchasing)
    }

    func testRefundRemovesEntitlement() async throws {
        let store = Store(syncsWithServer: false)
        await store.loadProducts()
        _ = try await store.purchase(try XCTUnwrap(store.products.first))
        XCTAssertTrue(store.hasLocalEntitlement)
        let transaction = try XCTUnwrap(session.allTransactions().first)
        try session.refundTransaction(identifier: transaction.identifier)
        // 退款通过 Transaction.updates 异步到达，最多等 3 秒
        for _ in 0..<30 where store.hasLocalEntitlement {
            try await Task.sleep(for: .milliseconds(100))
            await store.refreshEntitlement()
        }
        XCTAssertFalse(store.hasLocalEntitlement)
    }
}

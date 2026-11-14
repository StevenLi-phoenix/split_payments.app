import Foundation
import Observation
import StoreKit

/// App 内购买（StoreKit 2）。Pro = 更多的小票识别次数；额度由服务端按验签后的交易发放。
@MainActor
@Observable
final class Store {
    static let productIDs = ["app.lishuyu.splitpay.pro.monthly", "app.lishuyu.splitpay.pro.yearly"]

    enum LoadState: Equatable {
        case idle, loading, loaded
        case failed(String)
    }

    private(set) var products: [Product] = []
    private(set) var loadState: LoadState = .idle
    /// StoreKit 认为当前有有效的 Pro 权益（本机判断，离线也可用）
    private(set) var hasLocalEntitlement = false
    /// 服务端的识别额度（权威）
    var quota: Quota?
    private(set) var purchasing: String?
    private var updates: Task<Void, Never>?
    /// 单元测试和演示模式下不连后端
    private let syncsWithServer: Bool

    init(syncsWithServer: Bool = true) {
        self.syncsWithServer = syncsWithServer
    }

    var isPro: Bool { quota?.isPro ?? hasLocalEntitlement }
    /// 是否展示订阅入口。由服务端决定；还没连上服务端时不展示，免得闪一下付费页。
    var billingEnabled: Bool { quota?.billingEnabled ?? false }

    func start() {
        guard updates == nil else { return }
        updates = Task { [weak self] in
            for await update in Transaction.updates {
                if case .verified(let transaction) = update { await transaction.finish() }
                await self?.refreshEntitlement()
            }
        }
        Task {
            await refreshEntitlement()
            if billingEnabled { await loadProducts() }
        }
    }

    func loadProducts() async {
        loadState = .loading
        do {
            let loaded = try await Product.products(for: Self.productIDs)
            products = loaded.sorted { $0.price < $1.price }
            loadState = .loaded
            Log.store.info("loaded \(loaded.count) products")
        } catch {
            loadState = .failed(error.localizedDescription)
            Log.store.error("load products failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// 返回 true 表示购买成功并已生效。
    func purchase(_ product: Product) async throws -> Bool {
        purchasing = product.id
        defer { purchasing = nil }
        let result = try await product.purchase()
        switch result {
        case .success(let verification):
            guard case .verified(let transaction) = verification else {
                Log.store.error("purchase returned an unverified transaction")
                return false
            }
            await transaction.finish()
            await refreshEntitlement()
            Log.store.info("purchased \(product.id, privacy: .public)")
            return true
        case .userCancelled:
            Log.store.info("purchase cancelled")
            return false
        case .pending:
            Log.store.info("purchase pending approval")
            return false
        @unknown default:
            return false
        }
    }

    func restore() async {
        do {
            try await AppStore.sync()
        } catch {
            Log.store.error("restore failed: \(error.localizedDescription, privacy: .public)")
        }
        await refreshEntitlement()
    }

    /// 读取本机的有效权益，把交易凭证（JWS）交给服务端验签，换回最新额度。
    func refreshEntitlement() async {
        var proofs: [String] = []
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result,
                  Self.productIDs.contains(transaction.productID), transaction.revocationDate == nil else { continue }
            proofs.append(result.jwsRepresentation)
        }
        hasLocalEntitlement = !proofs.isEmpty
        guard syncsWithServer else { return }
        struct Response: Decodable { var quota: Quota }
        do {
            let response = try await API.shared.decode(Response.self, "POST", "v1/entitlement", json: ["transactions": proofs])
            quota = response.quota
            Log.store.info("entitlement synced: plan \(response.quota.plan, privacy: .public), \(response.quota.used)/\(response.quota.limit)")
        } catch {
            Log.store.error("entitlement sync failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func refreshQuota() async {
        guard syncsWithServer else { return }
        struct Response: Decodable { var quota: Quota }
        if let response = try? await API.shared.decode(Response.self, "GET", "v1/me") { quota = response.quota }
    }
}

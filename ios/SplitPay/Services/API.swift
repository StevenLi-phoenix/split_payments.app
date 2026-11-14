import Foundation
import Security

// MARK: - DTO

struct Quota: Codable, Equatable {
    var plan: String
    var used: Int
    var limit: Int
    var resetsAt: Int
    var proExpiresAt: Int?
    /// 服务端的计费开关；false = 测试期全免费，不展示订阅入口
    var billingEnabled: Bool?

    var remaining: Int { max(0, limit - used) }
    var isPro: Bool { plan == "pro" || plan == "owner" }
}

struct ParsedReceipt: Codable {
    struct Item: Codable {
        var name: String
        var quantity: Double
        var totalCents: Int
    }

    var merchant: String
    var date: String?
    var currency: String
    var items: [Item]
    var itemsSumCents: Int
    var subtotalCents: Int?
    var taxCents: Int
    var tipCents: Int
    var discountCents: Int
    var totalCents: Int
    var category: String
}

struct APIError: LocalizedError {
    let status: Int
    let code: String
    let message: String
    var quota: Quota?

    var errorDescription: String? {
        switch code {
        case "quota_exceeded": "本月的小票识别次数用完了"
        case "not_a_receipt": "没能从照片里读出小票，换个角度或光线再拍一次"
        case "llm_failed", "llm_not_configured": "识别服务暂时不可用，请稍后再试"
        case "code_not_found", "invalid_code": "邀请码不对，请向同学确认"
        case "ledger_not_found": "这个账本在服务器上不存在，或你还没有加入"
        case "too_many_devices": "这个网络今天注册的设备太多了，请明天再试"
        case "image_too_large", "body_too_large": "照片太大了，请重新拍一张"
        case "network": "网络连接失败，请检查网络后重试"
        default: "请求失败（\(code)）"
        }
    }
}

// MARK: - 钥匙串（设备 token 只放这里）

enum Keychain {
    private static let service = "app.lishuyu.splitpay"

    static func get(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
            kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ value: String?, for account: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard let value else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(add as CFDictionary, nil)
        if status != errSecSuccess { Log.api.error("keychain write failed: \(status)") }
    }
}

// MARK: - 客户端

/// 后端 HTTP 客户端。设备第一次用到网络时匿名注册，token 存钥匙串。
actor API {
    static let shared = API()

    let baseURL: URL
    private var token: String?
    private var registering: Task<String, Error>?
    private let session: URLSession
    private let tokenAccount: String
    private let deviceName: String

    /// account / deviceName 只有集成测试会改：用来在同一台机器上模拟多台设备。
    init(account: String = "device-token", deviceName: String = "ios") {
        self.deviceName = deviceName
        let configured = Bundle.main.object(forInfoDictionaryKey: "SplitPayAPIBaseURL") as? String
        baseURL = URL(string: configured ?? "https://split.lishuyu.app")!
        tokenAccount = account + "@" + (baseURL.host ?? "default")
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 90
        session = URLSession(configuration: config)
        token = Keychain.get(tokenAccount)
    }

    var deviceID: String? { token?.split(separator: ".").first.map(String.init) }

    /// 忘掉本机的设备凭据（测试收尾用）。
    func forgetDevice() {
        token = nil
        Keychain.set(nil, for: tokenAccount)
    }

    private func ensureToken() async throws -> String {
        if let token { return token }
        if let registering { return try await registering.value }
        let task = Task { () throws -> String in
            var request = URLRequest(url: baseURL.appendingPathComponent("v1/devices"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "content-type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["name": deviceName])
            let (data, response) = try await perform(request)
            guard response.statusCode == 201,
                  let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let token = object["token"] as? String else {
                throw Self.error(from: data, status: response.statusCode)
            }
            Log.api.info("device registered")
            return token
        }
        registering = task
        defer { registering = nil }
        let fresh = try await task.value
        token = fresh
        Keychain.set(fresh, for: tokenAccount)
        return fresh
    }

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw APIError(status: 0, code: "network", message: "no response") }
            return (data, http)
        } catch let error as APIError {
            throw error
        } catch {
            Log.api.error("network error \(request.url?.path ?? "", privacy: .public): \(error.localizedDescription, privacy: .public)")
            throw APIError(status: 0, code: "network", message: error.localizedDescription)
        }
    }

    private static func error(from data: Data, status: Int) -> APIError {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let info = object?["error"] as? [String: Any]
        var quota: Quota?
        if let raw = info?["quota"], let quotaData = try? JSONSerialization.data(withJSONObject: raw) {
            quota = try? API.decoder.decode(Quota.self, from: quotaData)
        }
        return APIError(status: status, code: info?["code"] as? String ?? "http_\(status)", message: info?["message"] as? String ?? "", quota: quota)
    }

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    /// 发请求并返回原始响应体。401 说明 token 失效（比如服务端数据被清），重新注册后重试一次。
    func send(_ method: String, _ path: String, json: Any? = nil, timeout: TimeInterval = 30) async throws -> Data {
        let body = try json.map { try JSONSerialization.data(withJSONObject: $0) }
        for attempt in 0..<2 {
            let token = try await ensureToken()
            var request = URLRequest(url: baseURL.appendingPathComponent(path))
            request.httpMethod = method
            request.timeoutInterval = timeout
            request.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
            if let body {
                request.setValue("application/json", forHTTPHeaderField: "content-type")
                request.httpBody = body
            }
            let started = Date()
            let (data, response) = try await perform(request)
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            Log.api.info("\(method, privacy: .public) \(path, privacy: .public) → \(response.statusCode) in \(ms)ms")
            if response.statusCode == 401, attempt == 0 {
                Log.api.notice("token rejected, registering a new device")
                self.token = nil
                Keychain.set(nil, for: tokenAccount)
                continue
            }
            guard (200..<300).contains(response.statusCode) else { throw Self.error(from: data, status: response.statusCode) }
            return data
        }
        throw APIError(status: 401, code: "unauthorized", message: "")
    }

    func decode<T: Decodable>(_ type: T.Type, _ method: String, _ path: String, json: Any? = nil, timeout: TimeInterval = 30) async throws -> T {
        try Self.decoder.decode(T.self, from: try await send(method, path, json: json, timeout: timeout))
    }
}

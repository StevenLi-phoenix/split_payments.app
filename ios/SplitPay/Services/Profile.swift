import Foundation
import Observation
import SwiftData
import UIKit

/// 这台设备主人的资料，存 UserDefaults。
@MainActor
@Observable
final class Profile {
    private let defaults: UserDefaults

    var name: String { didSet { defaults.set(name, forKey: "profile.name") } }
    /// Zelle 收款账号（邮箱或手机号）
    var zelleHandle: String { didSet { defaults.set(zelleHandle, forKey: "profile.zelleHandle") } }
    /// 从银行 App 导入的官方 Zelle 二维码内容
    var zelleQRPayload: String { didSet { defaults.set(zelleQRPayload, forKey: "profile.zelleQR") } }
    var defaultCurrency: String { didSet { defaults.set(defaultCurrency, forKey: "profile.currency") } }
    var onboarded: Bool { didSet { defaults.set(onboarded, forKey: "profile.onboarded") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        name = defaults.string(forKey: "profile.name") ?? ""
        zelleHandle = defaults.string(forKey: "profile.zelleHandle") ?? ""
        zelleQRPayload = defaults.string(forKey: "profile.zelleQR") ?? ""
        defaultCurrency = defaults.string(forKey: "profile.currency") ?? "USD"
        onboarded = defaults.bool(forKey: "profile.onboarded")
    }

    var displayName: String { name.trimmingCharacters(in: .whitespaces).isEmpty ? "我" : name.trimmingCharacters(in: .whitespaces) }

    /// 展示给付款人扫的二维码内容：优先用导入的官方码，否则按 Zelle 通用格式生成
    var zelleQRContent: String? {
        if !zelleQRPayload.isEmpty { return zelleQRPayload }
        let handle = zelleHandle.trimmingCharacters(in: .whitespaces)
        return handle.isEmpty ? nil : Zelle.payload(name: displayName, token: handle)
    }
}

/// 全局服务的容器，通过 SwiftUI environment 注入。
@MainActor
@Observable
final class AppServices {
    let profile: Profile
    let sync: SyncService
    let store: Store
    let container: ModelContainer
    /// 外部链接（splitpay://join?code=…）带进来的邀请码
    var pendingJoinCode: String?

    init(container: ModelContainer, profile: Profile? = nil) {
        self.container = container
        self.profile = profile ?? Profile()
        self.sync = SyncService(context: container.mainContext)
        // 演示模式只有在指定了测试小票图片时才联网（走真实识别流程）
        self.store = Store(syncsWithServer: !DebugOptions.demo || DebugOptions.scanImagePath != nil)
    }
}

// MARK: - 小票照片（只存本机）

enum ImageStore {
    private static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("receipts", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    static func save(_ image: UIImage) -> String? {
        guard let data = image.jpegData(compressionQuality: 0.7) else { return nil }
        let name = newID() + ".jpg"
        do {
            try data.write(to: directory.appendingPathComponent(name), options: .atomic)
            return name
        } catch {
            Log.data.error("save receipt image failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    static func load(_ name: String) -> UIImage? {
        UIImage(contentsOfFile: directory.appendingPathComponent(name).path)
    }

    static func delete(_ names: [String]) {
        for name in names { try? FileManager.default.removeItem(at: directory.appendingPathComponent(name)) }
    }
}

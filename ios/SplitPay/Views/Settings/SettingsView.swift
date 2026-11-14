import PhotosUI
import StoreKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppServices.self) private var app
    @State private var showPaywall = DebugOptions.route == "paywall"
    @State private var path: [String] = DebugOptions.route == "zelle" ? ["zelle"] : []

    var body: some View {
        @Bindable var profile = app.profile
        NavigationStack(path: $path) {
            Form {
                Section("我") {
                    HStack(spacing: 12) {
                        Avatar(name: profile.displayName, colorIndex: 0, size: 40)
                        TextField("你的名字", text: $profile.name).font(.body.weight(.medium))
                    }
                    NavigationLink(value: "zelle") {
                        HStack {
                            Label("Zelle 收款", systemImage: "qrcode")
                            Spacer()
                            Text(profile.zelleHandle.isEmpty ? (profile.zelleQRPayload.isEmpty ? "未设置" : "已导入收款码") : profile.zelleHandle)
                                .foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Picker(selection: $profile.defaultCurrency) {
                        ForEach(supportedCurrencies, id: \.self) { Text($0).tag($0) }
                    } label: {
                        Label("新账本的默认币种", systemImage: "dollarsign.circle")
                    }
                }

                Section {
                    if app.store.billingEnabled {
                        Button { showPaywall = true } label: { PlanRow(isPro: app.store.isPro, quota: app.store.quota, billingEnabled: true) }
                            .buttonStyle(.plain)
                    } else {
                        PlanRow(isPro: false, quota: app.store.quota, billingEnabled: false)
                    }
                } header: {
                    Text("小票识别")
                } footer: {
                    Text("拍的小票会上传到服务器，由 AI 模型读出金额和明细；照片只保存在你的手机上。")
                }

                Section("关于") {
                    LabeledContent("版本", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-")
                    DeviceRow()
                }
            }
            .paperBackground()
            .navigationTitle("我的")
            .navigationDestination(for: String.self) { _ in ZelleSetupView() }
        }
        .sheet(isPresented: $showPaywall) { PaywallView() }
        .task { await app.store.refreshQuota() }
    }
}

private struct PlanRow: View {
    let isPro: Bool
    let quota: Quota?
    let billingEnabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(billingEnabled ? (isPro ? "拍账 Pro" : "免费版") : "测试期间全部免费").font(.body.weight(.semibold))
                Spacer()
                if billingEnabled {
                    Text(isPro ? "管理" : "升级 Pro").font(.subheadline.weight(.medium)).foregroundStyle(Color.accentColor)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
            if let quota, quota.plan != "owner" {
                ProgressView(value: Double(min(quota.used, quota.limit)), total: Double(max(quota.limit, 1)))
                    .tint(quota.remaining == 0 ? Theme.negative : Color.accentColor)
                Text("本月已识别 \(quota.used) / \(quota.limit) 张，\(Date(timeIntervalSince1970: Double(quota.resetsAt) / 1000).formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN")))) 重置")
                    .font(.caption).foregroundStyle(.secondary)
            } else if quota?.plan == "owner" {
                Text("识别次数不限").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("联网后显示本月的识别次数").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

private struct DeviceRow: View {
    @State private var deviceID: String?

    var body: some View {
        LabeledContent("设备编号") {
            Text(deviceID.map { String($0.prefix(8)) } ?? "未注册").font(.footnote.monospaced()).textSelection(.enabled)
        }
        .task { deviceID = await API.shared.deviceID }
    }
}

// MARK: - Zelle 收款设置

struct ZelleSetupView: View {
    @Environment(AppServices.self) private var app
    @State private var pickerItem: PhotosPickerItem?
    @State private var importMessage: String?
    @State private var importFailed = false

    var body: some View {
        @Bindable var profile = app.profile
        Form {
            Section {
                TextField("邮箱或手机号", text: $profile.zelleHandle)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("Zelle 账号")
            } footer: {
                Text("你在银行登记 Zelle 用的邮箱或手机号。结算时同学可以一键复制。")
            }

            Section {
                if let content = profile.zelleQRContent, let image = Zelle.qrImage(content) {
                    VStack(spacing: 10) {
                        Image(uiImage: image)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 200, height: 200)
                            .padding(10)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        Text(profile.zelleQRPayload.isEmpty ? "根据上面的账号生成" : "已导入银行 App 的官方收款码")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Label(profile.zelleQRPayload.isEmpty ? "导入银行 App 里的 Zelle 收款码" : "重新导入收款码", systemImage: "square.and.arrow.down")
                }
                if !profile.zelleQRPayload.isEmpty {
                    Button("移除导入的收款码", systemImage: "trash", role: .destructive) {
                        profile.zelleQRPayload = ""
                        importMessage = nil
                    }
                }
                if let importMessage {
                    Label(importMessage, systemImage: importFailed ? "exclamationmark.circle" : "checkmark.circle")
                        .font(.footnote)
                        .foregroundStyle(importFailed ? Theme.negative : Theme.positive)
                }
            } header: {
                Text("收款码")
            } footer: {
                Text("最稳妥的做法：在银行 App 的 Zelle 里打开“我的二维码”，截图后在这里导入。没导入时会按 Zelle 的通用格式用你的账号生成一个。")
            }
        }
        .paperBackground()
        .navigationTitle("Zelle 收款")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task {
                defer { pickerItem = nil }
                guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data),
                      let payload = await Zelle.decodeQR(in: image) else {
                    importFailed = true
                    importMessage = "这张图里没有找到二维码。"
                    return
                }
                guard let parsed = Zelle.parse(payload) else {
                    importFailed = true
                    importMessage = "找到了二维码，但它不是 Zelle 收款码。"
                    return
                }
                profile.zelleQRPayload = payload
                if profile.zelleHandle.isEmpty { profile.zelleHandle = parsed.token }
                importFailed = false
                importMessage = "已导入 \(parsed.name.isEmpty ? parsed.token : parsed.name) 的收款码。"
                Log.app.info("zelle QR imported")
            }
        }
    }
}

// MARK: - Pro 订阅

struct PaywallView: View {
    @Environment(AppServices.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var errorText: String?
    @State private var restoring = false

    var body: some View {
        let store = app.store
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: "camera.viewfinder").font(.system(size: 40, weight: .light)).foregroundStyle(Color.accentColor)
                        Text(store.isPro ? "你已经是 Pro" : "拍账 Pro").font(.largeTitle.weight(.bold))
                        Text("小票拍得多的时候用。记账、同步、结算本来就全部免费。").font(.subheadline).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        feature("camera.viewfinder", "每月识别 500 张小票", "免费版每月 10 张")
                        feature("list.bullet.rectangle", "逐项读出小票明细", "按项目分给不同的人，税和小费自动按比例摊")
                        feature("heart", "支持这个 App 继续做下去", "识别用的 AI 模型按次收费")
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

                    if let quota = store.quota { QuotaLine(quota: quota) }
                    products(store)
                    if let errorText {
                        Label(errorText, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(Theme.negative)
                    }
                    HStack {
                        Button(restoring ? "正在恢复…" : "恢复购买") {
                            restoring = true
                            Task {
                                await store.restore()
                                restoring = false
                            }
                        }
                        .disabled(restoring)
                        Spacer()
                        if store.isPro {
                            Button("管理订阅") {
                                if let url = URL(string: "https://apps.apple.com/account/subscriptions") { openURL(url) }
                            }
                        }
                    }
                    .font(.subheadline)
                    Text("订阅通过 Apple 账户付款，到期前 24 小时内自动续订，可以随时在系统设置里取消。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(20)
            }
            .background(Theme.paper.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
        .task { if store.products.isEmpty { await store.loadProducts() } }
    }

    private func feature(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.body.weight(.medium)).foregroundStyle(Color.accentColor).frame(width: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.body.weight(.medium))
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func products(_ store: Store) -> some View {
        switch store.loadState {
        case .idle, .loading:
            HStack {
                Spacer()
                ProgressView()
                Spacer()
            }
            .padding(.vertical, 12)
        case .failed(let message):
            unavailable("连不上 App Store：\(message)")
        case .loaded:
            if store.products.isEmpty {
                unavailable("订阅商品还没有在 App Store 上架，暂时无法购买。")
            } else {
                VStack(spacing: 10) {
                    ForEach(store.products, id: \.id) { product in
                        Button {
                            errorText = nil
                            Task {
                                do {
                                    if try await store.purchase(product) { dismiss() }
                                } catch {
                                    errorText = "购买没有完成：\(error.localizedDescription)"
                                }
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(product.displayName).font(.headline)
                                    Text(period(product)).font(.caption).opacity(0.8)
                                }
                                Spacer()
                                if store.purchasing == product.id { ProgressView().tint(Theme.paper) } else { Text(product.displayPrice).font(.headline.monospacedDigit()) }
                            }
                            .padding(.horizontal, 16)
                        }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(store.purchasing != nil)
                    }
                }
            }
        }
    }

    private func unavailable(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(text, systemImage: "bag.badge.questionmark").font(.subheadline).foregroundStyle(.secondary)
            Button("重试") { Task { await app.store.loadProducts() } }.font(.subheadline.weight(.medium))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func period(_ product: Product) -> String {
        guard let subscription = product.subscription else { return product.description }
        switch subscription.subscriptionPeriod.unit {
        case .month: return "每月续订"
        case .year: return "每年续订，折合每月更省"
        case .week: return "每周续订"
        case .day: return "每天续订"
        @unknown default: return product.description
        }
    }
}

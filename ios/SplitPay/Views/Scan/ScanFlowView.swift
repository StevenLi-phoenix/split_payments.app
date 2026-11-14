import PhotosUI
import SwiftUI
import VisionKit

/// 拍小票 → 识别 → 交出记账草稿。打开时直接进相机；取消相机后可以改从相册选。
struct ScanFlowView: View {
    let currency: String
    let onDraft: (ExpenseDraft) -> Void

    @Environment(AppServices.self) private var app
    @Environment(\.dismiss) private var dismiss

    private enum Phase: Equatable {
        case choose
        case analyzing
        case failed(String, quotaExceeded: Bool)
    }

    @State private var phase: Phase = .choose
    @State private var images: [UIImage] = []
    @State private var showCamera = false
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showPaywall = false
    @State private var didAutoOpen = false
    @State private var task: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Group {
                switch phase {
                case .choose: chooser
                case .analyzing: analyzing
                case .failed(let message, let quotaExceeded): failure(message, quotaExceeded: quotaExceeded)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.paper.ignoresSafeArea())
            .navigationTitle("拍小票")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        task?.cancel()
                        dismiss()
                    }
                }
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            DocumentScanner { scanned in
                showCamera = false
                if !scanned.isEmpty { analyze(scanned) }
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showPaywall) { PaywallView() }
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            Task {
                var loaded: [UIImage] = []
                for item in items.prefix(ReceiptService.maxImages) {
                    if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) { loaded.append(image) }
                }
                pickerItems = []
                if loaded.isEmpty {
                    phase = .failed("读不出这张照片，换一张试试。", quotaExceeded: false)
                } else {
                    analyze(loaded)
                }
            }
        }
        .onAppear {
            guard !didAutoOpen else { return }
            didAutoOpen = true
            if let path = DebugOptions.scanImagePath, let image = UIImage(contentsOfFile: path) {
                analyze([image])
            } else if VNDocumentCameraViewController.isSupported, !DebugOptions.demo {
                showCamera = true
            }
            Task { await app.store.refreshQuota() }
        }
    }

    // MARK: 选择来源

    private var chooser: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "receipt").font(.system(size: 56, weight: .light)).foregroundStyle(Color.accentColor)
            Text("拍下小票，自动读出每一项").font(.title3.weight(.semibold))
            Text("把整张小票拍进画面，长小票可以分两三张拍。").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Spacer()
            if let quota = app.store.quota {
                QuotaLine(quota: quota)
            }
            if VNDocumentCameraViewController.isSupported {
                Button { showCamera = true } label: { Label("拍照", systemImage: "camera") }.buttonStyle(PrimaryButtonStyle())
            }
            PhotosPicker(selection: $pickerItems, maxSelectionCount: ReceiptService.maxImages, matching: .images) {
                Label("从相册选择", systemImage: "photo.on.rectangle")
            }
            .buttonStyle(SecondaryButtonStyle())
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
    }

    // MARK: 识别中

    private var analyzing: some View {
        VStack(spacing: 22) {
            Spacer()
            if let image = images.first {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 380)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(ScanLine().clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)))
                    .shadow(color: .black.opacity(0.12), radius: 18, y: 8)
                    .padding(.horizontal, 44)
            }
            VStack(spacing: 6) {
                Text("正在读小票…").font(.headline)
                Text("通常需要 5–10 秒").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Spacer()
        }
    }

    private func failure(_ message: String, quotaExceeded: Bool) -> some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: quotaExceeded ? "gauge.with.dots.needle.100percent" : "exclamationmark.triangle")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(quotaExceeded ? Color.accentColor : Theme.negative)
            Text(message).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
            if quotaExceeded {
                Text(app.store.billingEnabled ? "升级 Pro 每月可以识别 500 张；手动记账永远免费。" : "下个月 1 号自动恢复；这期间可以手动记账。")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            Spacer()
            if quotaExceeded, app.store.billingEnabled {
                Button("了解 Pro") { showPaywall = true }.buttonStyle(PrimaryButtonStyle())
            } else if !quotaExceeded, !images.isEmpty {
                Button("再试一次") { analyze(images) }.buttonStyle(PrimaryButtonStyle())
            }
            Button("重新拍") { phase = .choose }.buttonStyle(SecondaryButtonStyle())
            Button("改为手动输入") {
                onDraft(ExpenseDraft())
                dismiss()
            }
            .font(.subheadline.weight(.medium))
            .padding(.top, 4)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
    }

    private func analyze(_ newImages: [UIImage]) {
        images = newImages
        phase = .analyzing
        task?.cancel()
        task = Task {
            do {
                let result = try await ReceiptService.parse(images: newImages, currency: currency)
                guard !Task.isCancelled else { return }
                app.store.quota = result.quota
                onDraft(ReceiptService.draft(from: result.receipt, images: newImages))
                dismiss()
            } catch let error as APIError {
                guard !Task.isCancelled else { return }
                if let quota = error.quota { app.store.quota = quota }
                phase = .failed(error.localizedDescription, quotaExceeded: error.code == "quota_exceeded")
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed(error.localizedDescription, quotaExceeded: false)
            }
        }
    }
}

struct QuotaLine: View {
    let quota: Quota

    var body: some View {
        Text(quota.plan == "owner" ? "识别次数不限" : "本月还能识别 \(quota.remaining) 张（共 \(quota.limit) 张）")
            .font(.footnote)
            .foregroundStyle(quota.remaining == 0 ? Theme.negative : Color.secondary)
    }
}

/// 识别中的扫描线动画
private struct ScanLine: View {
    @State private var atBottom = false

    var body: some View {
        GeometryReader { proxy in
            LinearGradient(colors: [.clear, Color.accentColor.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 90)
                .offset(y: atBottom ? proxy.size.height - 45 : -45)
                .onAppear {
                    withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) { atBottom = true }
                }
        }
        .allowsHitTesting(false)
    }
}

/// 系统文档扫描相机：自动找到小票边缘、拉正、去阴影。
private struct DocumentScanner: UIViewControllerRepresentable {
    let onFinish: ([UIImage]) -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let onFinish: ([UIImage]) -> Void

        init(onFinish: @escaping ([UIImage]) -> Void) { self.onFinish = onFinish }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            let pages = (0..<min(scan.pageCount, ReceiptService.maxImages)).map { scan.imageOfPage(at: $0) }
            Log.scan.info("camera captured \(scan.pageCount) page(s)")
            onFinish(pages)
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            onFinish([])
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            Log.scan.error("camera failed: \(error.localizedDescription, privacy: .public)")
            onFinish([])
        }
    }
}

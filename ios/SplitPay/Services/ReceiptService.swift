import Foundation
import UIKit

/// 小票识别：压缩照片 → 发给后端（后端调 LLM）→ 得到结构化的小票 → 变成记账草稿。
enum ReceiptService {
    static let maxImages = 3
    private static let maxSide: CGFloat = 1800

    /// 缩到长边 1800px 以内再压成 JPEG：小票文字够清楚，上传也快。
    static func prepare(_ image: UIImage) -> Data? {
        let longest = max(image.size.width, image.size.height) * image.scale
        let ratio = min(1, maxSide / max(longest, 1))
        let target = CGSize(width: image.size.width * image.scale * ratio, height: image.size.height * image.scale * ratio)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return resized.jpegData(compressionQuality: 0.72)
    }

    struct Result {
        var receipt: ParsedReceipt
        var quota: Quota
        var model: String
    }

    private struct Response: Decodable {
        var receipt: ParsedReceipt
        var quota: Quota
        var model: String
    }

    static func parse(images: [UIImage], currency: String) async throws -> Result {
        let started = Date()
        let encoded = images.prefix(maxImages).compactMap { prepare($0)?.base64EncodedString() }
        guard !encoded.isEmpty else { throw APIError(status: 0, code: "invalid_image", message: "could not encode image") }
        let bytes = encoded.reduce(0) { $0 + $1.count * 3 / 4 }
        Log.scan.info("uploading \(encoded.count) image(s), \(bytes / 1024) KB")
        let response = try await API.shared.decode(Response.self, "POST", "v1/receipts/parse",
                                                    json: ["images": encoded, "currency_hint": currency], timeout: 150)
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        Log.scan.info("parsed receipt: \(response.receipt.items.count) items, total \(response.receipt.totalCents), model \(response.model, privacy: .public), \(ms)ms")
        return Result(receipt: response.receipt, quota: response.quota, model: response.model)
    }

    /// 识别结果 → 记账草稿。照片存本机，草稿里只带文件名。
    static func draft(from receipt: ParsedReceipt, images: [UIImage]) -> ExpenseDraft {
        var draft = ExpenseDraft()
        draft.title = receipt.merchant.isEmpty ? "小票" : receipt.merchant
        draft.amountCents = receipt.totalCents
        draft.category = receipt.category
        draft.taxCents = receipt.taxCents
        draft.tipCents = receipt.tipCents
        draft.items = receipt.items.map { LineItem(name: $0.name, quantity: $0.quantity, cents: $0.totalCents) }
        draft.splitMode = draft.items.isEmpty ? .equal : .itemized
        if let text = receipt.date {
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            // 小票日期只有天：取当天中午，避免时区换算把它挪到前一天；未来的日期多半是读错了
            if let day = formatter.date(from: text), let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: day), noon <= Date().addingTimeInterval(86400) {
                draft.date = Calendar.current.isDateInToday(noon) ? Date() : noon
            }
        }
        draft.receiptFiles = images.prefix(maxImages).compactMap { ImageStore.save($0) }
        return draft
    }
}

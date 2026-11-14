import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit
import Vision

/// Zelle 没有公开的转账链接或 API：能做的是把收款账号、金额准备好（复制），以及展示收款二维码让对方在银行 App 里扫。
enum Zelle {
    private static let prefix = "https://enroll.zellepay.com/qr-codes?data="

    /// 银行 App 生成的 Zelle 码内容是 `…/qr-codes?data=<base64 JSON>`，JSON 里是收款人姓名和账号（邮箱/手机号）。
    /// 这里按同样的格式生成；最稳妥的还是导入银行 App 里的官方码（见 decodeQR）。
    static func payload(name: String, token: String) -> String {
        let object: [String: String] = ["name": name, "action": "payment", "token": token]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return prefix + data.base64EncodedString()
    }

    /// 解析 Zelle 码内容，取出姓名和账号；不是 Zelle 码返回 nil。
    static func parse(_ payload: String) -> (name: String, token: String)? {
        guard let components = URLComponents(string: payload), components.host?.hasSuffix("zellepay.com") == true,
              let encoded = components.queryItems?.first(where: { $0.name == "data" })?.value,
              let data = Data(base64Encoded: encoded.removingPercentEncoding ?? encoded, options: [.ignoreUnknownCharacters]),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = object["token"] as? String, !token.isEmpty else { return nil }
        return (object["name"] as? String ?? "", token)
    }

    static func qrImage(_ content: String, side: CGFloat = 600) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(content.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage, output.extent.width > 0 else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: side / output.extent.width, y: side / output.extent.width))
        guard let cgImage = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    /// 从截图/照片里读出二维码内容（用来导入银行 App 的 Zelle 码）。
    static func decodeQR(in image: UIImage) async -> String? {
        guard let cgImage = image.cgImage else { return nil }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNDetectBarcodesRequest()
                request.symbologies = [.qr]
                do {
                    try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
                    continuation.resume(returning: request.results?.compactMap(\.payloadStringValue).first)
                } catch {
                    Log.app.error("QR decode failed: \(error.localizedDescription, privacy: .public)")
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// 发给欠款人的提醒文字
    static func reminder(to name: String, amount: String, ledgerNames: [String], handle: String, link: String?) -> String {
        var lines = ["\(name)，我们的账该结一下啦：你需要转给我 \(amount)" + (ledgerNames.isEmpty ? "。" : "（\(ledgerNames.joined(separator: "、"))）。")]
        if !handle.isEmpty { lines.append("Zelle：\(handle)") }
        if let link { lines.append("明细：\(link)") }
        return lines.joined(separator: "\n")
    }
}

// 画 App 图标（1024×1024，无透明通道）：绿底上一张被虚线一分为二的小票。
//   swift scripts/make-icon.swift ios/SplitPay/Resources/Assets.xcassets/AppIcon.appiconset/icon-1024.png
import AppKit

let size = 1024
// noneSkipLast：32 位像素但没有透明通道（App Store 图标不允许透明）
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!

// 背景：深绿渐变
let colors = [CGColor(red: 0.10, green: 0.52, blue: 0.42, alpha: 1), CGColor(red: 0.04, green: 0.33, blue: 0.27, alpha: 1)] as CFArray
let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 1024), end: CGPoint(x: 1024, y: 0), options: [])

// 小票：上边圆角，下边锯齿
let left: CGFloat = 282, right: CGFloat = 742, top: CGFloat = 820, bottom: CGFloat = 214, radius: CGFloat = 44
let teeth = 10
let toothWidth = (right - left) / CGFloat(teeth)
let receipt = CGMutablePath()
receipt.move(to: CGPoint(x: left, y: bottom + 34))
receipt.addLine(to: CGPoint(x: left, y: top - radius))
receipt.addQuadCurve(to: CGPoint(x: left + radius, y: top), control: CGPoint(x: left, y: top))
receipt.addLine(to: CGPoint(x: right - radius, y: top))
receipt.addQuadCurve(to: CGPoint(x: right, y: top - radius), control: CGPoint(x: right, y: top))
receipt.addLine(to: CGPoint(x: right, y: bottom + 34))
for index in 0..<teeth {
    let x = right - CGFloat(index) * toothWidth
    receipt.addLine(to: CGPoint(x: x - toothWidth / 2, y: bottom))
    receipt.addLine(to: CGPoint(x: x - toothWidth, y: bottom + 34))
}
receipt.closeSubpath()

ctx.saveGState()
ctx.translateBy(x: 512, y: 512)
ctx.rotate(by: -0.10)
ctx.translateBy(x: -512, y: -512)
ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 50, color: CGColor(gray: 0, alpha: 0.28))
ctx.setFillColor(CGColor(red: 0.99, green: 0.98, blue: 0.95, alpha: 1))
ctx.addPath(receipt)
ctx.fillPath()
ctx.setShadow(offset: .zero, blur: 0, color: nil)

// 右半边换一个稍深的纸色，表示“分成两份”
ctx.saveGState()
ctx.addPath(receipt)
ctx.clip()
ctx.setFillColor(CGColor(red: 0.90, green: 0.94, blue: 0.90, alpha: 1))
ctx.fill(CGRect(x: 512, y: 0, width: 512, height: 1024))
ctx.restoreGState()

// 明细行：左边是名称，右边是金额
ctx.setLineCap(.round)
ctx.setLineWidth(26)
let ink = CGColor(red: 0.16, green: 0.22, blue: 0.20, alpha: 1)
for (index, width) in [150, 110, 136, 96].enumerated() {
    let y = 716 - CGFloat(index) * 86
    ctx.setStrokeColor(ink.copy(alpha: 0.78)!)
    ctx.move(to: CGPoint(x: left + 54, y: y))
    ctx.addLine(to: CGPoint(x: left + 54 + CGFloat(width), y: y))
    ctx.strokePath()
    ctx.setStrokeColor(ink.copy(alpha: 0.42)!)
    ctx.move(to: CGPoint(x: right - 54 - 70, y: y))
    ctx.addLine(to: CGPoint(x: right - 54, y: y))
    ctx.strokePath()
}
// 合计行
ctx.setLineWidth(34)
ctx.setStrokeColor(CGColor(red: 0.07, green: 0.44, blue: 0.36, alpha: 1))
ctx.move(to: CGPoint(x: left + 54, y: 352))
ctx.addLine(to: CGPoint(x: right - 54, y: 352))
ctx.strokePath()

// 中间的虚线：从这里撕开，一人一半
ctx.setLineWidth(12)
ctx.setLineDash(phase: 0, lengths: [2, 30])
ctx.setStrokeColor(CGColor(red: 0.07, green: 0.44, blue: 0.36, alpha: 0.9))
ctx.move(to: CGPoint(x: 512, y: top - 30))
ctx.addLine(to: CGPoint(x: 512, y: bottom + 40))
ctx.strokePath()
ctx.restoreGState()

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))

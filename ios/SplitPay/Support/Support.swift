import Foundation
import OSLog
import SwiftUI

// MARK: - 日志

enum Log {
    private static let subsystem = "app.lishuyu.splitpay"
    static let app = Logger(subsystem: subsystem, category: "app")
    static let api = Logger(subsystem: subsystem, category: "api")
    static let sync = Logger(subsystem: subsystem, category: "sync")
    static let scan = Logger(subsystem: subsystem, category: "scan")
    static let store = Logger(subsystem: subsystem, category: "store")
    static let data = Logger(subsystem: subsystem, category: "data")
}

// MARK: - 金额（内部一律用整数分）

enum Money {
    private static var formatters: [String: NumberFormatter] = [:]

    static func format(_ cents: Int, currency: String = "USD") -> String {
        let formatter: NumberFormatter
        if let cached = formatters[currency] {
            formatter = cached
        } else {
            formatter = NumberFormatter()
            formatter.numberStyle = .currency
            formatter.currencyCode = currency
            formatter.locale = Locale(identifier: "en_US")
            formatter.minimumFractionDigits = 2
            formatter.maximumFractionDigits = 2
            formatters[currency] = formatter
        }
        return formatter.string(from: NSDecimalNumber(value: cents).dividing(by: 100)) ?? String(format: "%.2f", Double(cents) / 100)
    }

    /// "12.5"、"$1,234.56" → 分；空串或非法返回 nil。
    static func parse(_ text: String) -> Int? {
        let cleaned = text.replacingOccurrences(of: "，", with: "").replacingOccurrences(of: ",", with: "")
            .filter { $0.isNumber || $0 == "." || $0 == "-" }
        guard !cleaned.isEmpty, let value = Decimal(string: cleaned) else { return nil }
        var scaled = value * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        let cents = NSDecimalNumber(decimal: rounded).intValue
        return abs(cents) > 100_000_000_00 ? nil : cents
    }

    /// 输入框里显示的纯数字形式："12.50"
    static func plain(_ cents: Int) -> String {
        String(format: "%d.%02d", cents / 100, abs(cents) % 100)
    }
}

enum Clock {
    static func nowMs() -> Int { Int(Date().timeIntervalSince1970 * 1000) }
}

func newID() -> String { UUID().uuidString.lowercased() }

// MARK: - 主题

enum Theme {
    static let paper = Color("Paper")
    static let card = Color("Card")
    static let positive = Color("Positive")
    static let negative = Color("Negative")

    /// 成员头像配色，按 colorIndex 取模
    static let memberColors: [Color] = [
        Color(red: 0.07, green: 0.44, blue: 0.36), Color(red: 0.80, green: 0.40, blue: 0.16),
        Color(red: 0.25, green: 0.39, blue: 0.75), Color(red: 0.66, green: 0.27, blue: 0.47),
        Color(red: 0.55, green: 0.47, blue: 0.13), Color(red: 0.16, green: 0.53, blue: 0.62),
        Color(red: 0.71, green: 0.26, blue: 0.19), Color(red: 0.42, green: 0.36, blue: 0.68),
    ]

    static func memberColor(_ index: Int) -> Color {
        memberColors[((index % memberColors.count) + memberColors.count) % memberColors.count]
    }
}

struct Category: Identifiable, Hashable {
    let id: String
    let label: String
    let symbol: String

    static let all: [Category] = [
        .init(id: "food", label: "餐饮", symbol: "fork.knife"),
        .init(id: "groceries", label: "超市", symbol: "cart"),
        .init(id: "transport", label: "交通", symbol: "car"),
        .init(id: "lodging", label: "住宿", symbol: "bed.double"),
        .init(id: "shopping", label: "购物", symbol: "bag"),
        .init(id: "entertainment", label: "娱乐", symbol: "ticket"),
        .init(id: "utilities", label: "水电网", symbol: "bolt"),
        .init(id: "other", label: "其他", symbol: "square.grid.2x2"),
    ]

    static func find(_ id: String) -> Category {
        all.first { $0.id == id } ?? all[all.count - 1]
    }
}

let supportedCurrencies = ["USD", "CNY", "EUR", "GBP", "JPY", "CAD", "HKD", "KRW"]

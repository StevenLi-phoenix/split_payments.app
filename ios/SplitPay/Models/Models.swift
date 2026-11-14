import Foundation
import SwiftData

enum LedgerKind: String, Codable {
    case group // 多人账本
    case personal // 和某一个人的往来（借钱、还钱）
}

enum ExpenseKind: String, Codable {
    case expense
    case transfer // 结清时的转账：payer → shares[0].memberID
}

enum SplitMode: String, Codable, CaseIterable {
    case equal
    case itemized
    case exact

    var label: String {
        switch self {
        case .equal: "均分"
        case .itemized: "按项目"
        case .exact: "自定义"
        }
    }
}

/// 某个成员在一笔账里应摊的金额
struct Share: Codable, Hashable {
    var memberID: String
    var cents: Int

    enum CodingKeys: String, CodingKey {
        case memberID = "member_id"
        case cents
    }
}

/// 小票上的一行。assignees 为空表示“参与的所有人一起分”。
struct LineItem: Codable, Hashable, Identifiable {
    var id: String = newID()
    var name: String
    var quantity: Double = 1
    var cents: Int
    var assignees: [String] = []
}

@Model
final class Ledger {
    @Attribute(.unique) var id: String
    var name: String
    var kindRaw: String
    var currency: String
    var colorIndex: Int
    var createdAt: Date
    /// 毫秒时间戳，同步时 last-write-wins 的依据
    var updatedAt: Int
    var dirty: Bool
    var isShared: Bool
    var inviteCode: String?
    /// 已拉取到的服务器序号
    var cursor: Int
    /// 这台设备的主人在这个账本里是哪个成员
    var myMemberID: String?
    var lastSyncedAt: Date?

    init(id: String = newID(), name: String, kind: LedgerKind, currency: String = "USD", colorIndex: Int = 0) {
        self.id = id
        self.name = name
        self.kindRaw = kind.rawValue
        self.currency = currency
        self.colorIndex = colorIndex
        self.createdAt = Date()
        self.updatedAt = Clock.nowMs()
        self.dirty = true
        self.isShared = false
        self.inviteCode = nil
        self.cursor = 0
        self.myMemberID = nil
        self.lastSyncedAt = nil
    }

    var kind: LedgerKind { LedgerKind(rawValue: kindRaw) ?? .group }
}

@Model
final class Member {
    @Attribute(.unique) var id: String
    var ledgerID: String
    var name: String
    var zelle: String
    var colorIndex: Int
    var createdAt: Date
    var updatedAt: Int
    var isRemoved: Bool
    var dirty: Bool

    init(id: String = newID(), ledgerID: String, name: String, zelle: String = "", colorIndex: Int = 0) {
        self.id = id
        self.ledgerID = ledgerID
        self.name = name
        self.zelle = zelle
        self.colorIndex = colorIndex
        self.createdAt = Date()
        self.updatedAt = Clock.nowMs()
        self.isRemoved = false
        self.dirty = true
    }
}

@Model
final class Expense {
    @Attribute(.unique) var id: String
    var ledgerID: String
    var kindRaw: String
    var title: String
    var amountCents: Int
    var payerID: String
    var date: Date
    var category: String
    var note: String
    var splitModeRaw: String
    var sharesData: Data
    var itemsData: Data
    var taxCents: Int
    var tipCents: Int
    /// 本机保存的小票照片文件名，用 "|" 连接；不参与同步
    var receiptFiles: String
    var createdAt: Date
    var updatedAt: Int
    var isRemoved: Bool
    var dirty: Bool

    init(id: String = newID(), ledgerID: String, kind: ExpenseKind = .expense, title: String, amountCents: Int, payerID: String,
         date: Date = Date(), category: String = "other", note: String = "", splitMode: SplitMode = .equal,
         shares: [Share], items: [LineItem] = [], taxCents: Int = 0, tipCents: Int = 0, receiptFiles: [String] = []) {
        self.id = id
        self.ledgerID = ledgerID
        self.kindRaw = kind.rawValue
        self.title = title
        self.amountCents = amountCents
        self.payerID = payerID
        self.date = date
        self.category = category
        self.note = note
        self.splitModeRaw = splitMode.rawValue
        self.sharesData = (try? JSONEncoder().encode(shares)) ?? Data("[]".utf8)
        self.itemsData = (try? JSONEncoder().encode(items)) ?? Data("[]".utf8)
        self.taxCents = taxCents
        self.tipCents = tipCents
        self.receiptFiles = receiptFiles.joined(separator: "|")
        self.createdAt = Date()
        self.updatedAt = Clock.nowMs()
        self.isRemoved = false
        self.dirty = true
    }

    var kind: ExpenseKind { ExpenseKind(rawValue: kindRaw) ?? .expense }
    var splitMode: SplitMode { SplitMode(rawValue: splitModeRaw) ?? .equal }

    var shares: [Share] {
        get { (try? JSONDecoder().decode([Share].self, from: sharesData)) ?? [] }
        set { sharesData = (try? JSONEncoder().encode(newValue)) ?? Data("[]".utf8) }
    }

    var items: [LineItem] {
        get { (try? JSONDecoder().decode([LineItem].self, from: itemsData)) ?? [] }
        set { itemsData = (try? JSONEncoder().encode(newValue)) ?? Data("[]".utf8) }
    }

    var receiptFileList: [String] {
        get { receiptFiles.split(separator: "|").map(String.init) }
        set { receiptFiles = newValue.joined(separator: "|") }
    }

    /// 给 SplitEngine 用的纯值
    var entry: LedgerEntry {
        LedgerEntry(kind: kind, amountCents: amountCents, payerID: payerID, shares: shares)
    }
}

/// 记账前的草稿：手动输入的初始值，或小票识别的结果
struct ExpenseDraft: Identifiable {
    let id = UUID()
    var title: String = ""
    var amountCents: Int = 0
    var date: Date = Date()
    var category: String = "other"
    var items: [LineItem] = []
    var taxCents: Int = 0
    var tipCents: Int = 0
    var receiptFiles: [String] = []
    var splitMode: SplitMode = .equal
}

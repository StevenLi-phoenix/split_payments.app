import Foundation
import Observation
import SwiftData

/// 共享账本的同步：一次请求里推本机改动、拉别人的改动，冲突按 updatedAt 后写者胜。
@MainActor
@Observable
final class SyncService {
    private let context: ModelContext
    private let api: API
    private var inFlight: Set<String> = []
    private var queued: Set<String> = []
    private var debounce: [String: Task<Void, Never>] = [:]

    /// 正在同步的账本
    private(set) var syncing: Set<String> = []
    /// 最近一次同步失败的原因（成功后清掉）
    private(set) var errors: [String: String] = [:]

    private static let pushBatch = 150

    init(context: ModelContext, api: API = .shared) {
        self.context = context
        self.api = api
    }

    // MARK: 记录 ↔ JSON

    static func payload(for ledger: Ledger) -> [String: Any] {
        ["id": ledger.id, "kind": "ledger", "updated_at": ledger.updatedAt, "deleted": false,
         "data": ["name": ledger.name, "currency": ledger.currency, "kind": ledger.kindRaw, "color": ledger.colorIndex,
                  "created_at": Int(ledger.createdAt.timeIntervalSince1970 * 1000)]]
    }

    static func payload(for member: Member) -> [String: Any] {
        ["id": member.id, "kind": "member", "updated_at": member.updatedAt, "deleted": member.isRemoved,
         "data": ["name": member.name, "zelle": member.zelle, "color": member.colorIndex,
                  "created_at": Int(member.createdAt.timeIntervalSince1970 * 1000)]]
    }

    static func payload(for expense: Expense) -> [String: Any] {
        let shares = expense.shares.map { ["member_id": $0.memberID, "cents": $0.cents] as [String: Any] }
        let items = expense.items.map { ["id": $0.id, "name": $0.name, "quantity": $0.quantity, "cents": $0.cents, "assignees": $0.assignees] as [String: Any] }
        return ["id": expense.id, "kind": "expense", "updated_at": expense.updatedAt, "deleted": expense.isRemoved,
                "data": ["kind": expense.kindRaw, "title": expense.title, "amount_cents": expense.amountCents, "payer_id": expense.payerID,
                         "date": Int(expense.date.timeIntervalSince1970 * 1000), "category": expense.category, "note": expense.note,
                         "split_mode": expense.splitModeRaw, "shares": shares, "items": items,
                         "tax_cents": expense.taxCents, "tip_cents": expense.tipCents,
                         "created_at": Int(expense.createdAt.timeIntervalSince1970 * 1000)]]
    }

    private static func date(_ value: Any?) -> Date? {
        (value as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
    }

    private static func string(_ value: Any?, max: Int = 200) -> String {
        String(((value as? String) ?? "").prefix(max))
    }

    private static func int(_ value: Any?) -> Int {
        (value as? NSNumber)?.intValue ?? 0
    }

    // MARK: 应用服务器来的记录

    /// 服务器版本是否应该覆盖本机版本
    private func shouldOverwrite(localDirty: Bool, localUpdatedAt: Int, incomingUpdatedAt: Int, pushedAt: Int?) -> Bool {
        if !localDirty { return true } // 本机没有未推送的改动：以服务器为准
        if let pushedAt, pushedAt == localUpdatedAt { return true } // 这次推上去的那一版：服务器裁决后的结果就是真相
        return incomingUpdatedAt > localUpdatedAt // 推送期间又改过：只有服务器更新才让步
    }

    private func apply(_ record: [String: Any], ledger: Ledger, pushed: [String: Int]) {
        guard let id = record["id"] as? String, let kind = record["kind"] as? String else { return }
        let updatedAt = Self.int(record["updated_at"])
        let deleted = (record["deleted"] as? Bool) ?? false
        let data = (record["data"] as? [String: Any]) ?? [:]

        switch kind {
        case "ledger":
            guard id == ledger.id, shouldOverwrite(localDirty: ledger.dirty, localUpdatedAt: ledger.updatedAt, incomingUpdatedAt: updatedAt, pushedAt: pushed[id]) else { return }
            let name = Self.string(data["name"], max: 60)
            if !name.isEmpty { ledger.name = name }
            let currency = Self.string(data["currency"], max: 3)
            if currency.count == 3 { ledger.currency = currency }
            if let kindRaw = data["kind"] as? String, LedgerKind(rawValue: kindRaw) != nil { ledger.kindRaw = kindRaw }
            ledger.updatedAt = updatedAt
            ledger.dirty = false

        case "member":
            let local = context.member(id)
            if let local, !shouldOverwrite(localDirty: local.dirty, localUpdatedAt: local.updatedAt, incomingUpdatedAt: updatedAt, pushedAt: pushed[id]) { return }
            let member = local ?? Member(id: id, ledgerID: ledger.id, name: "")
            if local == nil { context.insert(member) }
            member.ledgerID = ledger.id
            member.name = Self.string(data["name"], max: 40)
            member.zelle = Self.string(data["zelle"], max: 80)
            member.colorIndex = Self.int(data["color"])
            if let created = Self.date(data["created_at"]) { member.createdAt = created }
            member.isRemoved = deleted
            member.updatedAt = updatedAt
            member.dirty = false

        case "expense":
            let local = context.expense(id)
            if let local, !shouldOverwrite(localDirty: local.dirty, localUpdatedAt: local.updatedAt, incomingUpdatedAt: updatedAt, pushedAt: pushed[id]) { return }
            let expense = local ?? Expense(id: id, ledgerID: ledger.id, title: "", amountCents: 0, payerID: "", shares: [])
            if local == nil { context.insert(expense) }
            expense.ledgerID = ledger.id
            expense.kindRaw = ExpenseKind(rawValue: Self.string(data["kind"])) == .transfer ? ExpenseKind.transfer.rawValue : ExpenseKind.expense.rawValue
            expense.title = Self.string(data["title"], max: 80)
            expense.amountCents = max(0, Self.int(data["amount_cents"]))
            expense.payerID = Self.string(data["payer_id"], max: 64)
            if let date = Self.date(data["date"]) { expense.date = date }
            expense.category = Self.string(data["category"], max: 20)
            expense.note = Self.string(data["note"], max: 500)
            expense.splitModeRaw = SplitMode(rawValue: Self.string(data["split_mode"]))?.rawValue ?? SplitMode.exact.rawValue
            expense.shares = ((data["shares"] as? [[String: Any]]) ?? []).compactMap { entry in
                guard let memberID = entry["member_id"] as? String else { return nil }
                return Share(memberID: memberID, cents: Self.int(entry["cents"]))
            }
            expense.items = ((data["items"] as? [[String: Any]]) ?? []).prefix(200).compactMap { entry in
                guard let itemID = entry["id"] as? String else { return nil }
                return LineItem(id: itemID, name: Self.string(entry["name"], max: 80), quantity: (entry["quantity"] as? NSNumber)?.doubleValue ?? 1,
                                cents: Self.int(entry["cents"]), assignees: (entry["assignees"] as? [String]) ?? [])
            }
            expense.taxCents = Self.int(data["tax_cents"])
            expense.tipCents = Self.int(data["tip_cents"])
            if let created = Self.date(data["created_at"]) { expense.createdAt = created }
            expense.isRemoved = deleted
            expense.updatedAt = updatedAt
            expense.dirty = false

        default:
            break
        }
    }

    // MARK: 同步

    /// 本机改动之后调用：稍等一下再同步，把连续的编辑合并成一次请求。
    func syncSoon(_ ledgerID: String) {
        debounce[ledgerID]?.cancel()
        debounce[ledgerID] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await self?.sync(ledgerID)
        }
    }

    func syncAll() async {
        let shared = (try? context.fetch(FetchDescriptor<Ledger>(predicate: #Predicate { $0.isShared }))) ?? []
        for ledger in shared { await sync(ledger.id) }
    }

    func sync(_ ledgerID: String) async {
        guard !DebugOptions.demo else { return } // 演示数据不联网
        guard let ledger = context.ledger(ledgerID), ledger.isShared else { return }
        guard !inFlight.contains(ledgerID) else {
            queued.insert(ledgerID)
            return
        }
        inFlight.insert(ledgerID)
        syncing.insert(ledgerID)
        defer {
            inFlight.remove(ledgerID)
            syncing.remove(ledgerID)
            if queued.remove(ledgerID) != nil { syncSoon(ledgerID) }
        }
        do {
            try await runSync(ledger)
            errors[ledgerID] = nil
        } catch let error as APIError where error.status == 404 {
            // 服务端没有这个账本或没有本设备的成员关系（换了设备 token、服务端数据被清）：重新加入或重建
            do {
                try await recover(ledger)
                try await runSync(ledger)
                errors[ledgerID] = nil
            } catch {
                errors[ledgerID] = error.localizedDescription
                Log.sync.error("sync recovery failed: \(error.localizedDescription, privacy: .public)")
            }
        } catch {
            errors[ledgerID] = error.localizedDescription
            Log.sync.error("sync failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func recover(_ ledger: Ledger) async throws {
        if let code = ledger.inviteCode {
            do {
                _ = try await api.send("POST", "v1/ledgers/join", json: ["code": code])
                Log.sync.notice("re-joined ledger after 404")
                return
            } catch let error as APIError where error.code == "code_not_found" {
                // 落到下面重建
            }
        }
        let data = try await api.send("POST", "v1/ledgers", json: ["id": ledger.id])
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        ledger.inviteCode = object?["invite_code"] as? String
        ledger.cursor = 0
        markAllDirty(ledger)
        Log.sync.notice("re-created ledger on server after 404")
    }

    private func markAllDirty(_ ledger: Ledger) {
        ledger.dirty = true
        for member in context.members(in: ledger.id, includeRemoved: true) { member.dirty = true }
        for expense in context.expenses(in: ledger.id, includeRemoved: true) { expense.dirty = true }
        context.saveLogged("markAllDirty")
    }

    private func runSync(_ ledger: Ledger) async throws {
        let ledgerID = ledger.id
        var fullResyncDone = false
        for round in 0..<50 {
            // 收集本机待推送的记录
            var push: [[String: Any]] = []
            var pushed: [String: Int] = [:]
            if ledger.dirty {
                push.append(Self.payload(for: ledger))
                pushed[ledger.id] = ledger.updatedAt
            }
            for member in context.members(in: ledgerID, includeRemoved: true) where member.dirty && push.count < Self.pushBatch {
                push.append(Self.payload(for: member))
                pushed[member.id] = member.updatedAt
            }
            for expense in context.expenses(in: ledgerID, includeRemoved: true) where expense.dirty && push.count < Self.pushBatch {
                push.append(Self.payload(for: expense))
                pushed[expense.id] = expense.updatedAt
            }

            let data = try await api.send("POST", "v1/ledgers/\(ledgerID)/sync", json: ["since": ledger.cursor, "push": push])
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw APIError(status: 200, code: "bad_response", message: "sync response is not an object")
            }
            let records = (object["records"] as? [[String: Any]]) ?? []
            for record in records { apply(record, ledger: ledger, pushed: pushed) }
            ledger.cursor = Self.int(object["seq"])
            if let code = object["invite_code"] as? String { ledger.inviteCode = code }
            ledger.lastSyncedAt = Date()

            // 推上去却没在响应里出现的记录：被更早拉取过的服务器版本压住了，做一次全量拉取对齐
            let echoed = Set(records.compactMap { $0["id"] as? String })
            let missing = pushed.keys.filter { !echoed.contains($0) }
            if !missing.isEmpty, !fullResyncDone {
                Log.sync.notice("pushed records not echoed (\(missing.count)), doing a full pull")
                fullResyncDone = true
                ledger.cursor = 0
            }
            context.saveLogged("sync")

            let hasMore = (object["has_more"] as? Bool) ?? false
            let moreDirty = ledger.dirty
                || context.members(in: ledgerID, includeRemoved: true).contains { $0.dirty }
                || context.expenses(in: ledgerID, includeRemoved: true).contains { $0.dirty }
            Log.sync.info("sync round \(round): pushed \(push.count), pulled \(records.count), seq \(ledger.cursor)")
            let needsFullPull = !missing.isEmpty && ledger.cursor == 0
            if !hasMore, !needsFullPull, !(moreDirty && !push.isEmpty) { break }
        }
    }

    // MARK: 共享 / 加入 / 退出

    /// 把本地账本登记到服务器，拿到邀请码并把全部数据推上去。
    func share(_ ledger: Ledger) async throws {
        let data = try await api.send("POST", "v1/ledgers", json: ["id": ledger.id])
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], let code = object["invite_code"] as? String else {
            throw APIError(status: 200, code: "bad_response", message: "missing invite_code")
        }
        ledger.isShared = true
        ledger.inviteCode = code
        ledger.cursor = 0
        markAllDirty(ledger)
        Log.sync.info("ledger shared")
        await sync(ledger.id)
    }

    /// 用邀请码加入别人的账本，返回本地账本（已拉完数据）。
    func join(code: String) async throws -> Ledger {
        let data = try await api.send("POST", "v1/ledgers/join", json: ["code": code])
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ledgerID = object["ledger_id"] as? String else {
            throw APIError(status: 200, code: "bad_response", message: "missing ledger_id")
        }
        let ledger: Ledger
        if let existing = context.ledger(ledgerID) {
            ledger = existing
        } else {
            let count = (try? context.fetchCount(FetchDescriptor<Ledger>())) ?? 0
            ledger = Ledger(id: ledgerID, name: "共享账本", kind: .group, colorIndex: count)
            ledger.dirty = false
            ledger.updatedAt = 0
            context.insert(ledger)
        }
        ledger.isShared = true
        ledger.inviteCode = object["invite_code"] as? String
        context.saveLogged("join")
        try await runSync(ledger)
        Log.sync.info("joined ledger")
        return ledger
    }

    /// 退出共享（服务器上其他人的数据不受影响），并删除本机数据。
    func leaveAndDelete(_ ledger: Ledger) async {
        if ledger.isShared {
            do {
                _ = try await api.send("DELETE", "v1/ledgers/\(ledger.id)/membership")
            } catch {
                Log.sync.error("leave failed (deleting locally anyway): \(error.localizedDescription, privacy: .public)")
            }
        }
        errors[ledger.id] = nil
        context.purgeLedger(ledger)
    }
}

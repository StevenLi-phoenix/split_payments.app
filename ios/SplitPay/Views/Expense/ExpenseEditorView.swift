import Observation
import SwiftData
import SwiftUI

/// 记账表单的状态和分摊计算（界面只管展示）。
@MainActor
@Observable
final class ExpenseForm {
    let memberIDs: [String]
    var title = ""
    var amountCents = 0
    var payerID = ""
    var date = Date()
    var category = "other"
    var note = ""
    var splitMode: SplitMode = .equal
    var participants: Set<String>
    var exact: [String: Int] = [:]
    var items: [LineItem] = []
    var taxCents = 0
    var tipCents = 0
    var receiptFiles: [String] = []

    init(memberIDs: [String], myID: String?) {
        self.memberIDs = memberIDs
        participants = Set(memberIDs)
        payerID = myID.flatMap { memberIDs.contains($0) ? $0 : nil } ?? memberIDs.first ?? ""
    }

    func load(draft: ExpenseDraft) {
        title = draft.title
        amountCents = draft.amountCents
        date = draft.date
        category = draft.category
        items = draft.items
        taxCents = draft.taxCents
        tipCents = draft.tipCents
        receiptFiles = draft.receiptFiles
        splitMode = draft.splitMode
    }

    func load(expense: Expense) {
        title = expense.title
        amountCents = expense.amountCents
        payerID = expense.payerID
        date = expense.date
        category = expense.category
        note = expense.note
        splitMode = expense.splitMode
        items = expense.items
        taxCents = expense.taxCents
        tipCents = expense.tipCents
        receiptFiles = expense.receiptFileList
        let shares = expense.shares.filter { $0.cents != 0 }
        participants = Set(shares.map(\.memberID)).intersection(memberIDs)
        if participants.isEmpty { participants = Set(memberIDs) }
        exact = Dictionary(uniqueKeysWithValues: shares.map { ($0.memberID, $0.cents) })
    }

    var orderedParticipants: [String] { memberIDs.filter(participants.contains) }
    var itemsSum: Int { items.reduce(0) { $0 + $1.cents } }
    var exactRemaining: Int { amountCents - memberIDs.reduce(0) { $0 + (exact[$1] ?? 0) } }

    var shares: [Share] {
        switch splitMode {
        case .equal:
            SplitEngine.equalShares(amount: amountCents, participants: orderedParticipants)
        case .itemized:
            SplitEngine.itemizedShares(amount: amountCents, items: items, participants: orderedParticipants)
        case .exact:
            memberIDs.compactMap { id in (exact[id] ?? 0) > 0 ? Share(memberID: id, cents: exact[id] ?? 0) : nil }
        }
    }

    /// 不能保存的原因；nil 表示可以保存
    func problem(currency: String) -> String? {
        if amountCents <= 0 { return "先填金额" }
        if payerID.isEmpty { return "选一下是谁付的" }
        switch splitMode {
        case .equal, .itemized:
            if participants.isEmpty { return "至少选一个分摊的人" }
            if shares.contains(where: { $0.cents < 0 }) { return "项目金额和总额对不上，有人分到了负数" }
        case .exact:
            let rest = exactRemaining
            if rest > 0 { return "还有 \(Money.format(rest, currency: currency)) 没分完" }
            if rest < 0 { return "多分了 \(Money.format(-rest, currency: currency))" }
        }
        return nil
    }

    /// 小票项目的分摊人：空 = 所有参与的人。第一次点某人 = 只归 TA；再点别人 = 加上；选满或清空 = 回到所有人。
    func toggleAssignee(_ memberID: String, itemID: String) {
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { return }
        var current = items[index].assignees.filter(participants.contains)
        if let existing = current.firstIndex(of: memberID) { current.remove(at: existing) } else { current.append(memberID) }
        items[index].assignees = current.count == participants.count ? [] : current
    }
}

private enum PersonalPreset: String, CaseIterable {
    case shared = "一起花的"
    case lent = "我借出"
    case borrowed = "我借入"
}

struct ExpenseEditorView: View {
    let ledger: Ledger
    let members: [Member]
    let editing: Expense?

    @Environment(AppServices.self) private var app
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var form: ExpenseForm
    @State private var preset: PersonalPreset = .shared
    @State private var viewingReceipt: String?
    @State private var confirmDelete = false
    @FocusState private var amountFocused: Bool

    init(ledger: Ledger, members: [Member], draft: ExpenseDraft, editing: Expense?) {
        self.ledger = ledger
        self.members = members
        self.editing = editing
        let form = ExpenseForm(memberIDs: members.map(\.id), myID: ledger.myMemberID)
        if let editing { form.load(expense: editing) } else { form.load(draft: draft) }
        _form = State(initialValue: form)
    }

    private var currency: String { ledger.currency }
    private var showsPreset: Bool { ledger.kind == .personal && editing == nil && members.count == 2 && ledger.myMemberID != nil }

    var body: some View {
        @Bindable var form = form
        let problem = form.problem(currency: currency)
        NavigationStack {
            Form {
                if showsPreset {
                    Section {
                        Picker("类型", selection: $preset) {
                            ForEach(PersonalPreset.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                    }
                }
                Section {
                    HStack(alignment: .firstTextBaseline) {
                        Text(currency).font(.title3.weight(.medium)).foregroundStyle(.secondary)
                        CentsField(placeholder: "0.00", cents: $form.amountCents)
                            .font(.system(size: 40, weight: .semibold, design: .rounded))
                            .focused($amountFocused)
                    }
                    .padding(.vertical, 4)
                    TextField(titlePlaceholder, text: $form.title)
                }
                if !(showsPreset && preset != .shared) {
                    Section("谁付的") {
                        FlowLayout(spacing: 8) {
                            ForEach(members) { member in
                                MemberChip(member: member, selected: form.payerID == member.id) { form.payerID = member.id }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    splitSection(form, problem: problem)
                } else {
                    Section {
                        Label(presetExplanation, systemImage: preset == .lent ? "arrow.up.right" : "arrow.down.left")
                            .font(.subheadline).foregroundStyle(.secondary)
                    } footer: {
                        if let problem { Text(problem).foregroundStyle(Theme.negative) }
                    }
                }
                Section("详情") {
                    DatePicker("日期", selection: $form.date, displayedComponents: .date)
                    Picker("分类", selection: $form.category) {
                        ForEach(Category.all) { Label($0.label, systemImage: $0.symbol).tag($0.id) }
                    }
                    TextField("备注", text: $form.note, axis: .vertical).lineLimit(1...3)
                    if !form.receiptFiles.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(form.receiptFiles, id: \.self) { file in
                                    if let image = ImageStore.load(file) {
                                        Button { viewingReceipt = file } label: {
                                            Image(uiImage: image).resizable().scaledToFill().frame(width: 64, height: 84)
                                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("查看小票照片")
                                    }
                                }
                            }
                        }
                    }
                }
                if editing != nil {
                    Section {
                        Button("删除这笔账", systemImage: "trash", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .paperBackground()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(editing == nil ? (form.receiptFiles.isEmpty ? "记一笔" : "确认小票") : "编辑账目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { cancel() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存", action: save).disabled(problem != nil).fontWeight(.semibold) }
            }
            .onChange(of: preset) { _, value in applyPreset(value) }
            .onAppear { if form.amountCents == 0 { amountFocused = true } }
            .confirmationDialog("删除这笔账？", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    if let editing {
                        context.remove(editing)
                        app.sync.syncSoon(ledger.id)
                    }
                    dismiss()
                }
            }
            .fullScreenCover(item: Binding(get: { viewingReceipt.map(ReceiptRef.init) }, set: { viewingReceipt = $0?.file })) { ref in
                ReceiptImageViewer(file: ref.file)
            }
        }
        .interactiveDismissDisabled(form.amountCents > 0)
    }

    private var titlePlaceholder: String {
        if showsPreset, preset != .shared { return preset == .lent ? "借给 TA 做什么（可选）" : "TA 借给我做什么（可选）" }
        return "这笔钱花在哪了"
    }

    private var presetExplanation: String {
        let other = members.first { $0.id != ledger.myMemberID }?.name ?? "对方"
        return preset == .lent ? "这笔钱由 \(other) 之后还给你。" : "这笔钱你之后要还给 \(other)。"
    }

    // MARK: 怎么分

    @ViewBuilder
    private func splitSection(_ form: ExpenseForm, problem: String?) -> some View {
        @Bindable var form = form
        let shares = Dictionary(form.shares.map { ($0.memberID, $0.cents) }, uniquingKeysWith: +)
        Section {
            Picker("分法", selection: $form.splitMode) {
                ForEach(SplitMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        } header: {
            Text("怎么分")
        }
        .listSectionSpacing(8)

        Section {
            if form.splitMode == .exact {
                ForEach(members) { member in
                    HStack(spacing: 10) {
                        Avatar(name: member.name, colorIndex: member.colorIndex, size: 28)
                        Text(member.name)
                        CentsField(placeholder: "0.00", cents: Binding(get: { form.exact[member.id] ?? 0 }, set: { form.exact[member.id] = $0 }))
                    }
                }
            } else {
                FlowLayout(spacing: 8) {
                    ForEach(members) { member in
                        let on = form.participants.contains(member.id)
                        MemberChip(member: member, selected: on, detail: on && form.amountCents > 0 ? Money.format(shares[member.id] ?? 0, currency: currency) : nil) {
                            if on { form.participants.remove(member.id) } else { form.participants.insert(member.id) }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        } footer: {
            if let problem {
                Text(problem).foregroundStyle(Theme.negative)
            } else if form.splitMode == .equal {
                Text("点名字可以把某个人排除在外。")
            }
        }

        if form.splitMode == .itemized {
            Section {
                ForEach($form.items) { $item in
                    ItemRow(item: $item, members: members.filter { form.participants.contains($0.id) }) { memberID in
                        form.toggleAssignee(memberID, itemID: item.id)
                    }
                }
                .onDelete { form.items.remove(atOffsets: $0) }
                Button("加一项", systemImage: "plus") { form.items.append(LineItem(name: "", cents: 0)) }
            } header: {
                Text("小票项目")
            } footer: {
                itemsFooter(form)
            }
        }
    }

    @ViewBuilder
    private func itemsFooter(_ form: ExpenseForm) -> some View {
        let difference = form.amountCents - form.itemsSum
        VStack(alignment: .leading, spacing: 4) {
            Text("点头像把这一项归给某个人；不点就是参与的人平分。")
            if !form.items.isEmpty, difference != 0 {
                Text("项目合计 \(Money.format(form.itemsSum, currency: currency))，和总额差 \(Money.format(difference, currency: currency))（税、小费、折扣），按各人的项目金额比例分摊。")
            }
            if !form.items.isEmpty, form.amountCents == 0 {
                Button("用项目合计作为总额") { form.amountCents = form.itemsSum }
            }
        }
    }

    // MARK: 保存

    private func applyPreset(_ value: PersonalPreset) {
        guard let me = ledger.myMemberID, let other = members.first(where: { $0.id != me })?.id else { return }
        form.splitMode = .equal
        switch value {
        case .shared:
            form.payerID = me
            form.participants = [me, other]
        case .lent:
            form.payerID = me
            form.participants = [other]
        case .borrowed:
            form.payerID = other
            form.participants = [me]
        }
    }

    private func cancel() {
        // 新建时取消：识别时存下的小票照片不再需要
        if editing == nil { ImageStore.delete(form.receiptFiles) }
        dismiss()
    }

    private func save() {
        let shares = form.shares.filter { $0.cents != 0 }
        var title = form.title.trimmingCharacters(in: .whitespaces)
        if title.isEmpty, showsPreset, preset != .shared { title = preset == .lent ? "借出" : "借入" }
        let items = form.splitMode == .itemized ? form.items.filter { !$0.name.isEmpty || $0.cents != 0 } : []
        if let editing {
            editing.title = title
            editing.amountCents = form.amountCents
            editing.payerID = form.payerID
            editing.date = form.date
            editing.category = form.category
            editing.note = form.note
            editing.splitModeRaw = form.splitMode.rawValue
            editing.shares = shares
            editing.items = items
            editing.taxCents = form.taxCents
            editing.tipCents = form.tipCents
            context.touch(editing)
        } else {
            context.insert(Expense(ledgerID: ledger.id, title: title, amountCents: form.amountCents, payerID: form.payerID, date: form.date,
                                   category: form.category, note: form.note, splitMode: form.splitMode, shares: shares, items: items,
                                   taxCents: form.taxCents, tipCents: form.tipCents, receiptFiles: form.receiptFiles))
        }
        context.saveLogged("saveExpense")
        Log.data.info("expense saved mode=\(form.splitMode.rawValue, privacy: .public) cents=\(form.amountCents) items=\(items.count) edit=\(editing != nil)")
        app.sync.syncSoon(ledger.id)
        dismiss()
    }
}

private struct ReceiptRef: Identifiable {
    let file: String
    var id: String { file }
}

private struct ItemRow: View {
    @Binding var item: LineItem
    let members: [Member]
    let toggle: (String) -> Void

    var body: some View {
        let assigned = item.assignees.filter { id in members.contains { $0.id == id } }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("项目名称", text: $item.name)
                if item.quantity != 1 {
                    Text("×\(item.quantity.formatted(.number.precision(.fractionLength(0...2))))").font(.caption).foregroundStyle(.secondary)
                }
                CentsField(placeholder: "0.00", cents: $item.cents).frame(width: 84)
            }
            HStack(spacing: 6) {
                ForEach(members) { member in
                    Button { toggle(member.id) } label: {
                        Avatar(name: member.name, colorIndex: member.colorIndex, size: 28, filled: assigned.contains(member.id))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(member.name)
                    .accessibilityAddTraits(assigned.contains(member.id) ? .isSelected : [])
                }
                Spacer(minLength: 4)
                Text(assigned.isEmpty ? "大家平分" : assigned.count == 1 ? "归 \(members.first { $0.id == assigned[0] }?.name ?? "")" : "\(assigned.count) 人分")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

private struct ReceiptImageViewer: View {
    let file: String
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1

    var body: some View {
        NavigationStack {
            ScrollView([.horizontal, .vertical]) {
                if let image = ImageStore.load(file) {
                    Image(uiImage: image).resizable().scaledToFit()
                        .containerRelativeFrame(.horizontal) { width, _ in width * scale }
                        .gesture(MagnifyGesture().onChanged { scale = min(4, max(1, $0.magnification)) })
                }
            }
            .background(Color.black)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("关闭") { dismiss() } } }
        }
    }
}

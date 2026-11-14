import SwiftData
import SwiftUI

// MARK: - 邀请同学

struct InviteSheet: View {
    let ledger: Ledger

    @Environment(AppServices.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var working = false
    @State private var errorText: String?
    @State private var copied = false

    private var link: String? { ledger.inviteCode.map { "https://split.lishuyu.app/j/\($0)" } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if ledger.isShared, let code = ledger.inviteCode, let link {
                        shared(code: code, link: link)
                    } else {
                        notShared
                    }
                }
                .padding(20)
            }
            .background(Theme.paper.ignoresSafeArea())
            .navigationTitle("邀请同学")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private var notShared: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "person.2.wave.2").font(.system(size: 38, weight: .light)).foregroundStyle(Color.accentColor)
            Text("和同学一起记这本账").font(.title2.weight(.semibold))
            VStack(alignment: .leading, spacing: 10) {
                bullet("iphone", "装了「拍账」的同学输入邀请码，就能一起拍小票、记账，实时同步。")
                bullet("safari", "没装 App 的同学打开链接，在网页上看到谁该给谁转多少。")
                bullet("lock", "只有拿到邀请码的人能看到这本账。")
            }
            if let errorText {
                Label(errorText, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(Theme.negative)
            }
            Button {
                working = true
                errorText = nil
                Task {
                    do { try await app.sync.share(ledger) } catch { errorText = error.localizedDescription }
                    working = false
                }
            } label: {
                if working { ProgressView().tint(Theme.paper) } else { Text("开启共享并生成邀请码") }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(working)
            .padding(.top, 6)
        }
    }

    private func bullet(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(Color.accentColor).frame(width: 22)
            Text(text).font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func shared(code: String, link: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(spacing: 6) {
                Text("邀请码").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Text(code.prefix(4) + " " + code.dropFirst(4))
                    .font(.system(size: 36, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled)
                Button(copied ? "已复制" : "复制邀请码", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    UIPasteboard.general.string = code
                    copied = true
                }
                .font(.subheadline.weight(.medium))
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 22)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

            ShareLink(item: "来「拍账」一起记账：\(ledger.name)\n邀请码 \(code)\n\(link)\n（没装 App 也能直接在网页上看账单）") {
                Label("发给同学", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(PrimaryButtonStyle())

            if let url = URL(string: link) {
                Link(destination: url) { Label("预览网页版账单", systemImage: "safari") }
                    .buttonStyle(SecondaryButtonStyle())
            }
            Text("同学加入后会被问“你是哪位成员”，选中自己就能看到自己的应收应付。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

// MARK: - 成员管理

struct MembersSheet: View {
    let ledger: Ledger
    let summary: LedgerSummary

    @Environment(AppServices.self) private var app
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var blockedMember: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(summary.members) { member in
                        MemberEditorRow(member: member, isMe: member.id == ledger.myMemberID) {
                            context.touch(member)
                            context.saveLogged("editMember")
                            app.sync.syncSoon(ledger.id)
                        }
                        .swipeActions(edge: .trailing) {
                            if member.id != ledger.myMemberID {
                                Button("移除", systemImage: "person.badge.minus", role: .destructive) { remove(member) }
                            }
                        }
                    }
                } footer: {
                    Text("填上每个人的 Zelle 账号（邮箱或手机号），结清时可以一键复制。")
                }
                Section("添加成员") {
                    HStack {
                        TextField("名字", text: $newName).submitLabel(.done).onSubmit(add)
                        Button("添加", action: add).disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                Section {
                    Button("我不是 \(summary.name(ledger.myMemberID ?? ""))，重新选择") {
                        ledger.myMemberID = nil
                        context.saveLogged("resetMe")
                        dismiss()
                    }
                    .font(.subheadline)
                }
            }
            .paperBackground()
            .navigationTitle("成员")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .alert("还不能移除", isPresented: Binding(get: { blockedMember != nil }, set: { if !$0 { blockedMember = nil } })) {
                Button("好") {}
            } message: {
                Text("\(blockedMember ?? "") 还有没结清的账，或者有账目记在 TA 名下。先结清或改掉这些账目。")
            }
        }
    }

    private func add() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        context.addMember(to: ledger, name: name)
        newName = ""
        app.sync.syncSoon(ledger.id)
    }

    private func remove(_ member: Member) {
        let involved = summary.expenses.contains { $0.payerID == member.id || $0.shares.contains { $0.memberID == member.id && $0.cents != 0 } }
        if involved {
            blockedMember = member.name
            return
        }
        context.remove(member)
        app.sync.syncSoon(ledger.id)
    }
}

private struct MemberEditorRow: View {
    @Bindable var member: Member
    let isMe: Bool
    let onCommit: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Avatar(name: member.name, colorIndex: member.colorIndex, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    TextField("名字", text: $member.name).font(.body.weight(.medium)).onSubmit(onCommit)
                    if isMe { Text("我").font(.caption).foregroundStyle(.secondary) }
                }
                TextField("Zelle 邮箱或手机号", text: $member.zelle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit(onCommit)
            }
        }
        .onChange(of: member.name) { _, _ in onCommit() }
        .onChange(of: member.zelle) { _, _ in onCommit() }
    }
}

// MARK: - 我是谁（加入别人的账本后）

struct WhoAmISheet: View {
    let ledger: Ledger
    let members: [Member]

    @Environment(AppServices.self) private var app
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(members) { member in
                        Button {
                            choose(member)
                        } label: {
                            HStack(spacing: 12) {
                                Avatar(name: member.name, colorIndex: member.colorIndex)
                                Text(member.name).foregroundStyle(Color.primary)
                                Spacer()
                                if member.name.caseInsensitiveCompare(app.profile.displayName) == .orderedSame {
                                    Text("可能是你").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .cardRow()
                    }
                } header: {
                    Text("你是「\(ledger.name)」里的哪一位？")
                }
                Section {
                    Button("我不在里面，以「\(app.profile.displayName)」加入", systemImage: "person.badge.plus") {
                        let member = context.addMember(to: ledger, name: app.profile.displayName, zelle: app.profile.zelleHandle)
                        choose(member)
                    }
                    .cardRow()
                }
            }
            .listStyle(.insetGrouped)
            .paperBackground()
            .navigationTitle("选择你自己")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("以后再说") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func choose(_ member: Member) {
        ledger.myMemberID = member.id
        // 顺手把自己的 Zelle 账号带进账本，别人结清时用得上
        if member.zelle.isEmpty, !app.profile.zelleHandle.isEmpty {
            member.zelle = app.profile.zelleHandle
            context.touch(member)
        }
        context.saveLogged("whoAmI")
        app.sync.syncSoon(ledger.id)
        dismiss()
    }
}

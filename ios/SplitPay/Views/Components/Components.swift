import SwiftUI

struct Avatar: View {
    let name: String
    let colorIndex: Int
    var size: CGFloat = 36
    /// 未选中时显示成空心
    var filled = true

    private var initial: String {
        name.trimmingCharacters(in: .whitespaces).first.map { String($0).uppercased() } ?? "?"
    }

    var body: some View {
        let color = Theme.memberColor(colorIndex)
        Text(initial)
            .font(.system(size: size * 0.44, weight: .semibold, design: .rounded))
            .foregroundStyle(filled ? Color.white : color)
            .frame(width: size, height: size)
            .background(filled ? color : color.opacity(0.12), in: Circle())
            .overlay(Circle().strokeBorder(color.opacity(filled ? 0 : 0.45), lineWidth: 1))
            .accessibilityHidden(true)
    }
}

/// 可点选的成员胶囊
struct MemberChip: View {
    let member: Member
    let selected: Bool
    var detail: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Avatar(name: member.name, colorIndex: member.colorIndex, size: 28, filled: selected)
                VStack(alignment: .leading, spacing: 0) {
                    Text(member.name).font(.subheadline.weight(.medium)).lineLimit(1)
                    if let detail {
                        Text(detail).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.leading, 5)
            .padding(.trailing, 12)
            .padding(.vertical, 5)
            .background(selected ? Theme.memberColor(member.colorIndex).opacity(0.14) : Color.clear, in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? Theme.memberColor(member.colorIndex).opacity(0.5) : Color.secondary.opacity(0.25), lineWidth: 1))
            .foregroundStyle(selected ? Color.primary : Color.secondary)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(member.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// 应收 / 应付 / 已结清
struct NetLabel: View {
    let cents: Int
    let currency: String
    var compact = false

    var body: some View {
        if cents == 0 {
            Text("已结清").font(compact ? .caption : .subheadline).foregroundStyle(.secondary)
        } else {
            VStack(alignment: .trailing, spacing: 1) {
                if !compact {
                    Text(cents > 0 ? "应收" : "应付").font(.caption2).foregroundStyle(.secondary)
                }
                Text(Money.format(abs(cents), currency: currency))
                    .font((compact ? Font.caption : Font.callout).weight(.semibold).monospacedDigit())
                    .foregroundStyle(cents > 0 ? Theme.positive : Theme.negative)
            }
        }
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .foregroundStyle(Theme.paper)
            .background(Color.accentColor.opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.35), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .foregroundStyle(Color.accentColor)
            // 先铺一层不透明的纸色：按钮浮在列表上方时不会透出后面的文字
            .background(Color.accentColor.opacity(configuration.isPressed ? 0.2 : 0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .background(Theme.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension View {
    /// 列表页统一的纸色背景
    func paperBackground() -> some View {
        scrollContentBackground(.hidden).background(Theme.paper.ignoresSafeArea())
    }

    func cardRow() -> some View {
        listRowBackground(Theme.card)
    }
}

/// 一行里放不下就换行的简单流式布局
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: proposal.width ?? rows.width, height: rows.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(width: bounds.width, subviews: subviews)
        for (index, origin) in result.origins.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (origins: [CGPoint], width: CGFloat, height: CGFloat) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxWidth: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            maxWidth = max(maxWidth, x - spacing)
        }
        return (origins, maxWidth, y + rowHeight)
    }
}

/// 金额输入框：文本 ↔ 分
struct CentsField: View {
    let placeholder: String
    @Binding var cents: Int
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $text)
            .keyboardType(.decimalPad)
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .focused($focused)
            .onAppear { text = cents == 0 ? "" : Money.plain(cents) }
            .onChange(of: text) { _, value in
                let parsed = Money.parse(value) ?? 0
                if parsed != cents { cents = parsed }
            }
            .onChange(of: cents) { _, value in
                if !focused { text = value == 0 ? "" : Money.plain(value) }
            }
    }
}

import SwiftUI

/// 快捷面板条目行组件，集成原生按键键帽与自适应选中态
struct QuickClipRow: View {
    let item: ClipItem
    let isSelected: Bool
    var shortcutIndex: Int? = nil
    var searchText: String = ""
    var compact: Bool = false
    /// 多选时这一行第几个粘贴（按勾选顺序）
    var pickNumber: Int? = nil

    @State private var isHovered = false
    @Environment(\.controlActiveState) private var controlActiveState

    var body: some View {
        let windowActive = controlActiveState != .inactive
        HStack(spacing: 0) {
            ClipRow(item: item, isSelected: isSelected, showGroupLabel: false, searchText: searchText, compact: compact)
            Spacer(minLength: 6)
            if let pickNumber {
                pickBadge(pickNumber)
                    .padding(.trailing, shortcutIndex == nil ? 0 : 6)
            }
            if let index = shortcutIndex {
                GlassKeyCap(text: "⌘\(index)", highlighted: isSelected)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, compact ? 3 : 5)
        .background(
            RoundedRectangle(cornerRadius: PasteMemoVisualStyle.rowRadius, style: .continuous)
                .fill(PasteMemoVisualStyle.rowSelectionFill(isSelected: isSelected, isHovered: isHovered, isWindowActive: windowActive))
                .overlay(
                    RoundedRectangle(cornerRadius: PasteMemoVisualStyle.rowRadius, style: .continuous)
                        .strokeBorder(PasteMemoVisualStyle.rowSelectionStroke(isSelected: isSelected, isWindowActive: windowActive), lineWidth: 0.75)
                )
        )
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.1)) {
                isHovered = hovering
            }
        }
    }

    private func pickBadge(_ number: Int) -> some View {
        Text("\(number)")
            .font(.system(size: 10, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(minWidth: 17, minHeight: 17)
            .background(Color.accentColor, in: Circle())
    }
}


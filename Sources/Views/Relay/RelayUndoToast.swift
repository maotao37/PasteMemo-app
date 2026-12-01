import SwiftUI

/// 接力窗口内嵌的"删除回流"提示 — 显示在 Hero 卡片上方的胶囊浮层，6 秒后自动消失或用户点击撤销后关闭
struct RelayUndoToast: View {
    let message: String
    let actionTitle: String
    let onAction: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(PasteMemoVisualStyle.success)
                .font(.system(size: 13, weight: .semibold))
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button(action: onAction) {
                Text(actionTitle)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3.5)
                    .background(Color.accentColor.opacity(colorScheme == .dark ? 0.18 : 0.12), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.24), lineWidth: 0.5))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .modifier(RefinedGlassSurface(shape: Capsule()))
        .padding(.horizontal, 10)
        .padding(.top, 8)
    }
}

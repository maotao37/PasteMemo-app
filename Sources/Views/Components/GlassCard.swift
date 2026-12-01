import SwiftUI

/// 精致半透明卡片容器，提供同心连续圆角、自适应材质与顶部受光微描边
struct GlassCard<Content: View>: View {
    var padding: CGFloat = 16
    var cornerRadius: CGFloat = PasteMemoVisualStyle.cardRadius
    let content: Content
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(
        padding: CGFloat = 16,
        cornerRadius: CGFloat = PasteMemoVisualStyle.cardRadius,
        @ViewBuilder content: () -> Content
    ) {
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.content = content()
    }

    var body: some View {
        let isDark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .padding(padding)
            .background {
                if reduceTransparency {
                    shape.fill(Color(nsColor: .controlBackgroundColor))
                } else {
                    shape.fill(.thinMaterial).opacity(isDark ? 0.65 : 0.78)
                }
            }
            .overlay(
                shape.strokeBorder(
                    PasteMemoVisualStyle.specularRimGradient(isDark: isDark),
                    lineWidth: 0.65
                )
            )
    }
}

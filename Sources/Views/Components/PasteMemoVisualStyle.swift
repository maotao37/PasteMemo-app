import SwiftUI

@MainActor
@Observable
final class ClipTypeColorStore {
    static let shared = ClipTypeColorStore()
    static let storageKey = "clipTypeColorOverrides"

    private let defaults: UserDefaults
    private var overrides: [String: String]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.overrides = defaults.dictionary(forKey: Self.storageKey) as? [String: String] ?? [:]
    }

    func hex(for type: ClipContentType) -> String {
        let canonical = type.colorConfigurationType
        return Self.normalizedHex(overrides[canonical.rawValue]) ?? canonical.defaultColorHex
    }

    func color(for type: ClipContentType) -> Color {
        Color.pasteMemo(hex: hex(for: type)) ?? .secondary
    }

    func setColor(_ color: Color, for type: ClipContentType) {
        guard let hex = color.pasteMemoHex else { return }
        setHex(hex, for: type)
    }

    func setHex(_ hex: String, for type: ClipContentType) {
        guard let hex = Self.normalizedHex(hex) else { return }
        let canonical = type.colorConfigurationType
        overrides[canonical.rawValue] = hex
        defaults.set(overrides, forKey: Self.storageKey)
    }

    func resetAll() {
        overrides.removeAll()
        defaults.removeObject(forKey: Self.storageKey)
    }

    nonisolated static func normalizedHex(_ value: String?) -> String? {
        guard let raw = value?.trimmingCharacters(in: CharacterSet.alphanumerics.inverted),
              raw.count == 6,
              UInt64(raw, radix: 16) != nil else { return nil }
        return "#" + raw.uppercased()
    }
}

/// 统一视觉设计规范，保持窗口与浮层的中性质感，语义色仅用于选中、分类标记与状态提示。
enum PasteMemoVisualStyle {
    static let ai = Color(nsColor: .systemPurple)
    static let otp = Color(nsColor: .systemGreen)
    static let pinned = Color(nsColor: .systemOrange)
    static let favorite = Color(nsColor: .systemYellow)
    static let sensitive = Color(nsColor: .systemOrange)
    static let success = Color(nsColor: .systemGreen)
    static let warning = Color(nsColor: .systemOrange)

    static let subtleFill = Color.primary.opacity(0.055)
    static let subtleStroke = Color.primary.opacity(0.08)
    static let selectedFill = Color.accentColor.opacity(0.14)
    static let selectedStroke = Color.accentColor.opacity(0.28)

    // MARK: - 同心连续圆角体系

    static let panelRadius: CGFloat = 16
    static let cardRadius: CGFloat = 12
    static let rowRadius: CGFloat = 9
    static let thumbRadius: CGFloat = 6.5
    static let pillRadius: CGFloat = 7
    static let keyCapRadius: CGFloat = 5.5

    // MARK: - 顶光镜面微描边与自适应选中态

    /// 生成顶部受光、底部收敛的镜面高光微描边渐变
    static func specularRimGradient(isDark: Bool, tint: Color? = nil) -> LinearGradient {
        if let tint {
            return LinearGradient(
                colors: [
                    tint.opacity(isDark ? 0.42 : 0.34),
                    tint.opacity(isDark ? 0.16 : 0.12)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        return LinearGradient(
            colors: [
                Color.white.opacity(isDark ? 0.22 : 0.70),
                Color.white.opacity(isDark ? 0.08 : 0.22),
                Color.black.opacity(isDark ? 0.24 : 0.07)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    /// 列表行自适应背景填充（兼容主焦点、失焦降饱和与悬停微反馈）
    static func rowSelectionFill(
        isSelected: Bool,
        isHovered: Bool = false,
        isWindowActive: Bool = true
    ) -> Color {
        if isSelected {
            return isWindowActive ? selectedFill : Color.primary.opacity(0.09)
        }
        return isHovered ? Color.primary.opacity(0.045) : Color.clear
    }

    /// 列表行自适应描边色
    static func rowSelectionStroke(
        isSelected: Bool,
        isWindowActive: Bool = true
    ) -> Color {
        guard isSelected else { return Color.clear }
        return isWindowActive ? selectedStroke : Color.primary.opacity(0.12)
    }
}

/// 统一玻璃表面修饰器：在支持原生动态玻璃的系统上启用 `.glassEffect`，
/// 并在降低透明度或旧版系统上平滑退回自适应半透明材质与顶光微描边。
struct RefinedGlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    var interactive: Bool = false
    var tint: Color? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @available(macOS 26.0, *)
    private var resolvedGlass: Glass {
        var g = Glass.regular
        if let tint { g = g.tint(tint) }
        if interactive { g = g.interactive() }
        return g
    }

    func body(content: Content) -> some View {
        if !reduceTransparency, #available(macOS 26.0, *) {
            content.glassEffect(resolvedGlass, in: shape)
        } else {
            let isDark = colorScheme == .dark
            content
                .background {
                    if reduceTransparency {
                        shape.fill(Color(nsColor: .controlBackgroundColor))
                    } else {
                        shape.fill(.regularMaterial)
                    }
                }
                .overlay(
                    shape.strokeBorder(
                        PasteMemoVisualStyle.specularRimGradient(isDark: isDark, tint: tint),
                        lineWidth: 0.65
                    )
                )
        }
    }
}

/// 全局统一键帽组件，收拢快捷面板、命令面板与模板页签的按键徽标样式
struct GlassKeyCap: View {
    let text: String
    var fontSize: CGFloat = 10
    var minSize: CGSize? = nil
    var highlighted: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        Text(text)
            .font(.system(size: fontSize, weight: .semibold, design: .rounded))
            .foregroundStyle(highlighted ? Color.accentColor : Color.secondary.opacity(0.9))
            .padding(.horizontal, minSize == nil ? 5.5 : 4)
            .padding(.vertical, minSize == nil ? 2 : 0)
            .frame(minWidth: minSize?.width, minHeight: minSize?.height)
            .background(
                RoundedRectangle(cornerRadius: PasteMemoVisualStyle.keyCapRadius, style: .continuous)
                    .fill(
                        highlighted
                            ? Color.accentColor.opacity(isDark ? 0.18 : 0.12)
                            : Color.primary.opacity(isDark ? 0.08 : 0.055)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: PasteMemoVisualStyle.keyCapRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(isDark ? 0.16 : 0.65),
                                Color.primary.opacity(isDark ? 0.10 : 0.08)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.5
                    )
            )
    }
}

extension Color {
    static func pasteMemo(hex: String?) -> Color? {
        guard let raw = hex?.trimmingCharacters(in: CharacterSet.alphanumerics.inverted),
              raw.count == 6,
              let value = UInt64(raw, radix: 16) else { return nil }
        return Color(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    @MainActor
    var pasteMemoHex: String? {
        guard let color = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        let red = Int((color.redComponent * 255).rounded())
        let green = Int((color.greenComponent * 255).rounded())
        let blue = Int((color.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", red, green, blue)
    }
}

import AppKit
import CoreGraphics
import Testing
@testable import PasteMemo

/// 贴边条卡片的文字规则、类型兜底色和标题带主色。
@Suite("Shelf card metrics")
struct ShelfCardMetricsTests {

    @Test("文字卡统一使用固定正文字号与行距，不区分长短文本")
    func uniformTextTypography() {
        #expect(ShelfCardText.fontSize == 13)
        #expect(ShelfCardText.lineSpacing == 3)
    }

    @Test("卡片统一尺寸：标题带 + 内容区正好是整张卡片的高度")
    func uniformCardLayout() {
        #expect(ShelfCardMetrics.headerHeight + ShelfCardMetrics.bodyHeight == ShelfCardMetrics.height)
        #expect(ShelfCardMetrics.previewHeight + ShelfCardMetrics.captionHeight == ShelfCardMetrics.bodyHeight)
    }

    @Test("类型颜色按类型分：同一类型同一种颜色，几种常用类型互不相同")
    func kindTonesByType() {
        #expect(ShelfCardKind.tone(for: .text) == .amber)
        #expect(ShelfCardKind.tone(for: .image) == .pink)
        #expect(ShelfCardKind.tone(for: .link) == .blue)
        #expect(ShelfCardKind.tone(for: .code) == .violet)
        #expect(ShelfCardKind.tone(for: .color) == .teal)
        #expect(ShelfCardKind.tone(for: .document) == ShelfCardKind.tone(for: .file))
    }

    @Test("主色收拢到明亮饱满且白字清晰可读的区间：太灰补饱和度、太暗提亮、亮黄按感知亮度压稳")
    @MainActor
    func vividClampsColor() {
        let dull = NSColor(srgbRed: 0.24, green: 0.27, blue: 0.30, alpha: 1)
        var saturation: CGFloat = 0, brightness: CGFloat = 0
        ShelfCardAccent.vivid(dull).getHue(nil, saturation: &saturation, brightness: &brightness, alpha: nil)
        #expect(saturation >= 0.78 - 0.001)
        #expect(brightness >= 0.76 - 0.001)

        // 亮黄在极高亮度下配白字对比度不足，应被按感知亮度温和压稳
        let brightYellow = NSColor(srgbRed: 1.0, green: 0.96, blue: 0.15, alpha: 1)
        let tunedYellow = ShelfCardAccent.vivid(brightYellow)
        #expect(ShelfCardAccent.perceivedLuminance(of: tunedYellow) <= ShelfCardAccent.maxPerceivedLuminance + 0.02)
    }

    @Test("纯色图标取得出主色，灰色图标取不出")
    @MainActor
    func dominantColorOfIcons() {
        #expect(ShelfCardAccent.dominantColor(of: Self.solidImage(.systemBlue)) != nil)
        #expect(ShelfCardAccent.dominantColor(of: Self.solidImage(.gray)) == nil)
    }

    @Test("白底彩色图标（如邮件/照片/日历）不再被白底稀释误杀，仍能准确取色")
    @MainActor
    func dominantColorSupportsWhiteBackgroundIcon() {
        let image = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            // 中央约 12% 面积的蓝色主体图形
            NSColor(srgbRed: 0.05, green: 0.52, blue: 0.98, alpha: 1).setFill()
            NSRect(x: 11, y: 11, width: 10, height: 10).fill()
            return true
        }
        let color = ShelfCardAccent.dominantColor(of: image)
        #expect(color != nil)
        if let srgb = color?.usingColorSpace(.sRGB) {
            #expect(srgb.blueComponent > srgb.redComponent)
        }
    }

    @Test("跨越 0/1 色相边界的正红图标合并计数，不发生色相偏移")
    @MainActor
    func dominantColorMergesRedAcrossHueWraparound() {
        let image = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
            NSColor(srgbRed: 0.95, green: 0.08, blue: 0.12, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: 16, height: 32).fill()
            NSColor(srgbRed: 0.95, green: 0.12, blue: 0.08, alpha: 1).setFill()
            NSRect(x: 16, y: 0, width: 16, height: 32).fill()
            return true
        }
        let color = ShelfCardAccent.dominantColor(of: image)?.usingColorSpace(.sRGB)
        #expect(color != nil)
        if let color {
            #expect(color.redComponent > 0.7)
            #expect(color.redComponent > color.greenComponent * 2)
            #expect(color.redComponent > color.blueComponent * 2)
        }
    }

    @Test("大面积深色主体不被边角小面积高饱和徽章反客为主")
    @MainActor
    func dominantColorPrefersBodyOverSmallAccentBadge() {
        let image = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
            // 主体为大面积深蓝
            NSColor(srgbRed: 0.10, green: 0.24, blue: 0.45, alpha: 1).setFill()
            rect.fill()
            // 右上角一小块极高饱和鲜红徽章
            NSColor(srgbRed: 1.0, green: 0.1, blue: 0.1, alpha: 1).setFill()
            NSRect(x: 23, y: 23, width: 6, height: 6).fill()
            return true
        }
        let color = ShelfCardAccent.dominantColor(of: image)?.usingColorSpace(.sRGB)
        #expect(color != nil)
        if let color {
            #expect(color.blueComponent > color.redComponent)
        }
    }

    @Test("贴边条 App 自定义颜色与着色模式正确持久化与重置")
    @MainActor
    func shelfAppColorStorePersistsAndResets() throws {
        let suiteName = "ShelfCardMetricsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ShelfAppColorStore(defaults: defaults)
        #expect(store.mode == .appIcon)
        #expect(store.entries.isEmpty)

        store.mode = .contentType
        store.setHex("#28c840", forBundleID: "com.apple.MobileSMS", appName: "Messages")
        #expect(store.hex(forBundleID: "com.apple.MobileSMS") == "#28C840")

        let reloaded = ShelfAppColorStore(defaults: defaults)
        #expect(reloaded.mode == .contentType)
        #expect(reloaded.hex(forBundleID: "com.apple.MobileSMS") == "#28C840")
        #expect(reloaded.entries.first?.name == "Messages")

        reloaded.removeOverride(forBundleID: "com.apple.MobileSMS")
        #expect(reloaded.entries.isEmpty)

        reloaded.setHex("#ff334b", forBundleID: "com.apple.Photos", appName: "Photos")
        reloaded.resetAppOverrides()
        #expect(reloaded.entries.isEmpty)
        #expect(reloaded.mode == .contentType)
    }

    private static func solidImage(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
            color.setFill()
            rect.fill()
            return true
        }
    }
}

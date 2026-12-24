import AppKit
import CoreGraphics
import Testing
@testable import PasteMemo

/// 贴边条卡片的文字规则、类型兜底色和标题带主色。
@Suite("Shelf card metrics")
struct ShelfCardMetricsTests {

    @Test("文字卡统一使用固定正文字号与行距，不区分长短文本")
    func uniformTextTypography() {
        #expect(ShelfCardText.fontSize == 12)
        #expect(ShelfCardText.lineSpacing == 2.5)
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

    @Test("主色收拢到高饱和饱满区间：太灰的补饱和度，太暗的提亮，过亮的压稳")
    @MainActor
    func vividClampsColor() {
        let dull = NSColor(deviceHue: 0.6, saturation: 0.2, brightness: 0.3, alpha: 1)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
        ShelfCardAccent.vivid(dull).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
        #expect(abs(hue - 0.6) < 0.01)
        #expect(saturation >= 0.80 - 0.001)
        #expect(brightness >= 0.78 - 0.001)

        let washed = NSColor(deviceHue: 0.1, saturation: 0.4, brightness: 1.0, alpha: 1)
        var washedSaturation: CGFloat = 0, washedBrightness: CGFloat = 0
        ShelfCardAccent.vivid(washed).getHue(nil, saturation: &washedSaturation, brightness: &washedBrightness, alpha: nil)
        #expect(washedSaturation >= 0.80 - 0.001)
        #expect(washedBrightness <= 0.88 + 0.001)
    }

    @Test("纯色图标取得出主色，灰色图标取不出")
    @MainActor
    func dominantColorOfIcons() {
        #expect(ShelfCardAccent.dominantColor(of: Self.solidImage(.systemBlue)) != nil)
        #expect(ShelfCardAccent.dominantColor(of: Self.solidImage(.gray)) == nil)
    }

    private static func solidImage(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
            color.setFill()
            rect.fill()
            return true
        }
    }
}

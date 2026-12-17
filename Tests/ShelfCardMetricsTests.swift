import AppKit
import CoreGraphics
import Testing
@testable import PasteMemo

/// 贴边条卡片的文字规则、类型兜底色和标题带主色。
@Suite("Shelf card metrics")
struct ShelfCardMetricsTests {

    @Test("一行 16 字以内算短文字，用大字号")
    func shortText() {
        #expect(ShelfCardText.isShort("ipcheck 1.2.3.4"))
        #expect(!ShelfCardText.isShort(String(repeating: "字", count: 17)))
    }

    @Test("带换行的不算短文字，哪怕字很少")
    func multilineIsNotShort() {
        #expect(!ShelfCardText.isShort("a\nb"))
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

    @Test("主色收拢到鲜明区间：太灰的补饱和度，太暗的提亮")
    @MainActor
    func vividClampsColor() {
        let dull = NSColor(deviceHue: 0.6, saturation: 0.2, brightness: 0.3, alpha: 1)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
        ShelfCardAccent.vivid(dull).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
        #expect(abs(hue - 0.6) < 0.01)
        #expect(saturation >= 0.62 - 0.001)
        #expect(brightness >= 0.78 - 0.001)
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

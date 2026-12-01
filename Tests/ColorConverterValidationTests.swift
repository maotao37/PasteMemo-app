//
//  ColorConverterValidationTests.swift
//  PasteMemoTests
//
//  Created by mao.tao on 2026/12/01.
//

import AppKit
import Testing
@testable import PasteMemo

@Suite("颜色解析边界与越界校验测试")
struct ColorConverterValidationTests {

    @Test("非法十六进制字符不会回退解析为纯黑")
    func invalidHexRejected() {
        #expect(ColorConverter.parse("#ZZZZZZ") == nil)
        #expect(ColorConverter.parse("#12GG56") == nil)
        #expect(ColorConverter.parse("#12345") == nil)
    }

    @Test("越界 RGB 与 HSL 分量安全钳位且不崩溃")
    func outOfRangeRgbAndHslClampedSafely() {
        #expect(ColorConverter.parse("rgb(300, 0, 0)")?.formatted(.rgb) == "rgb(255, 0, 0)")
        let rgba = ColorConverter.parse("rgba(10, 20, 30, 1.5)")
        #expect(rgba != nil)
        #expect(rgba?.a == 1)

        let hsl = ColorConverter.parse("hsl(400, 120%, 50%)")
        #expect(hsl != nil)
    }

    @Test("合法 Hex / RGB / HSL 解析成功")
    func validFormatsAccepted() {
        #expect(ColorConverter.parse("#1A2B3C")?.formatted(.hex) == "#1A2B3C")
        #expect(ColorConverter.parse("rgb(26, 43, 60)") != nil)
        #expect(ColorConverter.parse("hsl(210, 40%, 50%)") != nil)
    }
}

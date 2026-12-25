//
//  MemoryOptimizationTests.swift
//  PasteMemoTests
//
//  Created by mao.tao on 2026/12/25.
//

import AppKit
import Testing
@testable import PasteMemo

/// 内存优化回归测试：覆盖图像缓存分档与空闲回收、HighlightJSCore 闲置释放与重建、
/// 快捷面板休眠态以及 WebPreviewPool 懒创建与闲置释放。
@Suite("Memory optimization")
struct MemoryOptimizationTests {

    @Test("解码位图预算随物理内存自适应收紧，8 GB 设备总预算不超过 32 MB")
    func adaptiveImageCacheBudget() {
        let gib: UInt64 = 1024 * 1024 * 1024
        let budget8 = ImageCache.recommendedCacheBudget(physicalMemoryBytes: 8 * gib)
        let budget16 = ImageCache.recommendedCacheBudget(physicalMemoryBytes: 16 * gib)
        let budget32 = ImageCache.recommendedCacheBudget(physicalMemoryBytes: 32 * gib)

        #expect(budget8.thumbnailBytes + budget8.previewBytes <= 32 * 1024 * 1024)
        #expect(budget8.previewBytes < budget16.previewBytes)
        #expect(budget16.previewBytes < budget32.previewBytes)
    }

    @Test("空闲缓存瘦身清空大图预览并保留 36pt 轻量列表缩略图")
    func trimIdleCachesKeepsSmallThumbnailsAndEvictsPreviews() throws {
        let pngData = try Self.makePNGData(width: 600, height: 400)
        let key = "mem_test_\(UUID().uuidString)"

        let smallThumb = ImageCache.shared.thumbnail(for: pngData, key: key, size: 36)
        let largePreview = ImageCache.shared.preview(for: pngData, key: key, maxDimension: 260)

        #expect(smallThumb != nil)
        #expect(largePreview != nil)
        #expect(ImageCache.shared.cachedThumbnail(for: key, size: 36) != nil)
        #expect(ImageCache.shared.cachedPreview(for: key, maxDimension: 260) != nil)

        // 验证 ImageIO 直接采样已将小图逻辑尺寸限制在目标像素范围内（36 × 2 = 72）
        if let smallThumb {
            #expect(max(Int(smallThumb.size.width), Int(smallThumb.size.height)) <= 72)
        }

        ImageCache.shared.trimIdleCachesNow()

        #expect(ImageCache.shared.cachedPreview(for: key, maxDimension: 260) == nil)
        #expect(ImageCache.shared.cachedThumbnail(for: key, size: 36) != nil)
    }

    @Test("HighlightJSCore 空闲释放后销毁虚拟机，再次高亮可无缝重建")
    func highlightJSCoreIdleReleaseAndRebuild() async {
        let core = HighlightJSCore(
            jsSourceProvider: HighlightJSCore.loadBundledJSSource,
            idleReleaseInterval: 0.15
        )
        #expect(!core.hasActiveVM)

        let firstTokens = core.highlight("let answer = 42", language: "swift")
        #expect(!firstTokens.isEmpty)
        #expect(core.hasActiveVM)

        // 等待空闲超时自动释放 VM
        try? await Task.sleep(for: .milliseconds(350))
        #expect(!core.hasActiveVM)

        // 释放后再次请求应自动重建并返回一致结果
        let rebuiltTokens = core.highlight("let answer = 42", language: "swift")
        #expect(rebuiltTokens.map(\.text).joined() == "let answer = 42")
        #expect(core.hasActiveVM)

        core.releaseIdleResourcesNow()
        #expect(!core.hasActiveVM)
    }

    @Test("快捷面板布局状态支持进入与退出休眠态")
    @MainActor
    func quickPanelLayoutStateHibernationToggle() {
        let state = QuickPanelLayoutState(width: 750)
        #expect(!state.isHibernated)
        state.isHibernated = true
        #expect(state.isHibernated)
        state.isHibernated = false
        #expect(!state.isHibernated)
    }

    @Test("WebPreviewPool 脱离容器后可立即回收闲置 WKWebView")
    @MainActor
    func webPreviewPoolReleasesIdleWebView() {
        let pool = WebPreviewPool.shared
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))

        pool.attach(to: container)
        #expect(pool.hasActiveWebView)

        pool.detach(from: container)
        pool.releaseIdleWebViewNow()
        #expect(!pool.hasActiveWebView)
    }

    /// 生成指定像素尺寸的纯色 PNG 字节数据供解码测试使用
    private static func makePNGData(width: Int, height: Int) throws -> Data {
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: width,
                pixelsHigh: height,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .calibratedRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return try #require(rep.representation(using: .png, properties: [:]))
    }
}

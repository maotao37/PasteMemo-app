//
//  ShelfMorePopoverPanel.swift
//  PasteMemo
//
//  Created by mao.tao on 2026-12-17.
//

import AppKit
import SwiftUI

/// 贴边条右上角「更多」浮窗：融合预览开关、快捷键提示与设置入口，朝屏幕内侧独立展开，
/// 不占据贴边条自身与历史卡片的显示空间。
@MainActor
final class ShelfMorePopoverPanel {
    static let shared = ShelfMorePopoverPanel()

    private static let minWidth: CGFloat = 390
    private static let maxWidth: CGFloat = 560
    private static let maxHeight: CGFloat = 560
    private static let minHeight: CGFloat = 60
    /// 浮窗与贴边条边缘之间的空隙
    private static let gap: CGFloat = 10
    private static let cornerRadius: CGFloat = 14

    private var panel: NSPanel?
    private var shadowPanel: NSPanel?
    private var hosting: NSHostingView<AnyView>?
    private var onDismiss: (() -> Void)?
    private var localClickMonitor: Any?
    private var globalClickMonitor: Any?
    private var closedByClickAt: Date?

    /// 触发按钮在贴边条窗口里的位置（AppKit 坐标，原点左下）
    private var anchorInWindow: CGRect = .zero

    private init() {}

    var isVisible: Bool { panel?.isVisible == true }

    /// 判断浮窗是否刚刚因为点击外部区域而被关闭（用于防止点击右上角触发按钮时关闭后立刻重开）。
    var wasJustClosedByClick: Bool {
        guard let closedByClickAt else { return false }
        return Date().timeIntervalSince(closedByClickAt) < 0.35
    }

    func updateAnchor(buttonInWindow: CGRect) {
        self.anchorInWindow = buttonInWindow
    }

    func show<Content: View>(
        content: Content,
        parent: NSWindow,
        dock: ShelfPlacement.Dock,
        onDismiss: @escaping () -> Void
    ) {
        self.onDismiss = onDismiss

        let shelf = parent.frame
        let screen = NSScreen.screens.first { $0.frame.intersects(shelf) } ?? parent.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? shelf

        // 朝屏幕内侧方向计算剩余可用高度，防止超高溢出屏幕
        let room = dock == .bottom
            ? visible.maxY - shelf.maxY - Self.gap * 2
            : shelf.minY - visible.minY - Self.gap * 2
        let allowedMaxHeight = min(Self.maxHeight, max(Self.minHeight, room))
        let screenMaxWidth = max(240, visible.width - 24)
        let allowedMaxWidth = min(Self.maxWidth, screenMaxWidth)
        let allowedMinWidth = min(Self.minWidth, allowedMaxWidth)

        // 先测内容的自然理想宽度，让浮窗宽度根据内容自动适配（避免过窄挤乱或过宽空旷）
        let widthProbe = NSHostingView(rootView: AnyView(content.fixedSize()))
        widthProbe.sizingOptions = [.intrinsicContentSize]
        widthProbe.layoutSubtreeIfNeeded()
        let idealWidth = ceil(max(widthProbe.fittingSize.width, widthProbe.intrinsicContentSize.width))
        let width = min(allowedMaxWidth, max(allowedMinWidth, idealWidth)).rounded()

        // 锁死最终宽度后再测精确高度：SwiftUI 根视图收到确定宽度提案，测量结果与真实展示完全一致
        let sizedContent = AnyView(
            content
                .frame(width: width)
                .fixedSize(horizontal: false, vertical: true)
        )
        let heightProbe = NSHostingView(rootView: sizedContent)
        heightProbe.sizingOptions = [.intrinsicContentSize]
        heightProbe.frame = NSRect(x: 0, y: 0, width: width, height: 2000)
        heightProbe.layoutSubtreeIfNeeded()
        let naturalHeight = ceil(max(heightProbe.fittingSize.height, heightProbe.intrinsicContentSize.height))
        let needsScroll = naturalHeight > allowedMaxHeight
        let height = (needsScroll ? allowedMaxHeight : max(Self.minHeight, naturalHeight)).rounded()

        // 水平方向右边缘对齐右上角触发按钮（无按钮锚点时对齐贴边条右侧）
        let anchorScreenRight: CGFloat
        if anchorInWindow != .zero {
            anchorScreenRight = parent.convertToScreen(anchorInWindow).maxX
        } else {
            anchorScreenRight = shelf.maxX - 12
        }
        let x = min(max(anchorScreenRight - width, visible.minX + 12), visible.maxX - width - 12)
        let y = dock == .bottom ? shelf.maxY + Self.gap : shelf.minY - Self.gap - height
        let frame = NSRect(x: x.rounded(), y: y.rounded(), width: width, height: height)

        let panel = self.panel ?? makePanel()
        self.panel = panel
        let hosting = self.hosting ?? makeHosting(in: panel)
        self.hosting = hosting
        if needsScroll {
            hosting.rootView = AnyView(
                ScrollView(.vertical, showsIndicators: true) {
                    sizedContent
                }
                .frame(width: width, height: height)
            )
        } else {
            hosting.rootView = AnyView(
                sizedContent
                    .frame(width: width, height: height, alignment: .top)
            )
        }

        let shadowPanel = self.shadowPanel ?? DiffuseShadow.makePanel(level: parent.level + 1)
        self.shadowPanel = shadowPanel
        let shadowFrame = frame.insetBy(dx: -DiffuseShadow.pad, dy: -DiffuseShadow.pad)
        if shadowPanel.frame.size != shadowFrame.size {
            shadowPanel.contentView = DiffuseShadow.makeView(
                size: shadowFrame.size,
                cornerRadius: Self.cornerRadius,
                contactLineInDark: true
            )
        }
        shadowPanel.setFrame(shadowFrame, display: false)
        panel.setFrame(frame, display: true)
        hosting.frame = NSRect(origin: .zero, size: frame.size)
        hosting.layoutSubtreeIfNeeded()

        panel.level = parent.level + 1
        shadowPanel.level = parent.level + 1
        if shadowPanel.parent == nil { parent.addChildWindow(shadowPanel, ordered: .above) }
        if panel.parent == nil { parent.addChildWindow(panel, ordered: .above) }
        shadowPanel.orderFront(nil)
        panel.order(.above, relativeTo: shadowPanel.windowNumber)

        installClickMonitors()
    }

    func hide() {
        removeClickMonitors()
        onDismiss = nil
        guard let panel else { return }
        if panel.isVisible || panel.parent != nil {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        if let shadowPanel, shadowPanel.isVisible || shadowPanel.parent != nil {
            shadowPanel.parent?.removeChildWindow(shadowPanel)
            shadowPanel.orderOut(nil)
        }
    }

    private func installClickMonitors() {
        guard localClickMonitor == nil else { return }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let panel = self.panel else { return event }
            if event.window === panel { return event }
            self.closeForClickOutside()
            return event
        }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.closeForClickOutside()
            }
        }
    }

    private func removeClickMonitors() {
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        localClickMonitor = nil
        globalClickMonitor = nil
    }

    private func closeForClickOutside() {
        guard isVisible else { return }
        closedByClickAt = Date()
        let callback = onDismiss
        hide()
        callback?()
    }

    private func makePanel() -> NSPanel {
        let panel = MorePopoverPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let container = PanelHostView(frame: .zero)
        container.wantsLayer = true
        container.layer?.cornerRadius = Self.cornerRadius
        container.layer?.cornerCurve = .continuous
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 1
        container.autoresizingMask = [.width, .height]

        let blur = NSVisualEffectView(frame: .zero)
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.autoresizingMask = [.width, .height]
        container.addSubview(blur)

        let tint = PanelTintView(frame: .zero)
        tint.wantsLayer = true
        tint.autoresizingMask = [.width, .height]
        container.addSubview(tint)

        panel.contentView = container
        return panel
    }

    private func makeHosting(in panel: NSPanel) -> NSHostingView<AnyView> {
        let hosting = NSHostingView(rootView: AnyView(EmptyView()))
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        hosting.autoresizingMask = [.width, .height]
        if let container = panel.contentView {
            hosting.frame = container.bounds
            container.addSubview(hosting)
        }
        return hosting
    }
}

/// 浮窗不抢占键盘焦点：键盘导航、Paste 与 Esc 均留在主快捷面板中统一处理
private final class MorePopoverPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

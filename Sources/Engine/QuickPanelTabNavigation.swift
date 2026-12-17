//
//  QuickPanelTabNavigation.swift
//  PasteMemo
//
//  Created by mao.tao on 2026-12-17.
//

import AppKit
import ApplicationServices
import os

extension Notification.Name {
    /// 快捷面板持有焦点时按下 Cmd+Tab，通知视图向前切换分类标签
    static let quickPanelCmdTabBackward = Notification.Name("quickPanelCmdTabBackward")
}

/// 快捷面板分类标签导航的纯逻辑计算，不依赖窗口或视图状态，便于单元测试。
enum QuickPanelTabNavigation {
    /// 按方向步进切换分类标签；到达最前或最后一项时返回 nil（保持当前分类不动，不再循环）。
    static func steppedFilter<T: Equatable>(in items: [T], current: T, delta: Int) -> T? {
        guard !items.isEmpty, delta != 0 else { return nil }
        guard let idx = items.firstIndex(of: current) else {
            return delta > 0 ? items.first : items.last
        }
        let next = idx + delta
        guard next >= 0, next < items.count else { return nil }
        return items[next]
    }
}

/// 在快捷面板可见且持有键盘焦点时拦截 Cmd+Tab，避免系统应用切换器抢走焦点导致面板直接关闭。
/// 面板关闭或失去焦点时会立即停用事件钩子，不影响系统正常的 Cmd+Tab 切换应用。
final class QuickPanelCmdTabInterceptor: @unchecked Sendable {
    static let shared = QuickPanelCmdTabInterceptor()

    private struct State: Sendable {
        var isAccepting = false
        var swallowNextTabKeyUp = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    @MainActor private var tapPort: CFMachPort?
    @MainActor private var runLoopSource: CFRunLoopSource?

    private init() {}

    /// 根据面板当前是否可见且持有 key 焦点来启停 Cmd+Tab 拦截。
    @MainActor
    func setActive(_ active: Bool) {
        if active {
            ensureTapInstalledOnMainThread()
        }
        lock.withLock { state in
            state.isAccepting = active
            if !active { state.swallowNextTabKeyUp = false }
        }
        if let tapPort {
            CGEvent.tapEnable(tap: tapPort, enable: active)
        }
    }

    @MainActor
    private func ensureTapInstalledOnMainThread() {
        guard tapPort == nil else { return }
        // 仅在拥有辅助功能权限时创建事件监听，未授权时直接跳过以免触发额外系统弹窗
        guard AXIsProcessTrusted() else { return }

        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
            | CGEventMask(1 << CGEventType.keyUp.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: quickPanelCmdTabCallback,
            userInfo: refcon
        ) else {
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        self.tapPort = tap
        self.runLoopSource = source
    }

    fileprivate func handleEvent(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let shouldEnable = lock.withLock { $0.isAccepting }
            if shouldEnable {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let active = self.lock.withLock { $0.isAccepting }
                    if let tap = self.tapPort, active {
                        CGEvent.tapEnable(tap: tap, enable: true)
                    }
                }
            }
            return Unmanaged.passUnretained(event)
        }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        guard keyCode == 48 else {
            return Unmanaged.passUnretained(event)
        }

        if type == .keyUp {
            let shouldSwallow = lock.withLock { state -> Bool in
                guard state.swallowNextTabKeyUp else { return false }
                state.swallowNextTabKeyUp = false
                return true
            }
            return shouldSwallow ? nil : Unmanaged.passUnretained(event)
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        let flags = event.flags
        let hasCmd = flags.contains(.maskCommand)
        let hasDisallowedModifiers = flags.contains(.maskControl) || flags.contains(.maskAlternate)
        guard hasCmd, !hasDisallowedModifiers else {
            return Unmanaged.passUnretained(event)
        }

        let shouldSwallow = lock.withLock { state -> Bool in
            guard state.isAccepting else { return false }
            state.swallowNextTabKeyUp = true
            return true
        }
        guard shouldSwallow else {
            return Unmanaged.passUnretained(event)
        }

        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .quickPanelCmdTabBackward, object: nil)
        }
        return nil
    }
}

/// 独立文件作用域回调，避免 Swift 6 隐式注入主执行器检查导致运行时断言异常。
private nonisolated func quickPanelCmdTabCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let interceptor = Unmanaged<QuickPanelCmdTabInterceptor>.fromOpaque(refcon).takeUnretainedValue()
    return interceptor.handleEvent(proxy: proxy, type: type, event: event)
}

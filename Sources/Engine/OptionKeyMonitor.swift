import AppKit

@MainActor
@Observable
final class OptionKeyMonitor {
    static let shared = OptionKeyMonitor()
    var isOptionPressed = false
    private var resignObservers: [NSObjectProtocol] = []

    private init() {
        // 应用切至后台或窗口失去焦点时，本地事件监听器收不到修饰键抬起事件；
        // 主动复位状态，避免敏感内容遮罩在切回时仍处于暴露状态。
        let center = NotificationCenter.default
        let appObserver = center.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.isOptionPressed = false }
        }
        let windowObserver = center.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.isOptionPressed = false }
        }
        resignObservers = [appObserver, windowObserver]
    }
}

import CoreGraphics

/// 贴边条的摆放计算。纯逻辑，不碰窗口和 AX，方便单测。
///
/// 坐标一律是 AppKit 屏幕坐标：原点在主屏左下角，y 向上。
enum ShelfPlacement {
    enum Dock: Equatable {
        case top
        case bottom
    }

    /// 条的左右两边离屏幕可用区域的距离
    static let horizontalMargin: CGFloat = 14
    /// 条离所贴那条边（程序坞上沿 / 菜单栏下沿）的距离
    static let edgeGap: CGFloat = 12
    /// 贴边条顶栏高度
    static let headerHeight: CGFloat = 52
    /// 条的高度：顶栏 52 + 卡片区 256（上下留白 10 + 18，卡片 228）
    static let height: CGFloat = 308

    /// 输入位置离条的上沿不到这么远，也算会被挡住：光标贴着条边很难看清
    static let coverMargin: CGFloat = 24

    /// 决定贴哪条边。「自动」默认贴底；贴底会挡住输入位置时改贴顶。
    /// - Parameter anchor: 光标位置；读不到光标时是输入框中心或鼠标位置；全都没有时为 nil。
    static func dock(preference: QuickPanelShelfEdge, anchor: CGPoint?, visibleFrame: CGRect) -> Dock {
        switch preference {
        case .bottom:
            return .bottom
        case .top:
            return .top
        case .auto:
            guard let anchor else { return .bottom }
            let bottomFrame = frame(dock: .bottom, height: height, visibleFrame: visibleFrame)
            return anchor.y <= bottomFrame.maxY + coverMargin ? .top : .bottom
        }
    }

    /// 贴边条窗口的 frame：根据当前显示器的可用宽度自动适配（左右各保留 horizontalMargin）。
    static func frame(dock: Dock, height: CGFloat, visibleFrame: CGRect) -> CGRect {
        let width = max(0, (visibleFrame.width - horizontalMargin * 2).rounded())
        let x = (visibleFrame.midX - width / 2).rounded()
        let y: CGFloat = switch dock {
        case .bottom: visibleFrame.minY + edgeGap
        case .top: visibleFrame.maxY - edgeGap - height
        }
        return CGRect(x: x, y: y.rounded(), width: width, height: height)
    }
}

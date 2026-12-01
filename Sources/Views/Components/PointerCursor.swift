import SwiftUI
import AppKit

/// 为交互控件提供安全的手型指针样式，避免全局光标栈压入后在视图销毁时泄漏
struct PointerCursorModifier: ViewModifier {
    @State private var isPushed = false

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.pointerStyle(.link)
        } else {
            content
                .onHover { hovering in
                    if hovering {
                        guard !isPushed else { return }
                        NSCursor.pointingHand.push()
                        isPushed = true
                    } else if isPushed {
                        NSCursor.pop()
                        isPushed = false
                    }
                }
                .onDisappear {
                    if isPushed {
                        NSCursor.pop()
                        isPushed = false
                    }
                }
        }
    }
}

extension View {
    func pointerCursor() -> some View {
        modifier(PointerCursorModifier())
    }
}

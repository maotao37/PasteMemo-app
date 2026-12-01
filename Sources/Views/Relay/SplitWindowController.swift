import AppKit
import SwiftUI

private class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private struct SplitContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

/// 拆分面板玻璃染色层，跟随深浅色外观动态调整通透度
private final class SplitPanelTintView: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let base = NSColor.windowBackgroundColor
            let tuned = base.blended(withFraction: isDark ? 0.36 : 0.04, of: .black) ?? base
            layer?.backgroundColor = tuned.withAlphaComponent(isDark ? 0.62 : 0.72).cgColor
        }
    }
}

/// 拆分面板外框容器，提供 16pt 连续曲率圆角与自适应发丝描边
private final class SplitPanelHostView: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let border: NSColor = isDark
                ? .white.withAlphaComponent(0.14)
                : .black.withAlphaComponent(0.12)
            layer?.borderColor = border.cgColor
        }
    }
}

/// Singleton controller for the split-to-queue window.
/// All entry points (main window, quick panel, relay panel) call this.
@MainActor
final class SplitWindowController {

    static let shared = SplitWindowController()

    private var window: NSPanel?
    private var shadowPanel: NSPanel?
    private var hostingController: NSHostingController<AnyView>?
    private var keyMonitor: Any?

    private init() {}

    func show(text: String, onSplit: @escaping (RelayDelimiter) -> Void) {
        dismiss()

        let panel = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 320),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.becomesKeyOnlyIfNeeded = false
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // 使用 DiffuseShadow 承担散射阴影，避免浅色外观出现系统黑边线
        panel.hasShadow = false

        let content = SplitContentView(
            text: text,
            onSplit: { [weak self] delimiter in
                onSplit(delimiter)
                self?.dismiss()
            },
            onCancel: { [weak self] in
                self?.dismiss()
            },
            onHeightChange: { [weak self, weak panel] measuredHeight in
                guard let self, let panel, measuredHeight > 0 else { return }
                let newHeight = min(max(ceil(measuredHeight), 220), 500)
                var frame = panel.frame
                guard abs(frame.height - newHeight) > 1 else { return }
                frame.origin.y -= (newHeight - frame.height)
                frame.size.height = newHeight
                frame.size.width = 380
                panel.setFrame(frame, display: true)
                self.syncShadow(to: panel)
            }
        )

        // 不使用 .preferredContentSize，避免 macOS 26/27 约束传递重入崩溃
        let hosting = NSHostingController(rootView: AnyView(content))
        hosting.sizingOptions = []
        hostingController = hosting

        let container = SplitPanelHostView(frame: NSRect(x: 0, y: 0, width: 380, height: 320))
        container.wantsLayer = true
        container.layer?.cornerRadius = PasteMemoVisualStyle.panelRadius
        container.layer?.cornerCurve = .continuous
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 1

        let visualEffect = NSVisualEffectView(frame: container.bounds)
        visualEffect.material = .hudWindow
        visualEffect.blendingMode = .behindWindow
        visualEffect.state = .active
        visualEffect.autoresizingMask = [.width, .height]
        container.addSubview(visualEffect)

        let tintView = SplitPanelTintView(frame: container.bounds)
        tintView.wantsLayer = true
        tintView.autoresizingMask = [.width, .height]
        container.addSubview(tintView)

        let hostingView = hosting.view
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.topAnchor.constraint(equalTo: container.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            hostingView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])

        panel.contentView = container

        let shadow = DiffuseShadow.makePanel(level: panel.level)
        panel.addChildWindow(shadow, ordered: .below)
        self.shadowPanel = shadow

        panel.center()
        syncShadow(to: panel)
        panel.makeKeyAndOrderFront(nil)
        shadow.order(.below, relativeTo: panel.windowNumber)
        self.window = panel

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.window === panel, Int(event.keyCode) == 53 else { return event }
            self?.dismiss()
            return nil
        }
    }

    private func syncShadow(to panel: NSPanel) {
        guard let shadowPanel else { return }
        let shadowFrame = panel.frame.insetBy(dx: -DiffuseShadow.pad, dy: -DiffuseShadow.pad)
        shadowPanel.setFrame(shadowFrame, display: false)
        shadowPanel.contentView = DiffuseShadow.makeView(
            size: shadowFrame.size,
            cornerRadius: PasteMemoVisualStyle.panelRadius,
            contactLineInDark: true
        )
    }

    func dismiss() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let shadowPanel {
            window?.removeChildWindow(shadowPanel)
            shadowPanel.close()
            self.shadowPanel = nil
        }
        window?.close()
        window = nil
        hostingController = nil
    }
}

// MARK: - Split Content View

private struct SplitContentView: View {
    let text: String
    let onSplit: (RelayDelimiter) -> Void
    let onCancel: () -> Void
    let onHeightChange: (CGFloat) -> Void
    @State private var customDelimiter = ""
    @State private var selectedDelimiter: RelayDelimiter = .newline

    private var resolvedDelimiter: RelayDelimiter {
        if case .custom = selectedDelimiter { return .custom(customDelimiter) }
        return selectedDelimiter
    }

    private var canSplit: Bool {
        RelaySplitter.split(text, by: resolvedDelimiter) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("relay.split.title"))
                .font(.system(size: 15, weight: .semibold))

            // Preview box
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let parts = RelaySplitter.split(text, by: resolvedDelimiter) {
                        ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                            HStack(spacing: 6) {
                                Text("\(index + 1)")
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                                    .frame(width: 16, alignment: .trailing)
                                Text(part.replacingOccurrences(of: "\n", with: " ↵ "))
                                    .font(.system(size: 13))
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 3)
                            .padding(.horizontal, 8)
                        }
                    } else {
                        Text(text)
                            .font(.system(size: 13))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(8)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 200)
            .fixedSize(horizontal: false, vertical: true)
            .background(
                RoundedRectangle(cornerRadius: PasteMemoVisualStyle.cardRadius, style: .continuous)
                    .fill(Color.primary.opacity(0.055))
            )
            .overlay(
                RoundedRectangle(cornerRadius: PasteMemoVisualStyle.cardRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )

            // Delimiter picker
            HStack {
                Text(L10n.tr("relay.split.delimiter"))
                    .font(.system(size: 13))
                Picker("", selection: $selectedDelimiter) {
                    ForEach(RelaySplitter.PRESET_DELIMITERS, id: \.self) { d in
                        Text(L10n.tr(d.displayName)).tag(d)
                    }
                    Text(L10n.tr("relay.delimiter.custom")).tag(RelayDelimiter.custom(""))
                }
                .labelsHidden()
                .frame(width: 120)
            }

            if case .custom = selectedDelimiter {
                TextField(L10n.tr("relay.split.customPlaceholder"), text: $customDelimiter)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13))
            }

            if let parts = RelaySplitter.split(text, by: resolvedDelimiter) {
                Text(L10n.tr("relay.split.preview", parts.count))
                    .font(.system(size: 13))
                    .foregroundStyle(.green)
            } else {
                Text(L10n.tr("relay.split.noResult"))
                    .font(.system(size: 13))
                    .foregroundStyle(.red)
            }

            HStack {
                Button(L10n.tr("action.cancel")) { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(L10n.tr("relay.split.confirm")) { onSplit(resolvedDelimiter) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSplit)
            }
        }
        .padding(20)
        .frame(width: 380)
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: SplitContentHeightKey.self, value: geo.size.height)
            }
        )
        .onPreferenceChange(SplitContentHeightKey.self, perform: onHeightChange)
        .background(Color.clear)
    }
}

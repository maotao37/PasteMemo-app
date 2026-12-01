import AppKit
import SwiftData
import SwiftUI

/// 紧凑态永久可见的 Hero 分区：计数 + 规则 pill + 齿轮 / 当前内容 + 预览 diff /
/// 进度色块 / 上一条·跳过 / 循环·结束后自动退出 / 暂停·退出·清空退出 + 抽屉把手。
struct RelayHeroCard: View {
    @Bindable var manager: RelayManager
    let drawerOpen: Bool
    let onToggleDrawer: () -> Void
    @State private var showSettingsPopover = false
    @AppStorage("relayAutomationRuleId") private var settingAutomationRuleId = ""
    @AppStorage("relayPreviewEnabled") private var settingPreviewEnabled = false
    @AppStorage("relayLoopEnabled") private var settingLoopEnabled = false
    @Query(filter: #Predicate<AutomationRule> { $0.enabled == true })
    private var enabledRules: [AutomationRule]

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            topBar
            currentContent
            progressBar
            mainActions
            modeRow
            bottomBar
        }
    }

    // MARK: - Top bar (count + rule pill + settings)

    private var topBar: some View {
        HStack(spacing: 6) {
            Text(manager.progressText)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
            Spacer()
            if let rule = activeRule {
                rulePill(rule)
                Spacer()
            } else {
                Color.clear.frame(height: 16)
            }
            Button { showSettingsPopover.toggle() } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showSettingsPopover, arrowEdge: .top) {
                RelaySettingsPopover()
                    .modelContainer(PasteMemoApp.sharedModelContainer)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(WindowDragArea())
    }

    private var activeRule: AutomationRule? {
        guard !settingAutomationRuleId.isEmpty else { return nil }
        return enabledRules.first { $0.ruleID == settingAutomationRuleId }
    }

    private func rulePill(_ rule: AutomationRule) -> some View {
        HStack(spacing: 4) {
            Menu {
                ForEach(enabledRules) { r in
                    Button {
                        settingAutomationRuleId = r.ruleID
                    } label: {
                        if r.ruleID == settingAutomationRuleId {
                            Label(ruleDisplayName(r), systemImage: "checkmark")
                        } else {
                            Text(ruleDisplayName(r))
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "bolt.fill").font(.system(size: 10))
                    Text(ruleDisplayName(rule)).font(.system(size: 11))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if settingPreviewEnabled {
                        Text("· " + L10n.tr("relay.settings.preview"))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(Color.accentColor)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()

            Button {
                settingAutomationRuleId = ""
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color.accentColor.opacity(0.15), in: Capsule())
        .help(L10n.tr("relay.banner.clickToClear"))
        .contextMenu {
            ForEach(enabledRules) { r in
                Button {
                    settingAutomationRuleId = r.ruleID
                } label: {
                    if r.ruleID == settingAutomationRuleId {
                        Label(ruleDisplayName(r), systemImage: "checkmark")
                    } else {
                        Text(ruleDisplayName(r))
                    }
                }
            }
        }
    }

    // MARK: - Current content

    @ViewBuilder private var currentContent: some View {
        let isDark = colorScheme == .dark
        let cardShape = RoundedRectangle(cornerRadius: PasteMemoVisualStyle.cardRadius, style: .continuous)
        Group {
            if let item = manager.currentItem {
                VStack(alignment: .leading, spacing: 6) {
                    sourceBadge(for: item)
                    Text(item.isFile ? item.displayName : heroDisplayText(item.content))
                        .font(.system(size: 13.5))
                        .lineLimit(3)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
                    if let preview = previewDiff(for: item) {
                        Text("→ " + preview)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 5)
                            .padding(.horizontal, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.primary.opacity(0.05))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(Color.accentColor.opacity(0.22), lineWidth: 0.5)
                            )
                            .lineLimit(3)
                            .truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            } else {
                RelayEmptyState()
            }
        }
        .background(cardShape.fill(Color.primary.opacity(isDark ? 0.06 : 0.045)))
        .overlay(
            cardShape.strokeBorder(
                PasteMemoVisualStyle.specularRimGradient(isDark: isDark),
                lineWidth: 0.55
            )
        )
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    @ViewBuilder private func sourceBadge(for item: RelayItem) -> some View {
        if let bundleID = item.sourceAppBundleID,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            HStack(spacing: 5) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .frame(width: 11, height: 11)
                Text(FileManager.default.displayName(atPath: url.path))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func heroDisplayText(_ s: String) -> String {
        let cap = 2_000
        return s.count <= cap ? s : String(s.prefix(cap)) + "…"
    }

    private func previewDiff(for item: RelayItem) -> String? {
        guard let rule = activeRule, settingPreviewEnabled, item.contentKind == .text else { return nil }
        guard item.content.utf8.count <= 64 * 1024 else { return nil }
        guard RelayRuleResolver.matches(rule, item: item) else { return nil }
        let processed = AutomationEngine.apply(rule.actions, to: item.content)
        return processed == item.content ? nil : processed
    }

    // MARK: - Progress bar (color blocks)

    @ViewBuilder private var progressBar: some View {
        if !manager.items.isEmpty {
            HStack(spacing: 3) {
                ForEach(Array(manager.items.enumerated()), id: \.element.id) { _, item in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(color(for: item))
                        .frame(height: 3)
                        .help(item.isFile ? item.displayName : String(item.content.prefix(60)))
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
        }
    }

    private func color(for item: RelayItem) -> Color {
        switch item.state {
        case .done: return .green.opacity(0.5)
        case .current: return Color.accentColor
        case .skipped: return .secondary.opacity(0.5)
        case .pending: return .secondary.opacity(0.15)
        }
    }

    // MARK: - Main actions (prev / skip)

    @ViewBuilder private var mainActions: some View {
        HStack(spacing: 8) {
            Button { manager.rollback() } label: {
                Label(L10n.tr("relay.previous"), systemImage: "chevron.left")
                    .font(.system(size: 11))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.06), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(manager.currentIndex == 0)
            .opacity(manager.currentIndex == 0 ? 0.4 : 0.8)

            Spacer()

            Button { manager.skip() } label: {
                HStack(spacing: 3) {
                    Text(L10n.tr("relay.skip"))
                    Image(systemName: "chevron.right")
                }
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 5)
                .foregroundStyle(Color.accentColor)
                .background(Color.accentColor.opacity(0.2), in: Capsule())
                .overlay(Capsule().stroke(Color.accentColor.opacity(0.3), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(manager.isQueueExhausted)

            Button {
                manager.pasteAll()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: manager.isPastingAll ? "stop.fill" : "play.fill")
                    Text(manager.isPastingAll ? L10n.tr("relay.pasteAll.stop") : L10n.tr("relay.pasteAll"))
                }
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .foregroundStyle(manager.isPastingAll ? Color.red : .green)
                .background((manager.isPastingAll ? Color.red : .green).opacity(0.18), in: Capsule())
                .overlay(Capsule().stroke((manager.isPastingAll ? Color.red : .green).opacity(0.35), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(manager.isQueueExhausted && !manager.isPastingAll)
            .help(L10n.tr("relay.pasteAll.help"))
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    // MARK: - Mode row

    private var modeRow: some View {
        HStack(spacing: 8) {
            modePillButton(
                icon: "arrow.triangle.2.circlepath",
                title: L10n.tr("relay.loop"),
                isActive: settingLoopEnabled
            ) {
                settingLoopEnabled.toggle()
            }
            .help(L10n.tr("relay.loop"))

            modePillButton(
                icon: "checkmark.circle",
                title: L10n.tr("relay.autoExit.short"),
                isActive: manager.autoExitOnEmpty
            ) {
                manager.autoExitOnEmpty.toggle()
            }

            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func modePillButton(
        icon: String,
        title: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let isDark = colorScheme == .dark
        return Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: isActive ? .medium : .regular))
            }
            .foregroundStyle(isActive ? Color.accentColor : .secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                (isActive ? Color.accentColor.opacity(isDark ? 0.20 : 0.13) : Color.primary.opacity(0.05)),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    isActive ? Color.accentColor.opacity(0.28) : Color.primary.opacity(0.07),
                    lineWidth: 0.5
                )
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Bottom bar

    private var bottomBar: some View {
        HStack(spacing: 6) {
            pillButton(
                icon: manager.isPaused ? "play.fill" : "pause.fill",
                title: manager.isPaused ? L10n.tr("relay.resume") : L10n.tr("relay.pause"),
                tint: manager.isPaused ? PasteMemoVisualStyle.success : .secondary,
                emphasized: manager.isPaused
            ) {
                if manager.isPaused { manager.resume() } else { manager.pause() }
            }

            pillButton(icon: "rectangle.portrait.and.arrow.right", title: L10n.tr("relay.exit"), tint: .secondary) {
                manager.deactivate()
            }

            pillButton(icon: "trash", title: L10n.tr("relay.clearAndExit"), tint: .red.opacity(0.85)) {
                manager.deactivate(clearQueue: true)
            }
            .disabled(manager.items.isEmpty)

            Spacer()

            Button {
                onToggleDrawer()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: drawerOpen ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                    Text(drawerOpen ? L10n.tr("relay.collapse") : L10n.tr("relay.expand"))
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.055), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .help(drawerOpen ? L10n.tr("relay.collapse") : L10n.tr("relay.expand"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private func pillButton(
        icon: String,
        title: String,
        tint: Color,
        emphasized: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Image(systemName: icon).font(.system(size: 9.5, weight: .medium))
                Text(title).font(.system(size: 11, weight: emphasized ? .semibold : .regular))
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 8.5)
            .padding(.vertical, 4)
            .background(
                (emphasized ? tint.opacity(0.14) : Color.primary.opacity(0.05)),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    emphasized ? tint.opacity(0.25) : Color.primary.opacity(0.07),
                    lineWidth: 0.5
                )
            )
        }
        .buttonStyle(.plain)
    }

    private func ruleDisplayName(_ rule: AutomationRule) -> String {
        let translated = L10n.tr(rule.name)
        return translated == rule.name && rule.name.hasPrefix("automation.") ? rule.name : translated
    }
}

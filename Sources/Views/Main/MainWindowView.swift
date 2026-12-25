import SwiftUI
import SwiftData
import AppKit

enum SidebarFilter: Equatable {
    case all
    case pinned
    case favorite
    case sensitive
    case aiAgent
    /// 短信验证码。同 `.aiAgent`，是一条独立筛选维度而不是内容类型。
    case sms
    case type(ClipContentType)
    case app(String)
    case group(String)

    @MainActor
    var title: String {
        switch self {
        case .all: return L10n.tr("filter.all")
        case .pinned: return L10n.tr("filter.pinned")
        case .favorite: return L10n.tr("filter.favorites")
        case .sensitive: return L10n.tr("filter.sensitive")
        case .aiAgent: return L10n.tr("filter.aiAgent")
        case .sms: return L10n.tr("filter.sms")
        case .type(let t): return t.label
        case .app(let name): return name.isEmpty ? L10n.tr("filter.other") : name
        case .group(let name): return name
        }
    }
}

struct MainWindowView: View {
    @EnvironmentObject var clipboardManager: ClipboardManager
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var controlActiveState
    @State private var saveAsTemplateDraft: SaveAsTemplateDraft?
    @State private var store = ClipItemStore()
    @State private var searchText = ""
    @State private var selectedFilter: SidebarFilter = .all
    @State private var selectedItems: Set<ClipItem.ID> = []
    @State private var typeOrder: [ClipContentType] = ClipContentType.visibleCases
    @State private var typeColors = ClipTypeColorStore.shared
    @State private var draggingType: ClipContentType?
    @State private var draggingGroup: String?

    private var selectedItem: ClipItem? {
        guard selectedItems.count == 1, let id = selectedItems.first else { return nil }
        return store.items.first { $0.persistentModelID == id }
    }
    // 诊断(issue #66):随主窗口一起存活/销毁,deinit 即视图被拆。
    @StateObject private var lifecycleProbe = WindowLifecycleProbe("MainWindow")
    @State private var showDeleteConfirm = false
    @State private var isClearing = false
    @State private var clearTitle = ""
    @State private var clearProgress: Double = 0
    @State private var clearProgressText = ""
    @State private var keyMonitor: Any?
    @State private var flagsMonitor: Any?
    @State private var scrollTarget: ClipItem.ID?
    @State private var showCommandPalette = false
    @State private var cachedGroupedItems: [GroupedItem<ClipItem>] = []
    @State private var cachedHistoryRows: [ClipHistoryListBuilder.Row] = []
    @State private var cachedHistoryRowIndexByID: [PersistentIdentifier: Int] = [:]
    @State private var cachedHistoryItemMap: [PersistentIdentifier: ClipItem] = [:]
    @State private var cachedVisualOrderedItems: [ClipItem] = []
    @AppStorage("hideDockIcon") private var hideDockIcon = false
    @AppStorage("alwaysOnTop") private var alwaysOnTop = false

    private var sourceApps: [String] { store.sourceApps }

    private func bundleIDForApp(_ appName: String) -> String? {
        store.sourceAppBundleIDs[appName]
    }

    private var filteredItems: [ClipItem] { store.items.filter { !$0.isDeleted } }

    private func rebuildHistoryCache() {
        // 主界面滚动时如果每次 body 重算都重新分组/建索引，会比 quick panel 明显更卡。
        // 这里把历史列表需要的派生数据一次性缓存，后续滚动只读缓存结果。
        cachedGroupedItems = groupItemsByTime(filteredItems)
        cachedHistoryRows = ClipHistoryListBuilder.makeRows(from: cachedGroupedItems)
        cachedHistoryRowIndexByID = ClipHistoryListBuilder.rowIndexByItemID(rows: cachedHistoryRows)
        cachedVisualOrderedItems = cachedGroupedItems.flatMap(\.items)
        cachedHistoryItemMap = Dictionary(cachedVisualOrderedItems.map { ($0.persistentModelID, $0) }, uniquingKeysWith: { _, last in last })
    }

    var body: some View {
        NavigationSplitView {
            sidebar
        } content: {
            clipListView
        } detail: {
            detailView
        }
        .searchable(text: $searchText, prompt: L10n.tr("search.placeholder"))
        .onChange(of: selectedFilter) {
            selectedItems.removeAll()
            selectionAnchor = nil
            syncStoreFilter()
        }
        .onChange(of: searchText) {
            selectedItems.removeAll()
            selectionAnchor = nil
            store.searchText = searchText
        }
        .onChange(of: store.items) {
            rebuildHistoryCache()
        }
        .onChange(of: showCommandPalette) {
            syncMainCommandPalettePanel()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("clearSelection"))) { _ in
            selectedItems.removeAll()
            selectionAnchor = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("deleteSelectedFromDetail"))) { _ in
            deleteSelectedItems()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("copyItemFromDetail"))) { _ in
            ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("action.copied"), icon: .success))
        }
        .onAppear {
            ImageCache.shared.cancelIdleMemoryTrim()
            store.sortPinnedFirst = true
            store.isActive = true
            store.configure(modelContext: modelContext)
            rebuildHistoryCache()
            if alwaysOnTop {
                DispatchQueue.main.async {
                    for window in NSApp.windows where window.canBecomeMain {
                        window.level = .floating
                    }
                }
            }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard let window = event.window, window.canBecomeMain,
                      !HotkeyManager.shared.isQuickPanelVisible else { return event }

                let firstResponder = window.firstResponder
                let isSearchFieldEditing: Bool = {
                    guard let textView = firstResponder as? NSTextView else { return false }
                    return textView.delegate is NSSearchField || textView.delegate is NSTextField
                }()

                // 仅当真正处于非搜索框的可编辑文本控件（如详情正文编辑器）时放行方向键，避免搜索框持焦时阻断列表导航
                let isEditableTextViewActive: Bool = {
                    guard let textView = firstResponder as? NSTextView else { return false }
                    return textView.isEditable && !isSearchFieldEditing
                }()

                // 命令面板激活时响应 ⌘K 与 Esc 关闭，其余按键交给命令面板自身监听器
                if showCommandPalette {
                    if event.keyCode == 53 || (event.keyCode == 40 && event.modifierFlags.contains(.command)) {
                        showCommandPalette = false
                        return nil
                    }
                    return event
                }

                // Arrow Down (125) / Arrow Up (126): list navigation
                if event.keyCode == 125 || event.keyCode == 126, !isEditableTextViewActive {
                    let direction: MoveDirection = event.keyCode == 125 ? .down : .up
                    let hasShift = event.modifierFlags.contains(.shift)
                    moveSelection(direction: direction, extendSelection: hasShift)
                    return nil
                }

                // Check if any text/web view has selected text
                let hasTextSelection: Bool = {
                    guard let r = firstResponder else { return false }
                    if let textView = r as? NSTextView {
                        return textView.selectedRange().length > 0
                    }
                    // WebView: assume it has selection if focused (can't easily check)
                    let className = String(describing: type(of: r))
                    if className.contains("Web") || className.contains("WK") { return true }
                    return false
                }()

                // Cmd+C: copy selected text if any, otherwise copy whole item
                if event.keyCode == 8, event.modifierFlags.contains(.command) {
                    if hasTextSelection { return event }  // let system handle
                    guard !isSearchFieldEditing, !selectedItems.isEmpty else { return event }
                    if selectedItems.count > 1 {
                        copySelectedToClipboard()
                    } else if let item = store.items.first(where: { selectedItems.contains($0.persistentModelID) }) {
                        copyToClipboard(item)
                    }
                    return nil
                }

                // Cmd+F: focus search field
                if event.keyCode == 3, event.modifierFlags.contains(.command) {
                    if let themeFrame = window.contentView?.superview,
                       let searchField = themeFrame.findSubview(ofType: NSSearchField.self) {
                        window.makeFirstResponder(searchField)
                    }
                    return nil
                }

                // Cmd+K: command palette
                if event.keyCode == 40, event.modifierFlags.contains(.command), !selectedItems.isEmpty {
                    showCommandPalette.toggle()
                    return nil
                }

                guard !isSearchFieldEditing, !isEditableTextViewActive else { return event }

                // Delete key
                if event.keyCode == 51, !selectedItems.isEmpty {
                    deleteSelectedItems()
                    return nil
                }
                // Space: Quick Look
                if event.keyCode == 49, selectedItems.count == 1,
                   let item = store.items.first(where: { selectedItems.contains($0.persistentModelID) }) {
                    QuickLookHelper.shared.toggle(item: item)
                    return nil
                }
                // Cmd+A: select all
                if event.keyCode == 0, event.modifierFlags.contains(.command) {
                    selectedItems = Set(filteredItems.map(\.persistentModelID))
                    return nil
                }
                // Return / ⌘Return: 复制选中条目（⌘Return 仅复制纯文本）
                if event.keyCode == 36 || event.keyCode == 76, !selectedItems.isEmpty {
                    let hasCmd = event.modifierFlags.contains(.command)
                    if selectedItems.count > 1 {
                        copySelectedToClipboard()
                    } else if let item = store.items.first(where: { selectedItems.contains($0.persistentModelID) }) {
                        if hasCmd {
                            writeGeneratedTextToPasteboard(item.content)
                        } else {
                            copyToClipboard(item)
                        }
                    }
                    return nil
                }
                // Cmd+E: 进入详情文本编辑模式
                if event.keyCode == 14, event.modifierFlags.contains(.command), selectedItems.count == 1 {
                    NotificationCenter.default.post(name: Notification.Name("pasteMemoToggleDetailEdit"), object: nil)
                    return nil
                }
                // Cmd+O: 打开链接或在 Finder 中定位文件
                if event.keyCode == 31, event.modifierFlags.contains(.command), selectedItems.count == 1,
                   let item = store.items.first(where: { selectedItems.contains($0.persistentModelID) }) {
                    if let link = TextEntityExtractor.openableLink(for: item)?.url,
                       let url = URL.fromLinkString(link) {
                        NSWorkspace.shared.open(url)
                    } else if let path = item.revealableFinderPath {
                        NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "")
                    } else if item.contentType.isFileBased,
                              let first = item.content.components(separatedBy: "\n").first(where: { !$0.isEmpty }) {
                        NSWorkspace.shared.selectFile(first, inFileViewerRootedAtPath: "")
                    }
                    return nil
                }
                return event
            }
            flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
                guard let window = event.window, window.canBecomeMain,
                      !HotkeyManager.shared.isQuickPanelVisible else { return event }
                OptionKeyMonitor.shared.isOptionPressed = event.modifierFlags.contains(.option)
                return event
            }
        }
        .onDisappear {
            if let monitor = keyMonitor {
                NSEvent.removeMonitor(monitor)
                keyMonitor = nil
            }
            if let monitor = flagsMonitor {
                NSEvent.removeMonitor(monitor)
                flagsMonitor = nil
            }
            OptionKeyMonitor.shared.isOptionPressed = false
            CommandPalettePanel.shared.hide()
            // 关闭主窗口时先归还已释放脏页，并在后台静默一段时间后主动回收大图预览缓存
            ImageCache.shared.reclaimFreedMemory()
            ImageCache.shared.scheduleIdleMemoryTrim(delaySeconds: 12) {
                await MainActor.run {
                    !QuickPanelWindowController.shared.isVisible
                        && WindowManager.shared.window(for: "main")?.isVisible != true
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button { clipboardManager.togglePause() } label: {
                    Label(
                        clipboardManager.isPaused ? L10n.tr("menu.resume") : L10n.tr("menu.pause"),
                        systemImage: clipboardManager.isPaused ? "play.circle" : "pause.circle"
                    )
                }
                .help(clipboardManager.isPaused ? L10n.tr("menu.resume") : L10n.tr("menu.pause"))
                .disabled(RelayManager.shared.isActive)
            }
            ToolbarItem(placement: .automatic) {
                Menu {
                    QuickTemplateMenuContent()
                } label: {
                    Label(L10n.tr("settings.templates"), systemImage: "text.badge.plus")
                }
                .help(L10n.tr("settings.templates"))
            }
            ToolbarItem(placement: .automatic) {
                Button {
                    if RelayManager.shared.isActive {
                        RelayManager.shared.deactivate()
                    } else {
                        RelayManager.shared.activate()
                    }
                } label: {
                    Label(
                        RelayManager.shared.isActive ? L10n.tr("relay.exitRelay") : L10n.tr("relay.startRelay"),
                        systemImage: "arrow.right.arrow.left"
                    )
                }
                .help(RelayManager.shared.isActive ? L10n.tr("relay.exitRelay") : L10n.tr("relay.startRelay"))
            }
            ToolbarItem(placement: .automatic) {
                Button {
                    AppAction.shared.openSettings?()
                } label: {
                    Label(L10n.tr("menu.settings"), systemImage: "gearshape")
                }
            }
            ToolbarItem(placement: .destructiveAction) {
                Button { showDeleteConfirm = true } label: {
                    Label(L10n.tr("action.clearAll"), systemImage: "trash")
                }
            }
        }
        .overlay {
        }
        .localized()
        .sheet(isPresented: $isClearing) {
            VStack(spacing: 16) {
                Text(clearTitle)
                    .font(.headline)
                ProgressView(value: clearProgress, total: 1.0)
                    .progressViewStyle(.linear)
                Text(clearProgressText)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .padding(30)
            .frame(width: 300)
            .interactiveDismissDisabled()
        }
        .sheet(item: $saveAsTemplateDraft) { draft in
            SaveAsTemplateSheet(draft: draft)
        }
        .alert(L10n.tr("action.clearAll"), isPresented: $showDeleteConfirm) {
            Button(L10n.tr("action.delete"), role: .destructive) {
                let descriptor = FetchDescriptor<ClipItem>(
                    predicate: #Predicate { !$0.isPinned }
                )
                if let items = try? modelContext.fetch(descriptor) {
                    let preserved = SmartGroupRetention.preservedGroupNames(in: modelContext)
                    let deletable = SmartGroupRetention.filterDeletableItems(items, preservedGroupNames: preserved)
                    runBulkClear(title: L10n.tr("action.clearAll"), items: deletable)
                }
            }
            Button(L10n.tr("action.cancel"), role: .cancel) {}
        } message: {
            Text(L10n.tr("action.clearConfirm"))
        }
    }

    // MARK: - Sidebar

    private func syncStoreFilter() {
        store.pinnedOnly = false
        store.favoriteOnly = false
        store.sensitiveOnly = false
        store.aiAgentOnly = false
        store.smsOnly = false
        store.filterType = nil
        store.sourceApp = nil
        store.groupName = nil
        store.smartGroupFilter = nil
        switch selectedFilter {
        case .all: break
        case .pinned: store.pinnedOnly = true
        case .favorite: store.favoriteOnly = true
        case .sensitive: store.sensitiveOnly = true
        case .aiAgent: store.aiAgentOnly = true
        case .sms: store.smsOnly = true
        case .type(let t): store.filterType = t
        case .app(let name):
            store.sourceApp = name.isEmpty ? .unknown : .named(name)
        case .group(let name):
            if let group = store.sidebarCounts.byGroup.first(where: { $0.name == name }),
               let smartFilter = group.smartFilter {
                store.smartGroupFilter = smartFilter
            } else {
                store.groupName = name
            }
        }
        store.applyFilters()
    }

    private var sidebar: some View {
        List {
            Section {
                sidebarRow(L10n.tr("filter.all"), icon: "tray.full", badge: store.sidebarCounts.all, isActive: selectedFilter == .all) {
                    selectedFilter = .all
                }

                let pinCount = store.sidebarCounts.pinned
                if pinCount > 0 {
                    sidebarRow(L10n.tr("filter.pinned"), icon: "pin", badge: pinCount, iconColor: PasteMemoVisualStyle.pinned, isActive: selectedFilter == .pinned) {
                        selectedFilter = .pinned
                    }
                }

                let favoriteCount = store.sidebarCounts.favorites
                if favoriteCount > 0 {
                    sidebarRow(L10n.tr("filter.favorites"), icon: "star.fill", badge: favoriteCount, iconColor: PasteMemoVisualStyle.favorite, isActive: selectedFilter == .favorite) {
                        selectedFilter = .favorite
                    }
                }

                let aiAgentCount = store.sidebarCounts.aiAgent
                if aiAgentCount > 0 {
                    sidebarRow(L10n.tr("filter.aiAgent"), icon: "sparkles", badge: aiAgentCount, isActive: selectedFilter == .aiAgent) {
                        selectedFilter = .aiAgent
                    }
                }

                let smsCount = store.sidebarCounts.sms
                if smsCount > 0 {
                    sidebarRow(L10n.tr("filter.sms"), icon: "message", badge: smsCount, isActive: selectedFilter == .sms) {
                        selectedFilter = .sms
                    }
                }

                let sensitiveCount = store.sidebarCounts.sensitive
                if sensitiveCount > 0 {
                    sidebarRow(L10n.tr("filter.sensitive"), icon: "lock.shield", badge: sensitiveCount, isActive: selectedFilter == .sensitive) {
                        selectedFilter = .sensitive
                    }
                }

                ForEach(store.sidebarCounts.byGroup.filter(\.isQuickAccess), id: \.name) { group in
                    groupSidebarEntry(group)
                }
            }

            Section(L10n.tr("filter.types")) {
                ForEach(typeOrder, id: \.self) { type in
                    let count = store.sidebarCounts.byType[type] ?? 0
                    if count > 0 {
                        sidebarRow(
                            type.label,
                            icon: type.icon,
                            badge: count,
                            colorHex: typeColors.hex(for: type),
                            isActive: selectedFilter == .type(type)
                        ) {
                            selectedFilter = .type(type)
                        }
                        .nativeContextMenuMonitor {
                            [.item(L10n.tr("action.clearScope.type"), destructive: true) { clearItems(inScope: .type(type)) }]
                        }
                        .onDrag {
                            draggingType = type
                            return NSItemProvider(object: type.rawValue as NSString)
                        }
                        .onDrop(of: [.text], delegate: TypeDropDelegate(
                            target: type,
                            dragging: $draggingType,
                            types: $typeOrder
                        ))
                    }
                }
            }

            let regularGroups = store.sidebarCounts.byGroup.filter { !$0.isQuickAccess }
            Section {
                ForEach(regularGroups, id: \.name) { group in
                    groupSidebarEntry(group)
                }
            } header: {
                HStack(spacing: 4) {
                    Text(L10n.tr("filter.groups"))
                    Spacer()
                    Menu {
                        Button(L10n.tr("action.newGroup")) {
                            AppMenuActions.showNewGroupAlert()
                        }
                        Button(L10n.tr("action.newSmartGroup")) {
                            AppMenuActions.showNewSmartGroupAlert()
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .pointerCursor()
                }
            }

            Section(L10n.tr("filter.apps")) {
                ForEach(sourceApps, id: \.self) { appName in
                    let isUnknown = appName.isEmpty
                    let count = store.sidebarCounts.byApp[isUnknown ? nil : appName] ?? 0
                    let displayName = isUnknown ? L10n.tr("filter.other") : appName
                    appSidebarRow(displayName, badge: count, isActive: selectedFilter == .app(appName)) {
                        selectedFilter = .app(appName)
                    }
                    .nativeContextMenuMonitor {
                        [.item(L10n.tr("action.clearScope.app"), destructive: true) { clearItems(inScope: .app(appName)) }]
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 160, ideal: 180, max: 220)
    }

    private func groupSidebarEntry(_ group: ClipItemStore.SidebarGroup) -> some View {
        sidebarRow(
            group.name,
            icon: group.icon,
            badge: group.count,
            colorHex: group.color,
            showsPreservedBadge: group.preservesItems,
            showsSmartBadge: group.isSmart,
            isActive: selectedFilter == .group(group.name)
        ) {
            selectedFilter = .group(group.name)
        }
        .contextMenu {
            Button(L10n.tr("action.editGroup")) { editGroup(name: group.name) }
            Divider()
            if !group.isSmart {
                Button(L10n.tr("action.clearScope.group"), role: .destructive) {
                    clearItems(inScope: .group(group.name))
                }
                .disabled(group.preservesItems)
            }
            Button(L10n.tr("action.deleteGroup"), role: .destructive) {
                confirmDeleteGroup(group)
            }
        }
        .onDrag {
            draggingGroup = group.name
            return NSItemProvider(object: group.name as NSString)
        }
        .onDrop(of: [.text], delegate: GroupDropDelegate(
            target: group.name,
            dragging: $draggingGroup,
            store: store,
            modelContext: modelContext
        ))
    }

    private func confirmDeleteGroup(_ group: ClipItemStore.SidebarGroup) {
        let alert = NSAlert()
        alert.messageText = L10n.tr("action.deleteGroup")
        alert.informativeText = L10n.tr("action.deleteGroupConfirm", group.name)
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.tr("action.delete"))
        alert.addButton(withTitle: L10n.tr("action.cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if selectedFilter == .group(group.name) { selectedFilter = .all }
        AppMenuActions.deleteGroup(name: group.name, context: modelContext)
    }

    private func appSidebarRow(_ appName: String, badge: Int = 0, isActive: Bool, action: @escaping () -> Void) -> some View {
        let activeText = isActive && controlActiveState == .key
        return HStack(spacing: 8) {
            if let icon = appIcon(forBundleID: bundleIDForApp(appName), name: appName) {
                Image(nsImage: icon)
                    .renderingMode(.original)
                    .resizable()
                    .frame(width: 16, height: 16)
            } else {
                Image(systemName: "app")
                    .font(.system(size: 13))
                    .foregroundStyle(activeText ? Color.white : Color.secondary)
                    .frame(width: 16)
            }
            Text(appName)
                .font(.system(size: 13, weight: isActive ? .medium : .regular))
                .foregroundStyle(activeText ? Color.white : Color.primary)
            Spacer()
            if badge > 0 {
                Text("\(badge)")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded).monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .foregroundStyle(activeText ? Color.white : Color.secondary)
                    .background(
                        activeText
                            ? Color.white.opacity(0.24)
                            : Color.primary.opacity(0.06),
                        in: Capsule()
                    )
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .listRowInsets(EdgeInsets(top: 1, leading: 6, bottom: 1, trailing: 6))
        .listRowBackground(SidebarRowBackground(isActive: isActive))
    }

    private func sidebarRow(
        _ title: String,
        icon: String,
        badge: Int = 0,
        colorHex: String? = nil,
        iconColor: Color? = nil,
        showsPreservedBadge: Bool = false,
        showsSmartBadge: Bool = false,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let activeText = isActive && controlActiveState == .key
        let resolvedIconColor = iconColor ?? Color.pasteMemo(hex: colorHex) ?? Color.secondary
        return HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundStyle(activeText ? Color.white : resolvedIconColor)
                .frame(width: 18)
            Text(title)
                .font(.system(size: 13, weight: isActive ? .medium : .regular))
                .foregroundStyle(activeText ? Color.white : Color.primary)
            if showsPreservedBadge {
                Image(systemName: "lock.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(activeText ? Color.white.opacity(0.95) : Color.secondary)
                    .help(L10n.tr("group.preserveItems.badge"))
            }
            if showsSmartBadge {
                Image(systemName: "sparkles")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(activeText ? Color.white.opacity(0.95) : Color.accentColor)
                    .help(L10n.tr("group.smart.badge"))
            }
            Spacer()
            if badge > 0 {
                Text("\(badge)")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded).monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .foregroundStyle(activeText ? Color.white : Color.secondary)
                    .background(
                        activeText
                            ? Color.white.opacity(0.24)
                            : Color.primary.opacity(0.06),
                        in: Capsule()
                    )
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .listRowInsets(EdgeInsets(top: 1, leading: 6, bottom: 1, trailing: 6))
        .listRowBackground(SidebarRowBackground(isActive: isActive))
    }

    // MARK: - Clip List

    private var groupedFilteredItems: [GroupedItem<ClipItem>] {
        cachedGroupedItems
    }

    private var historyRows: [ClipHistoryListBuilder.Row] {
        cachedHistoryRows
    }

    private var historyRowIndexByID: [PersistentIdentifier: Int] {
        cachedHistoryRowIndexByID
    }

    private var historyItemMap: [PersistentIdentifier: ClipItem] {
        cachedHistoryItemMap
    }

    /// Items in visual display order (matching grouped section rendering)
    private var visualOrderedItems: [ClipItem] {
        cachedVisualOrderedItems
    }

    private var selectedPinboardLayout: PinboardLayout {
        guard case .group(let name) = selectedFilter else { return .list }
        return store.sidebarCounts.byGroup.first(where: { $0.name == name })?.layout ?? .list
    }

    @ViewBuilder
    private var clipListView: some View {
        if selectedPinboardLayout == .grid {
            pinboardGridView
        } else {
            nativeClipListView
        }
    }

    private var nativeClipListView: some View {
        NativeClipHistoryList(
            rows: historyRows,
            rowIndexByItemID: historyRowIndexByID,
            itemsByID: historyItemMap,
            canLoadMore: store.hasMore,
            selectedItemIDs: selectedItems,
            focusedItemID: navigationCursor ?? selectedItems.first,
            scrollTargetID: scrollTarget,
            showCommandPalette: false,
            allowMultipleSelection: true,
            scrollAlignment: .center,
            itemRowHeight: selectedPinboardLayout == .compact ? 36 : 48,
            headerRowHeight: 28,
            onItemTap: { id in
                guard let item = historyItemMap[id] else { return }
                handleRowClick(item)
            },
            onItemRightClick: { id in
                if !selectedItems.contains(id) {
                    selectedItems = [id]
                    navigationCursor = id
                    selectionAnchor = id
                }
            },
            onCommandPaletteDismiss: {
                showCommandPalette = false
            },
            onLoadMore: {
                store.loadMore()
            },
            rowContent: { item, isSelected in
                mainListRowContent(item: item, isSelected: isSelected)
            },
            headerContent: { group in
                Text(group.label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 2)
            },
            contextMenu: { item in
                mainListMenuItems(item: item)
            },
            commandPaletteContent: { item in
                CommandPaletteContent(
                    item: item,
                    isMultiSelected: selectedItems.count > 1,
                    selection: selectedItems.count > 1 ? selectedClipItems : [],
                    manualRules: manualRulesForPalette(item: item),
                    preservedGroupNames: SmartGroupRetention.preservedGroupNames(in: modelContext),
                    canPaste: false,
                    onAction: { handleMainCommandAction($0, item: item) },
                    onDismiss: { showCommandPalette = false }
                )
            },
            onFocusedRowFrame: { row, list in
                CommandPalettePanel.shared.updateAnchor(row: row, list: list)
            }
        )
        .onChange(of: scrollTarget) { _, target in
            guard target != nil else { return }
            // 只把 scrollTarget 当成一次性脉冲使用，交给原生列表消费后立即清掉。
            DispatchQueue.main.async {
                scrollTarget = nil
            }
        }
        .navigationTitle(selectedFilter.title)
        .navigationSubtitle("\(store.totalCount) \(L10n.tr("stats.clips"))")
        .navigationSplitViewColumnWidth(min: 250, ideal: 300, max: 450)
    }

    /// 统一通过独立液态玻璃浮窗展示主窗口命令面板，兼容多选及看板网格视图
    private func syncMainCommandPalettePanel() {
        let primaryItem = selectedItem ?? selectedClipItems.first
        guard showCommandPalette,
              primaryItem != nil || !selectedItems.isEmpty,
              let window = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.canBecomeMain && $0.isVisible }) else {
            CommandPalettePanel.shared.hide()
            return
        }
        if selectedPinboardLayout == .grid || CommandPalettePanel.shared.anchorRow == .zero {
            let wf = window.frame
            let fallbackRow = CGRect(
                x: wf.minX + 190,
                y: wf.midY - 22,
                width: 300,
                height: 44
            )
            let fallbackList = CGRect(
                x: wf.minX + 184,
                y: wf.minY + 48,
                width: 312,
                height: max(160, wf.height - 96)
            )
            CommandPalettePanel.shared.updateAnchor(row: fallbackRow, list: fallbackList)
        }
        CommandPalettePanel.shared.show(
            content: mainPaletteCard(item: primaryItem),
            width: 320,
            maxHeight: 460,
            parent: window,
            onDismiss: { showCommandPalette = false }
        )
    }

    @ViewBuilder
    private func mainPaletteCard(item: ClipItem?) -> some View {
        let selection = selectedItems.count > 1 ? selectedClipItems : []
        let ruleTarget = item ?? selection.first
        let card = CommandPaletteContent(
            item: item,
            isMultiSelected: selectedItems.count > 1,
            selection: selection,
            manualRules: ruleTarget.map { manualRulesForPalette(item: $0) } ?? [],
            preservedGroupNames: SmartGroupRetention.preservedGroupNames(in: modelContext),
            canPaste: false,
            onAction: { handleMainCommandAction($0, item: item) },
            onDismiss: { showCommandPalette = false },
            embedded: true
        )
        .frame(width: 320)
        .frame(maxHeight: 460)
        .fixedSize(horizontal: false, vertical: true)

        card.modifier(RefinedGlassSurface(shape: RoundedRectangle(cornerRadius: PasteMemoVisualStyle.panelRadius, style: .continuous)))
    }

    private var pinboardGridView: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 12)], spacing: 12) {
                ForEach(visualOrderedItems, id: \.persistentModelID) { item in
                    pinboardGridCard(item)
                        .contentShape(Rectangle())
                        .onTapGesture { handleRowClick(item) }
                        .nativeContextMenuMonitor { mainListMenuItems(item: item) }
                        .onAppear {
                            if item.persistentModelID == visualOrderedItems.last?.persistentModelID, store.hasMore {
                                store.loadMore()
                            }
                        }
                }
            }
            .padding(14)
        }
        .navigationTitle(selectedFilter.title)
        .navigationSubtitle("\(store.totalCount) \(L10n.tr("stats.clips"))")
        .navigationSplitViewColumnWidth(min: 300, ideal: 420, max: 620)
    }

    private func pinboardGridCard(_ item: ClipItem) -> some View {
        let isSelected = selectedItems.contains(item.persistentModelID)
        let isDark = colorScheme == .dark
        let isKeyWindow = controlActiveState == .key
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: item.contentType.icon)
                    .foregroundStyle(typeColors.color(for: item.contentType))
                Text(item.contentType.label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if item.isFavorite {
                    Image(systemName: "star.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(PasteMemoVisualStyle.favorite)
                }
                if item.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(PasteMemoVisualStyle.pinned)
                }
            }
            if item.isSensitive {
                SensitiveMask {
                    pinboardCardPreview(item)
                }
            } else {
                pinboardCardPreview(item)
            }
            Text(formatTimeAgo(item.lastUsedAt))
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
        .padding(12)
        .frame(minHeight: 150, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: PasteMemoVisualStyle.cardRadius, style: .continuous)
                .fill(
                    isSelected
                        ? PasteMemoVisualStyle.rowSelectionFill(isSelected: true, isWindowActive: isKeyWindow)
                        : (isDark ? Color.white.opacity(0.045) : Color(nsColor: .controlBackgroundColor).opacity(0.88))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: PasteMemoVisualStyle.cardRadius, style: .continuous)
                .strokeBorder(
                    isSelected
                        ? AnyShapeStyle(PasteMemoVisualStyle.rowSelectionStroke(isSelected: true, isWindowActive: isKeyWindow))
                        : AnyShapeStyle(PasteMemoVisualStyle.specularRimGradient(isDark: isDark)),
                    lineWidth: 0.65
                )
        )
    }

    @ViewBuilder
    private func pinboardCardPreview(_ item: ClipItem) -> some View {
        if item.contentType == .image, let data = item.imageData,
           let image = ImageCache.shared.thumbnail(for: data, key: item.itemID, size: 160) ?? NSImage(data: data) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(maxWidth: .infinity, minHeight: 92, maxHeight: 120)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: PasteMemoVisualStyle.thumbRadius, style: .continuous))
        } else {
            Text(item.displayTitle ?? item.content)
                .font(.system(size: 12.5))
                .lineLimit(5)
                .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
        }
    }

    private func mainListRowContent(item: ClipItem, isSelected: Bool) -> some View {
        ClipItemListRow(
            item: item,
            isSelected: isSelected,
            groupIcon: store.sidebarCounts.byGroup.first { $0.name == item.groupName }?.icon,
            searchText: searchText,
            compact: selectedPinboardLayout == .compact
        )
    }

    /// 主列表行右键原生菜单（基于 AppKit NSMenu）
    private func mainListMenuItems(item: ClipItem) -> [NativeMenuItem] {
        guard !item.isDeleted else { return [] }
        let multi = selectedItems.contains(item.persistentModelID) && selectedItems.count > 1
        let targetItems = multi ? selectedClipItems : [item]
        var menu: [NativeMenuItem] = []
        menu.append(.item(L10n.tr("action.mergeCopy")) {
            if multi { copySelectedToClipboard() } else { copyToClipboard(item) }
        })
        if !multi, item.contentType != .image, !item.content.isEmpty {
            menu.append(.item(L10n.tr("action.saveAsTemplate")) {
                saveAsTemplateDraft = SaveAsTemplateDraft(sourceItem: item)
            })
        }
        let hasPinned = targetItems.contains(where: \.isPinned)
        menu.append(.item((multi ? hasPinned : item.isPinned) ? L10n.tr("action.unpin") : L10n.tr("action.pin")) {
            let pin = multi ? !hasPinned : !item.isPinned
            ActionExecutor.applyMetadata([pin ? .pin : .unpin], to: targetItems, context: modelContext)
            if selectedFilter == .pinned && !pin {
                selectedItems.removeAll()
            }
        })
        let hasFavorite = targetItems.contains(where: \.isFavorite)
        menu.append(.item((multi ? hasFavorite : item.isFavorite) ? L10n.tr("action.unfavorite") : L10n.tr("action.favorite")) {
            let fav = multi ? !hasFavorite : !item.isFavorite
            ActionExecutor.setFavorite(fav, for: targetItems, context: modelContext)
            if selectedFilter == .favorite && !fav {
                selectedItems.removeAll()
            }
        })
        let hasSensitive = targetItems.contains(where: \.isSensitive)
        menu.append(.item((multi ? hasSensitive : item.isSensitive) ? L10n.tr("sensitive.unmarkSensitive") : L10n.tr("sensitive.markSensitive")) {
            let mark = multi ? !hasSensitive : !item.isSensitive
            ActionExecutor.applyMetadata([mark ? .markSensitive : .unmarkSensitive], to: targetItems, context: modelContext)
        })
        if multi, selectedClipItems.allSatisfy({ $0.contentType.isMergeable }) {
            menu.append(.item(L10n.tr("action.merge")) { mergeSelectedItems() })
        }
        if !multi, ClipSplit.canSplit(item) {
            menu.append(.item(L10n.tr("action.split")) { beginSplit(item) })
        }
        if ProManager.AUTOMATION_ENABLED {
            let applicableRules = fetchEnabledAutomationRules()
                .filter { $0.triggerMode == .manual && $0.matches(item: item) }
            if !applicableRules.isEmpty {
                menu.append(.separator)
                menu.append(.submenu(L10n.tr("cmd.automation"), applicableRules.map { rule in
                    .item(rule.isBuiltIn ? L10n.tr(rule.name) : rule.name) { applyAutomationRule(rule, to: item) }
                }))
            }
        }
        menu.append(.separator)
        let groupNames = Set(targetItems.compactMap(\.groupName))
        let currentGroup = groupNames.count == 1 ? groupNames.first : nil
        var groupChildren: [NativeMenuItem] = store.sidebarCounts.byGroup.filter { !$0.isSmart }.map { group in
            .item(group.name, checked: group.name == currentGroup, enabled: group.name != currentGroup) {
                assignToGroup(items: targetItems, name: group.name)
            }
        }
        if !groupChildren.isEmpty { groupChildren.append(.separator) }
        groupChildren.append(.item(L10n.tr("action.newGroup")) { showNewGroupAlert(for: targetItems) })
        menu.append(.submenu(L10n.tr("action.assignGroup"), groupChildren))
        if targetItems.contains(where: { $0.groupName != nil }) {
            menu.append(.item(L10n.tr("action.removeFromGroup")) { removeFromGroup(items: targetItems) })
        }
        menu.append(.separator)
        if multi {
            menu.append(.item(L10n.tr("relay.addToQueue")) { RelayManager.shared.addToQueue(clipItems: selectedClipItems) })
        } else if !item.content.isEmpty || item.imageData != nil {
            menu.append(.item(L10n.tr("relay.addToQueue")) { RelayManager.shared.addToQueue(clipItems: [item]) })
        }
        menu.append(.separator)
        menu.append(.item(L10n.tr("action.delete"), destructive: true) {
            if !selectedItems.contains(item.persistentModelID) {
                selectedItems = [item.persistentModelID]
            }
            deleteSelectedItems()
        })
        return menu
    }

    private func handleRowClick(_ item: ClipItem) {
        let flags = NSApp.currentEvent?.modifierFlags ?? []
        let id = item.persistentModelID
        let now = Date()

        // 双击复制：检测到 0.3s 内同行二次点击，先把 click 1 改动的选中态还原回去
        // （避免 detail pane 闪一下又变化），再按右键菜单"复制"的语义执行——
        // 多选包含当前行就合并复制，否则单条复制。单击响应不延迟。
        if lastClickedID == id, now.timeIntervalSince(lastClickTime) < 0.3 {
            if let snap = preClickSnapshot {
                selectedItems = snap.selected
                selectionAnchor = snap.anchor
                navigationCursor = snap.cursor
            }
            if selectedItems.contains(id), selectedItems.count > 1 {
                copySelectedToClipboard()
            } else {
                copyToClipboard(item)
            }
            lastClickedID = nil
            lastClickTime = .distantPast
            preClickSnapshot = nil
            return
        }

        // 在改动选中态前保存快照，留给紧随其后的可能双击还原。
        preClickSnapshot = (selectedItems, selectionAnchor, navigationCursor)

        let previousCursor = navigationCursor
        navigationCursor = id

        if flags.contains(.command) {
            // Cmd+Click: toggle this item in selection
            if selectedItems.contains(id) {
                selectedItems.remove(id)
                if selectionAnchor == id {
                    selectionAnchor = previousCursor == id ? nil : previousCursor
                }
            } else {
                selectedItems.insert(id)
                selectionAnchor = selectionAnchor ?? id
            }
        } else if flags.contains(.shift) {
            // Shift+Click: range select
            let items = visualOrderedItems
            let anchor = ClipHistorySelectionHelper.resolvedAnchor(
                existingAnchor: selectionAnchor,
                focusedID: previousCursor,
                fallbackSelectedID: selectedItems.first,
                targetID: id
            )
            guard let selection = ClipHistorySelectionHelper.rangeSelection(
                orderedIDs: items.map(\.persistentModelID),
                anchorID: anchor,
                targetID: id
            ) else {
                selectedItems = [id]
                selectionAnchor = id
                lastClickedID = id
                lastClickTime = now
                return
            }
            selectedItems = selection
            selectionAnchor = anchor
        } else {
            if selectedItems == [id] {
                selectedItems.removeAll()
                selectionAnchor = nil
            } else {
                selectedItems = [id]
                selectionAnchor = id
            }
        }

        lastClickedID = id
        lastClickTime = now
    }

    private enum MoveDirection { case up, down }

    @State private var navigationCursor: ClipItem.ID?
    @State private var selectionAnchor: ClipItem.ID?
    @State private var lastClickedID: ClipItem.ID?
    @State private var lastClickTime: Date = .distantPast
    @State private var preClickSnapshot: (selected: Set<ClipItem.ID>, anchor: ClipItem.ID?, cursor: ClipItem.ID?)?

    private func moveSelection(direction: MoveDirection, extendSelection: Bool = false) {
        let items = visualOrderedItems
        guard !items.isEmpty else { return }

        let cursorID = navigationCursor ?? selectedItems.first
        let nextIndex: Int
        if let cursorID, let currentIndex = items.firstIndex(where: { $0.persistentModelID == cursorID }) {
            switch direction {
            case .up: nextIndex = max(0, currentIndex - 1)
            case .down: nextIndex = min(items.count - 1, currentIndex + 1)
            }
        } else {
            nextIndex = direction == .down ? 0 : items.count - 1
        }

        let targetID = items[nextIndex].persistentModelID
        navigationCursor = targetID
        if extendSelection {
            let anchor = selectionAnchor ?? cursorID ?? targetID
            selectionAnchor = anchor
            guard let anchorIdx = items.firstIndex(where: { $0.persistentModelID == anchor }) else { return }
            let range = min(anchorIdx, nextIndex)...max(anchorIdx, nextIndex)
            selectedItems = Set(items[range].map(\.persistentModelID))
        } else {
            selectedItems = [targetID]
            selectionAnchor = nil
        }
        scrollTarget = targetID
    }

    /// 主窗口没有面板可占，拆分页开在独立的小窗里；规则、预览、按键和快捷面板那页一样。
    private func beginSplit(_ item: ClipItem) {
        guard let source = ClipSplit.source(of: item) else { return }
        let isText = { if case .text = source { return true } else { return false } }()
        SplitWindowController.shared.show(
            source: source,
            onConfirm: { pieces in
                guard !item.isGone else { return }
                let result = ClipSplit.apply(pieces, replacing: item, in: modelContext)
                ClipItemStore.refreshAllStoresNow()
                guard let first = result.first else { return }
                let firstID = first.persistentModelID
                selectedItems = [firstID]
                navigationCursor = firstID
                scrollTarget = firstID
            },
            onRelay: isText ? { pieces in RelayManager.shared.addToQueue(texts: pieces) } : nil
        )
    }

    private func mergeSelectedItems() {
        let items = selectedClipItems
        guard items.count > 1, items.allSatisfy({ $0.contentType.isMergeable }) else { return }
        guard let result = ClipComposerPanel.show(items: items, canPaste: false) else { return }
        switch result.action {
        case .copyOrPaste:
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(result.content, forType: .string)
            pasteboard.markAsPasteMemoWrite()
            clipboardManager.lastChangeCount = pasteboard.changeCount
            ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("action.copied"), icon: .success))
        case .createClip:
            let newItem = ClipItem(content: result.content, contentType: .text)
            modelContext.insert(newItem)
            if result.removeOriginals { ClipItemStore.deleteAndNotifyPermanently(items, from: modelContext) }
            else { ClipItemStore.saveAndNotify(modelContext) }
            let newID = newItem.persistentModelID
            selectedItems = [newID]
            navigationCursor = newID
            scrollTarget = newID
        }
    }

    private func handleMainCommandAction(_ action: CommandAction, item: ClipItem?) {
        showCommandPalette = false
        guard let item = item ?? selectedClipItems.first else { return }
        switch action {
        case .paste:
            copyToClipboard(item)
        case .pasteWithNewLine:
            writeGeneratedTextToPasteboard(item.content + "\n")
        case .pasteAsFile:
            let targets = selectedItems.count > 1 ? selectedClipItems : [item]
            let fileURLs = ClipboardManager.shared.fileURLsForPaste(targets)
            if !fileURLs.isEmpty {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                ClipboardManager.shared.writeFileURLsToPasteboard(pasteboard, paths: fileURLs.map(\.path))
                pasteboard.markAsPasteMemoWrite()
                ClipboardManager.shared.lastChangeCount = pasteboard.changeCount
                SoundManager.playCopy()
                ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("action.copied"), icon: .success))
            }
        case .pasteAndDestroy:
            // Main window has no target app to paste into, so fall back to
            // "copy to clipboard, then destroy history" — users can then paste
            // elsewhere and the sensitive entry is gone regardless.
            if !item.isPinned && !item.isFavorite,
               !isItemInPreservedGroup(item) {
                copyToClipboard(item)
                let context = modelContext
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(500))
                    ClipUndoCoordinator.shared.scheduleUndoableDelete(items: [item], context: context)
                }
            }
        case .cmdEnter:
            // 和快捷面板一致：⌘↩ 只做纯文本，任何条目都不在这里开链接
            writeGeneratedTextToPasteboard(item.content)
        case .copy:
            if selectedItems.count > 1 {
                copySelectedToClipboard()
            } else {
                copyToClipboard(item)
            }
        case .retryOCR:
            if item.contentType == .image, item.imageData != nil {
                OCRTaskCoordinator.shared.retry(itemID: item.itemID)
            }
        case .pasteOCR:
            // The main window has no target app to paste into — copy the OCR text
            // to the clipboard instead (mirrors how `.paste` behaves here).
            if let ocr = item.ocrText, !ocr.isEmpty {
                writeGeneratedTextToPasteboard(ocr)
            } else {
                // Auto-OCR may be off / not run yet: recognize on demand, then copy.
                let id = item.itemID
                Task {
                    if let text = await OCRTaskCoordinator.shared.recognizeOnDemandWithProgress(itemID: id), !text.isEmpty {
                        writeGeneratedTextToPasteboard(text)
                    } else {
                        ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("detail.ocr.empty"), icon: .info))
                    }
                }
            }
        case .openLink(let url, _, _):
            if let target = URL.fromLinkString(url) {
                NSWorkspace.shared.open(target)
            }
        case .pasteEntityCode(let code):
            // 主窗口里没有粘贴目标，和 copyColorFormat 一样落到剪贴板。
            writeGeneratedTextToPasteboard(code)
        case .openInPreview:
            QuickLookHelper.shared.present(item: item)
        case .addToRelay:
            let items = selectedItems.count > 1 ? selectedClipItems : [item]
            RelayManager.shared.addToQueue(clipItems: items)
        case .split:
            beginSplit(item)
        case .pin:
            // Toggle lives here in the row; the action itself is a plain set/unset.
            let items = selectedItems.count > 1 ? selectedClipItems : [item]
            let shouldPin = !items.contains(where: \.isPinned)
            ActionExecutor.applyMetadata([shouldPin ? .pin : .unpin], to: items, context: modelContext)
        case .favorite:
            let items = selectedItems.count > 1 ? selectedClipItems : [item]
            let shouldFavorite = !items.contains(where: \.isFavorite)
            ActionExecutor.setFavorite(shouldFavorite, for: items, context: modelContext)
        case .toggleSensitive:
            let items = selectedItems.count > 1 ? selectedClipItems : [item]
            let shouldMark = !items.contains(where: \.isSensitive)
            ActionExecutor.applyMetadata([shouldMark ? .markSensitive : .unmarkSensitive], to: items, context: modelContext)
        case .copyColorFormat(let format, _):
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(format, forType: .string)
            ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("action.copied"), icon: .success))
        case .showInFinder:
            let paths = item.content.components(separatedBy: "\n").filter { !$0.isEmpty }
            if let first = paths.first {
                NSWorkspace.shared.selectFile(first, inFileViewerRootedAtPath: "")
            }
        case .edit:
            break // 主窗口的菜单不放出这一行（canEdit 默认 false），编辑走详情区按钮
        case .merge:
            mergeSelectedItems()
        case .delete:
            deleteSelectedItems()
        case .runRule(let ruleID, _):
            let descriptor = FetchDescriptor<AutomationRule>(
                predicate: #Predicate { $0.ruleID == ruleID }
            )
            if let rule = try? modelContext.fetch(descriptor).first {
                applyAutomationRule(rule, to: item)
            }
        }
    }

    /// Manual-trigger rules surfaced inline in the ⌘K palette. Capped to 5.
    private func manualRulesForPalette(item: ClipItem) -> [AutomationRule] {
        guard ProManager.AUTOMATION_ENABLED else { return [] }
        let descriptor = FetchDescriptor<AutomationRule>(
            predicate: #Predicate { $0.enabled },
            sortBy: [SortDescriptor(\.sortOrder)]
        )
        let enabled = (try? modelContext.fetch(descriptor)) ?? []
        let filtered = enabled.filter {
            $0.triggerMode == .manual && $0.matches(item: item)
        }
        return Array(filtered.prefix(5))
    }

    private func isItemInPreservedGroup(_ item: ClipItem) -> Bool {
        guard let group = item.groupName, !group.isEmpty else { return false }
        let preserved = SmartGroupRetention.preservedGroupNames(in: modelContext)
        return preserved.contains(group)
    }

    private func writeGeneratedTextToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        pasteboard.markAsPasteMemoWrite()
        clipboardManager.lastChangeCount = pasteboard.changeCount
        ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("action.copied"), icon: .success))
    }

    private func copySelectedToClipboard() {
        let items = selectedClipItems.sorted { $0.createdAt < $1.createdAt }
        guard !items.isEmpty else { return }
        let merged = items.map(\.content).joined(separator: "\n")
        writeGeneratedTextToPasteboard(merged)
    }

    private func copyToClipboard(_ item: ClipItem) {
        clipboardManager.writeToPasteboard(item)
        ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("action.copied"), icon: .success))
    }

    private func fetchEnabledAutomationRules() -> [AutomationRule] {
        let descriptor = FetchDescriptor<AutomationRule>(
            predicate: #Predicate { $0.enabled },
            sortBy: [SortDescriptor(\.sortOrder)]
        )
        return (try? modelContext.fetch(descriptor)) ?? []
    }

    /// Rule applies to the whole selection when `item` is part of a multi-select.
    private func applyAutomationRule(_ rule: AutomationRule, to item: ClipItem) {
        let items: [ClipItem]
        if selectedItems.contains(item.persistentModelID), selectedItems.count > 1 {
            items = selectedClipItems
        } else {
            items = [item]
        }
        ActionExecutor.apply(rule, to: items, host: PlainActionHost(source: .mainWindow), context: modelContext)
    }

    private func editGroup(name: String) {
        let descriptor = FetchDescriptor<SmartGroup>(predicate: #Predicate { $0.name == name })
        guard let group = try? modelContext.fetch(descriptor).first else { return }
        let oldName = group.name
        AppMenuActions.showEditGroupAlert(group: group, context: modelContext)
        // Update ClipItem.groupName if name changed
        if group.name != oldName {
            let itemDescriptor = FetchDescriptor<ClipItem>(predicate: #Predicate { $0.groupName == oldName })
            if let items = try? modelContext.fetch(itemDescriptor) {
                for item in items { item.groupName = group.name }
            }
            ClipItemStore.saveAndNotify(modelContext)
            if selectedFilter == .group(oldName) {
                selectedFilter = .group(group.name)
            }
        }
    }

    private func assignToGroup(items: [ClipItem], name: String) {
        for item in items {
            let oldGroup = item.groupName
            item.groupName = name
            ClipboardManager.shared.upsertSmartGroup(name: name, context: modelContext)
            if let oldGroup, !oldGroup.isEmpty {
                ClipboardManager.shared.decrementSmartGroup(name: oldGroup, context: modelContext)
            }
        }
        ClipItemStore.saveAndNotify(modelContext)
    }

    private func removeFromGroup(items: [ClipItem]) {
        for item in items {
            guard let name = item.groupName, !name.isEmpty else { continue }
            item.groupName = nil
            ClipboardManager.shared.decrementSmartGroup(name: name, context: modelContext)
        }
        ClipItemStore.saveAndNotify(modelContext)
    }

    private func showNewGroupAlert(for items: [ClipItem]) {
        guard let result = GroupEditorPanel.show() else { return }
        // Ensure group exists (upsert)
        let name = result.name
        let descriptor = FetchDescriptor<SmartGroup>(predicate: #Predicate { $0.name == name })
        if let existing = try? modelContext.fetch(descriptor).first {
            existing.icon = result.icon
            existing.preservesItems = result.preservesItems
            existing.color = result.color
            existing.layoutRaw = result.layoutRaw
            existing.isQuickAccess = result.isQuickAccess
        } else {
            let maxOrder = (try? modelContext.fetch(FetchDescriptor<SmartGroup>()))?.map(\.sortOrder).max() ?? -1
            let group = SmartGroup(
                name: result.name,
                icon: result.icon,
                sortOrder: maxOrder + 1,
                color: result.color,
                preservesItems: result.preservesItems,
                layoutRaw: result.layoutRaw,
                isQuickAccess: result.isQuickAccess
            )
            modelContext.insert(group)
        }
        try? modelContext.save()
        assignToGroup(items: items, name: result.name)
    }

    /// Right-click "Clear items under this filter" handler. Honors the same
    /// safety rules as global Clear All: skips pinned items and items in groups
    /// flagged as `preservesItems`.
    private func clearItems(inScope scope: SidebarFilter) {
        let preserved = SmartGroupRetention.preservedGroupNames(in: modelContext)
        let descriptor: FetchDescriptor<ClipItem>
        switch scope {
        case .type(let type):
            let raw = type.rawValue
            descriptor = FetchDescriptor<ClipItem>(
                predicate: #Predicate { !$0.isPinned && $0.contentTypeRaw == raw }
            )
        case .group(let name):
            descriptor = FetchDescriptor<ClipItem>(
                predicate: #Predicate { !$0.isPinned && $0.groupName == name }
            )
        case .app(let appName):
            if appName.isEmpty {
                descriptor = FetchDescriptor<ClipItem>(
                    predicate: #Predicate { !$0.isPinned && $0.sourceApp == nil }
                )
            } else {
                descriptor = FetchDescriptor<ClipItem>(
                    predicate: #Predicate { !$0.isPinned && $0.sourceApp == appName }
                )
            }
        case .all, .pinned, .favorite, .sensitive, .aiAgent, .sms:
            return
        }

        guard let fetched = try? modelContext.fetch(descriptor) else { return }
        let deletable = SmartGroupRetention.filterDeletableItems(fetched, preservedGroupNames: preserved)
        guard !deletable.isEmpty else {
            let info = NSAlert()
            info.messageText = L10n.tr("action.clearScope.empty")
            info.alertStyle = .informational
            info.addButton(withTitle: L10n.tr("action.confirm"))
            info.runModal()
            return
        }

        let alert = NSAlert()
        alert.messageText = L10n.tr("action.clearScope.title", scope.title)
        alert.informativeText = L10n.tr("action.clearScope.confirm", deletable.count)
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.tr("action.delete"))
        alert.addButton(withTitle: L10n.tr("action.cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        if selectedFilter == scope {
            selectedFilter = .all
        }
        runBulkClear(title: L10n.tr("action.clearScope.title", scope.title), items: deletable)
    }

    /// Show a non-blocking progress sheet (when the set is large enough to feel
    /// laggy) and dispatch deletion through the batched async path. Smaller sets
    /// fall through to the synchronous path so the sheet doesn't flash.
    private func runBulkClear(title: String, items: [ClipItem]) {
        guard !items.isEmpty else { return }
        let total = items.count
        if total < Self.bulkClearProgressThreshold {
            ClipItemStore.deleteAndNotifyPermanently(items, from: modelContext)
            return
        }
        clearTitle = title
        clearProgress = 0
        clearProgressText = "0 / \(total)"
        isClearing = true
        Task { @MainActor in
            await ClipItemStore.deleteAndNotifyBatched(items, from: modelContext) { done, total in
                clearProgress = Double(done) / Double(max(total, 1))
                clearProgressText = "\(done) / \(total)"
            }
            isClearing = false
        }
    }

    private static let bulkClearProgressThreshold = 200

    private func deleteSelectedItems() {
        let items = visualOrderedItems
        let visibleIDs = Set(items.map(\.persistentModelID))
        let idsToDelete = selectedItems.intersection(visibleIDs)
        guard !idsToDelete.isEmpty else { return }

        // Find the lowest index among deleted items for successor selection
        let firstDeletedIdx = items.firstIndex { idsToDelete.contains($0.persistentModelID) }

        let itemsToDelete = items.filter { idsToDelete.contains($0.persistentModelID) }
        ClipUndoCoordinator.shared.scheduleUndoableDelete(items: itemsToDelete, context: modelContext)

        // Select next item after deletion
        let remaining = items.filter { !idsToDelete.contains($0.persistentModelID) }
        if !remaining.isEmpty, let idx = firstDeletedIdx {
            let nextIdx = min(idx, remaining.count - 1)
            let nextID = remaining[nextIdx].persistentModelID
            selectedItems = [nextID]
            navigationCursor = nextID
            selectionAnchor = nextID
            scrollTarget = nextID
        } else {
            selectedItems.removeAll()
            navigationCursor = nil
            selectionAnchor = nil
        }
    }

    // MARK: - Detail

    @ViewBuilder
    private var detailView: some View {
        if selectedItems.count == 1, let item = selectedItem {
            ClipDetailView(item: item, clipboardManager: clipboardManager)
        } else if selectedItems.count > 1 {
            multiSelectView
        } else {
            VStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 64, height: 64)
                    .opacity(0.6)
                Text(L10n.tr("detail.select"))
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(L10n.tr("detail.selectHint"))
                    .font(.system(size: 13))
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Multi-Select View

    private var selectedClipItems: [ClipItem] {
        let ids = selectedItems
        return filteredItems.filter { ids.contains($0.persistentModelID) }
    }

    @ViewBuilder
    private var multiSelectView: some View {
        let items = selectedClipItems
        let hasPinned = items.contains(where: \.isPinned)
        let hasSensitive = items.contains(where: \.isSensitive)
        let hasGrouped = items.contains(where: { $0.groupName != nil })
        let allMergeable = items.allSatisfy { $0.contentType.isMergeable }

        VStack(spacing: 0) {
            Spacer()

            Text(L10n.tr("detail.multiSelected", selectedItems.count))
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .foregroundStyle(.primary.opacity(0.6))
                .padding(.bottom, 12)

            // Type summary chips
            multiSelectTypeChips(items)
                .padding(.bottom, 24)

            // Action list
            VStack(spacing: 0) {
                multiActionRow(L10n.tr("action.mergeCopy"), icon: "doc.on.doc") {
                    copySelectedToClipboard()
                }
                multiActionRow(hasPinned ? L10n.tr("action.unpin") : L10n.tr("action.pin"), icon: hasPinned ? "pin.slash" : "pin") {
                    let newValue = !hasPinned
                    for item in items { item.isPinned = newValue }
                    ClipItemStore.saveAndNotify(modelContext)
                }
                multiActionRow(hasSensitive ? L10n.tr("sensitive.unmarkSensitive") : L10n.tr("sensitive.markSensitive"), icon: hasSensitive ? "lock.open" : "lock.shield") {
                    let newValue = !hasSensitive
                    for item in items { item.isSensitive = newValue }
                    ClipItemStore.saveAndNotify(modelContext)
                }
                if allMergeable {
                    multiActionRow(L10n.tr("action.merge"), icon: "arrow.triangle.merge") {
                        mergeSelectedItems()
                    }
                }
                multiActionGroupMenu(items: items)
                if hasGrouped {
                    multiActionRow(L10n.tr("action.removeFromGroup"), icon: "folder.badge.minus") {
                        removeFromGroup(items: items)
                    }
                }
                multiActionRow(L10n.tr("relay.addToQueue"), icon: "arrow.right.arrow.left") {
                    RelayManager.shared.addToQueue(clipItems: items)
                }

                // Separator before delete
                Divider().padding(.vertical, 4)

                Button {
                    deleteSelectedItems()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "trash")
                            .font(.system(size: 12))
                            .frame(width: 18)
                        Text(L10n.tr("action.deleteSelected", selectedItems.count))
                            .font(.system(size: 12))
                        Spacer()
                    }
                    .foregroundStyle(.red)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: 200)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func multiActionRow(_ title: String, icon: String, trailing: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 12))
                Spacer()
                if let trailing {
                    Image(systemName: trailing)
                        .font(.system(size: 9))
                        .foregroundStyle(.quaternary)
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func multiActionGroupMenu(items: [ClipItem]) -> some View {
        Menu {
            ForEach(store.sidebarCounts.byGroup.filter { !$0.isSmart }, id: \.name) { group in
                Button(group.name) { assignToGroup(items: items, name: group.name) }
            }
            if store.sidebarCounts.byGroup.contains(where: { !$0.isSmart }) { Divider() }
            Button(L10n.tr("action.newGroup")) { showNewGroupAlert(for: items) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                Text(L10n.tr("action.assignGroup"))
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 9))
                    .foregroundStyle(.quaternary)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 6)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }

    @ViewBuilder
    private func multiSelectTypeChips(_ items: [ClipItem]) -> some View {
        let counts = items.reduce(into: [ClipContentType: Int]()) { $0[$1.contentType, default: 0] += 1 }
        let sorted = counts.sorted { $0.value > $1.value }

        WrappingHStack(spacing: 6, lineSpacing: 6) {
            ForEach(sorted, id: \.key) { type, count in
                HStack(spacing: 4) {
                    Image(systemName: type.icon)
                        .font(.system(size: 10))
                        .foregroundStyle(typeColors.color(for: type))
                    Text(type.label)
                        .font(.system(size: 11, weight: .medium))
                    Text("\(count)")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
                .fixedSize()
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 5))
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
    }

    private func multiSelectCard(item: ClipItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: item.contentType.icon)
                    .font(.system(size: 11))
                    .foregroundStyle(typeColors.color(for: item.contentType))
                Text(item.contentType.label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            if item.contentType == .image, let data = item.imageData, let img = NSImage(data: data) {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxHeight: 95)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                Text(cardTitle(for: item))
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .frame(width: 200, height: 150)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(nsColor: .controlBackgroundColor))
                .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    private func cardColor(for item: ClipItem) -> Color {
        switch item.contentType {
        case .text: return .blue
        case .link: return .purple
        case .image: return .green
        case .file: return .orange
        case .video: return .pink
        case .audio: return .cyan
        default: return .gray
        }
    }

    private func cardTitle(for item: ClipItem) -> String {
        switch item.contentType {
        case .link: return item.linkTitle ?? item.content
        case .file, .video, .audio, .document, .archive, .application:
            return URL(fileURLWithPath: item.content.components(separatedBy: "\n").first ?? "").lastPathComponent
        default:
            return item.content.components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }.joined(separator: " ")
        }
    }
}

// MARK: - List Row & Sidebar Background

private struct SidebarRowBackground: View {
    let isActive: Bool
    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var controlActiveState

    var body: some View {
        let isKeyWindow = controlActiveState == .key
        let shape = RoundedRectangle(cornerRadius: 6.5, style: .continuous)
        shape
            .fill(fillColor(isKeyWindow: isKeyWindow))
            .overlay(
                shape.strokeBorder(borderColor(isKeyWindow: isKeyWindow), lineWidth: 0.5)
            )
            .padding(.horizontal, 4)
            .onHover { isHovered = $0 }
    }

    private func fillColor(isKeyWindow: Bool) -> Color {
        if isActive {
            return isKeyWindow ? Color.accentColor : Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.12)
        }
        if isHovered {
            return Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.045)
        }
        return .clear
    }

    private func borderColor(isKeyWindow: Bool) -> Color {
        if isActive && isKeyWindow {
            return Color.white.opacity(colorScheme == .dark ? 0.14 : 0.18)
        }
        return .clear
    }
}

struct ClipItemListRow: View {
    let item: ClipItem
    var isSelected: Bool = false
    var groupIcon: String?
    var searchText: String = ""
    var compact: Bool = false

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var controlActiveState

    var body: some View {
        let isDark = colorScheme == .dark
        let isKeyWindow = controlActiveState == .key
        ClipRow(
            item: item,
            isSelected: isSelected,
            groupIcon: groupIcon,
            searchText: searchText,
            compact: compact
        )
        .padding(.vertical, 2)
        .padding(.horizontal, 10)
        .padding(.vertical, compact ? 0 : 3)
        .background(
            RoundedRectangle(cornerRadius: PasteMemoVisualStyle.rowRadius, style: .continuous)
                .fill(
                    PasteMemoVisualStyle.rowSelectionFill(
                        isSelected: isSelected,
                        isHovered: isHovered,
                        isWindowActive: isKeyWindow
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: PasteMemoVisualStyle.rowRadius, style: .continuous)
                        .strokeBorder(
                            PasteMemoVisualStyle.rowSelectionStroke(
                                isSelected: isSelected,
                                isWindowActive: isKeyWindow
                            ),
                            lineWidth: 0.75
                        )
                )
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
        )
        .padding(.trailing, 2)
        .onHover { hovered in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovered
            }
        }
        .transaction { $0.animation = nil }
    }
}

@MainActor
func formatTimeAgo(_ date: Date) -> String {
    let interval = Date().timeIntervalSince(date)
    switch interval {
    case ..<60: return L10n.tr("time.now")
    case ..<3600: return L10n.tr("time.minutes", Int(interval / 60))
    case ..<86400: return L10n.tr("time.hours", Int(interval / 3600))
    case ..<604_800: return L10n.tr("time.days", Int(interval / 86400))
    case ..<2_592_000: return L10n.tr("time.weeks", Int(interval / 604_800))
    case ..<31_536_000: return L10n.tr("time.months", Int(interval / 2_592_000))
    default: return L10n.tr("time.years", Int(interval / 31_536_000))
    }
}

struct TypeDropDelegate: DropDelegate {
    let target: ClipContentType
    @Binding var dragging: ClipContentType?
    @Binding var types: [ClipContentType]

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        ClipContentType.saveTypeOrder(types)
        NotificationCenter.default.post(name: .typeOrderDidChange, object: nil)
        return true
    }

    func dropEntered(info: DropInfo) {
        guard let source = dragging, source != target,
              let fromIdx = types.firstIndex(of: source),
              let toIdx = types.firstIndex(of: target)
        else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            types.move(fromOffsets: IndexSet(integer: fromIdx), toOffset: toIdx > fromIdx ? toIdx + 1 : toIdx)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func validateDrop(info: DropInfo) -> Bool {
        dragging != nil
    }
}

struct GroupDropDelegate: DropDelegate {
    let target: String
    @Binding var dragging: String?
    let store: ClipItemStore
    let modelContext: ModelContext

    func performDrop(info: DropInfo) -> Bool {
        guard dragging != nil else { return false }
        dragging = nil
        // Persist new sort order to SmartGroup table
        let descriptor = FetchDescriptor<SmartGroup>(sortBy: [SortDescriptor(\.sortOrder)])
        guard let groups = try? modelContext.fetch(descriptor) else { return true }
        let currentOrder = store.sidebarCounts.byGroup.map(\.name)
        for (idx, name) in currentOrder.enumerated() {
            groups.first { $0.name == name }?.sortOrder = idx
        }
        ClipItemStore.saveAndNotify(modelContext)
        return true
    }

    func dropEntered(info: DropInfo) {
        guard let source = dragging, source != target else { return }
        var groups = store.sidebarCounts.byGroup
        guard let fromIdx = groups.firstIndex(where: { $0.name == source }),
              let toIdx = groups.firstIndex(where: { $0.name == target })
        else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            groups.move(fromOffsets: IndexSet(integer: fromIdx), toOffset: toIdx > fromIdx ? toIdx + 1 : toIdx)
            store.sidebarCounts.byGroup = groups
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func validateDrop(info: DropInfo) -> Bool {
        dragging != nil
    }
}

// MARK: - NSView Helpers

extension NSView {
    func findSubview<T: NSView>(ofType type: T.Type) -> T? {
        for sub in subviews {
            if let match = sub as? T { return match }
            if let match = sub.findSubview(ofType: type) { return match }
        }
        return nil
    }
}

// MARK: - WrappingHStack

/// Flow layout that wraps children onto additional lines when they don't fit
/// on one row. Used by the multi-select type chips so 10+ types don't get
/// squeezed into vertical single-glyph columns.
struct WrappingHStack: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6
    var alignment: HorizontalAlignment = .center

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        return computeLayout(maxWidth: maxWidth, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = computeLayout(maxWidth: bounds.width, subviews: subviews)
        for (idx, frame) in result.frames.enumerated() {
            subviews[idx].place(
                at: CGPoint(x: bounds.minX + frame.origin.x, y: bounds.minY + frame.origin.y),
                proposal: ProposedViewSize(width: frame.size.width, height: frame.size.height)
            )
        }
    }

    private func computeLayout(maxWidth: CGFloat, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        var rows: [[(index: Int, size: CGSize)]] = [[]]
        var rowWidth: CGFloat = 0
        var totalHeight: CGFloat = 0
        var rowHeight: CGFloat = 0
        var contentWidth: CGFloat = 0

        for (idx, sub) in subviews.enumerated() {
            let size = sub.sizeThatFits(.unspecified)
            let needsNewRow = !rows.last!.isEmpty && rowWidth + spacing + size.width > maxWidth
            if needsNewRow {
                totalHeight += rowHeight + lineSpacing
                rows.append([])
                rowWidth = 0
                rowHeight = 0
            }
            rows[rows.count - 1].append((idx, size))
            rowWidth += (rows.last!.count == 1 ? 0 : spacing) + size.width
            rowHeight = max(rowHeight, size.height)
            contentWidth = max(contentWidth, rowWidth)
        }
        totalHeight += rowHeight

        var frames = Array(repeating: CGRect.zero, count: subviews.count)
        var y: CGFloat = 0
        for row in rows {
            let rowTotalWidth = row.reduce(CGFloat(0)) { $0 + $1.size.width } + spacing * CGFloat(max(row.count - 1, 0))
            let rowRowHeight = row.map(\.size.height).max() ?? 0
            var x: CGFloat
            switch alignment {
            case .leading:
                x = 0
            case .trailing:
                x = max(0, maxWidth - rowTotalWidth)
            default:
                x = max(0, (maxWidth - rowTotalWidth) / 2)
            }
            for entry in row {
                frames[entry.index] = CGRect(
                    x: x,
                    y: y + (rowRowHeight - entry.size.height) / 2,
                    width: entry.size.width,
                    height: entry.size.height
                )
                x += entry.size.width + spacing
            }
            y += rowRowHeight + lineSpacing
        }
        return (CGSize(width: contentWidth, height: totalHeight), frames)
    }
}

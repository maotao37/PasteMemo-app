import SwiftUI
import AppKit
import AVFoundation

struct ClipDetailView: View {
    let item: ClipItem
    let clipboardManager: ClipboardManager
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme

    @State private var isEditing = false
    @State private var editingContent = ""
    @State private var decodedLinkImageData: Data?
    @State private var ocrCardWidth: CGFloat = 0
    @State private var typeColors = ClipTypeColorStore.shared
    @AppStorage(OCRTaskCoordinator.enableOCRKey) private var ocrEnabled = true

    private var isEditableType: Bool { item.isEditableText }

    private var quickInspections: [ClipQuickInspection] {
        ClipQuickInspector.inspect(
            content: item.content,
            contentType: item.contentType,
            isSensitive: item.isSensitive
        )
    }

    @ViewBuilder
    var body: some View {
        if item.isGone { EmptyView() } else {
        VStack(alignment: .leading, spacing: 0) {
            actionBar
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            Rectangle()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07))
                .frame(height: 0.5)

            if !isEditing, !quickInspections.isEmpty {
                ClipQuickInspectorBar(
                    inspections: quickInspections,
                    onCopy: copyInspectorValue,
                    onReplace: isEditableType ? { text in applyTextTransform({ _ in text }) } : nil
                )
            }

            if item.isSensitive, !isEditing {
                SensitiveMask {
                    contentArea
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                contentArea
            }

            Rectangle()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07))
                .frame(height: 0.5)

            if item.contentType == .image, ocrEnabled {
                ocrCard
                Rectangle()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05))
                    .frame(height: 0.5)
            }

            propertiesCard
        }
        .onChange(of: item.persistentModelID) {
            if isEditing { cancelEdit() }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("pasteMemoToggleDetailEdit"))) { _ in
            guard isEditableType, !isEditing else { return }
            enterEditMode()
        }
        } // isDeleted guard
    }

    // MARK: - Content Area

    @ViewBuilder
    private var contentArea: some View {
        if isEditing {
            editableTextPreview
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if item.contentType == .link {
            VStack(alignment: .leading, spacing: 0) {
                contentPreview
            }
            .padding(.horizontal, 8)
            .padding(.top, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if item.contentType == .image, item.imageData != nil {
            VStack { contentPreview }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if item.contentType == .video, !item.content.contains("\n") {
            VStack { contentPreview }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if item.contentType == .audio, !item.content.contains("\n") {
            audioPreview
        } else if item.contentType == .code {
            CodePreviewView(code: item.content, language: item.resolvedCodeLanguage, insets: NSSize(width: 16, height: 16))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let smsText = item.smsMessageText, item.contentType == .text {
            // 短信验证码条目:大号显示码 + 短信原文,不走普通文本渲染
            SMSCodePreview(code: item.content, message: smsText)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if item.contentType == .text {
            contentPreview
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if item.contentType == .color {
            contentPreview
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if item.contentType == .phone {
            phonePreview
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isSingleFile {
            SingleFilePreview(
                path: item.content.trimmingCharacters(in: .whitespacesAndNewlines),
                iconSize: 64,
                nameFont: .system(size: 15, weight: .medium)
            )
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) { contentPreview }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }

    // MARK: - Action Bar

    private var actionBar: some View {
        HStack(alignment: .center, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: item.contentType.icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(typeColors.color(for: item.contentType))
                    .frame(width: 24, height: 24)
                    .background(
                        typeColors.color(for: item.contentType).opacity(0.12),
                        in: RoundedRectangle(cornerRadius: PasteMemoVisualStyle.thumbRadius, style: .continuous)
                    )

                Text(detailTitle)
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
            }

            Spacer()

            HStack(spacing: 6) {
                if isEditing {
                    editButtons
                } else {
                    copyButton
                    if isEditableType { editButtons }
                    if isEditableType { textTransformButtons }
                    favoriteButton
                    sensitiveButton
                    pinButton
                    if !item.content.isEmpty { relayButton }
                    deleteButton
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func pillToolbarLabel(_ icon: String, title: String? = nil, tint: Color? = nil, active: Bool = false) -> some View {
        let isDark = colorScheme == .dark
        let accent = tint ?? .primary
        return HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
            if let title {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
            }
        }
        .foregroundStyle(active ? (isDark ? Color.white : accent) : .primary)
        .padding(.horizontal, title == nil ? 8 : 10)
        .padding(.vertical, 5)
        .background(
            Capsule().fill(
                active
                    ? accent.opacity(isDark ? 0.28 : 0.14)
                    : Color.primary.opacity(isDark ? 0.09 : 0.055)
            )
        )
        .overlay(
            Capsule().strokeBorder(
                active ? accent.opacity(0.34) : Color.primary.opacity(isDark ? 0.14 : 0.09),
                lineWidth: 0.5
            )
        )
    }

    private var copyButton: some View {
        Button {
            clipboardManager.writeToPasteboard(item)
            NotificationCenter.default.post(
                name: Notification.Name("copyItemFromDetail"),
                object: nil
            )
        } label: {
            Label(L10n.tr("action.copy"), systemImage: "doc.on.doc")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(Color.accentColor, in: Capsule())
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    private var favoriteButton: some View {
        Button {
            ActionExecutor.setFavorite(!item.isFavorite, for: [item], context: modelContext)
        } label: {
            pillToolbarLabel(
                item.isFavorite ? "star.fill" : "star",
                tint: PasteMemoVisualStyle.favorite,
                active: item.isFavorite
            )
        }
        .buttonStyle(.plain)
        .help(item.isFavorite ? L10n.tr("action.unfavorite") : L10n.tr("action.favorite"))
        .pointerCursor()
    }

    private var sensitiveButton: some View {
        Button {
            item.isSensitive.toggle()
            ClipItemStore.saveAndNotify(modelContext)
        } label: {
            pillToolbarLabel(
                item.isSensitive ? "lock.shield.fill" : "lock.shield",
                tint: PasteMemoVisualStyle.sensitive,
                active: item.isSensitive
            )
        }
        .buttonStyle(.plain)
        .help(item.isSensitive ? L10n.tr("sensitive.unmarkSensitive") : L10n.tr("sensitive.markSensitive"))
        .pointerCursor()
    }

    private var pinButton: some View {
        Button {
            item.isPinned.toggle()
            ClipItemStore.saveAndNotify(modelContext)
        } label: {
            pillToolbarLabel(
                item.isPinned ? "pin.fill" : "pin",
                tint: PasteMemoVisualStyle.pinned,
                active: item.isPinned
            )
        }
        .buttonStyle(.plain)
        .help(item.isPinned ? L10n.tr("action.unpin") : L10n.tr("action.pin"))
        .pointerCursor()
    }

    private var relayButton: some View {
        Button {
            RelayManager.shared.addToQueue(clipItems: [item])
        } label: {
            pillToolbarLabel("arrow.right.arrow.left")
        }
        .buttonStyle(.plain)
        .help(L10n.tr("relay.addToQueue"))
        .pointerCursor()
    }

    private var deleteButton: some View {
        Button(role: .destructive) {
            NotificationCenter.default.post(name: Notification.Name("deleteSelectedFromDetail"), object: nil)
        } label: {
            pillToolbarLabel("trash", tint: .red, active: false)
                .foregroundStyle(.red)
        }
        .buttonStyle(.plain)
        .help(L10n.tr("cmd.delete"))
        .pointerCursor()
    }

    /// 针对可编辑条目的快捷文本转换菜单（Markdown 转换、去除空行、格式化等）
    @ViewBuilder
    private var textTransformButtons: some View {
        Menu {
            Button {
                applyMarkdownRichText()
            } label: {
                Label(L10n.tr("action.markdownToRichText"), systemImage: "doc.richtext")
            }
            Button {
                applyTextTransform(MarkdownTextConverter.toPlainText, clearsMarkdownLabel: true)
            } label: {
                Label(L10n.tr("action.markdownToPlain"), systemImage: "doc.plaintext")
            }
            Button {
                applyTextTransform(MarkdownTextConverter.removeEmptyLines)
            } label: {
                Label(L10n.tr("action.removeEmptyLines"), systemImage: "rectangle.compress.vertical")
            }
        } label: {
            pillToolbarLabel("wand.and.stars")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .pointerCursor()
    }

    @ViewBuilder
    private var editButtons: some View {
        if isEditing {
            Button { saveEdit() } label: {
                Label(L10n.tr("action.save"), systemImage: "square.and.arrow.down")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(editingContent.isEmpty ? Color.accentColor.opacity(0.45) : Color.accentColor, in: Capsule())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("s", modifiers: .command)
            .disabled(editingContent.isEmpty)
            .pointerCursor()

            Button { cancelEdit() } label: {
                pillToolbarLabel("arrow.uturn.backward", title: L10n.tr("action.cancel"))
            }
            .buttonStyle(.plain)
            .pointerCursor()
        } else {
            Button { enterEditMode() } label: {
                pillToolbarLabel("pencil", title: L10n.tr("action.edit"))
            }
            .buttonStyle(.plain)
            .pointerCursor()
        }
    }

    private func copyInspectorValue(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        pasteboard.markAsPasteMemoWrite()
        clipboardManager.lastChangeCount = pasteboard.changeCount
        NotificationCenter.default.post(name: Notification.Name("copyItemFromDetail"), object: nil)
    }

    private func enterEditMode() {
        editingContent = item.content
        isEditing = true
    }

    private func cancelEdit() {
        isEditing = false
        editingContent = ""
    }

    private func saveEdit() {
        // 清空了就不存：空条目粘不出任何东西，也不是用户想要的结果
        guard !editingContent.isEmpty else { return }
        clipboardManager.applyEditedContent(editingContent, to: item, context: modelContext)
        RichTextCache.shared.invalidate(itemID: item.itemID)
        isEditing = false
        textRefreshID = UUID()
    }

    /// 对当前剪贴条目应用单步文本转换（如 Markdown 转纯文本、删除空行），
    /// 走与手动编辑保存相同的持久化路径，确保后续粘贴直接输出转换后的文本内容。
    private func applyTextTransform(
        _ transform: (String) -> String, clearsMarkdownLabel: Bool = false
    ) {
        let transformed = transform(item.content)
        guard transformed != item.content else { return }

        item.content = transformed
        // 若 Markdown 格式已被清洗，移除 Markdown 语言徽标并恢复为普通文本类型
        if clearsMarkdownLabel, item.codeLanguage == CodeLanguage.markdown.rawValue {
            item.codeLanguage = nil
            if item.contentType == .code { item.contentType = .text }
        }
        item.resetStaleSnapshots()
        item.displayTitle = ClipItem.buildTitle(
            content: item.content,
            contentType: item.contentType,
            imageData: item.imageData,
            filePaths: item.filePaths
        )
        // 敏感标记只升不降，防止文本清洗误消敏感标记
        item.isSensitive = item.isSensitive || SensitiveDetector.isSensitive(
            content: item.content,
            sourceAppBundleID: nil,
            contentType: item.contentType
        )
        RichTextCache.shared.invalidate(itemID: item.itemID)
        ClipItemStore.saveAndNotifyContent(modelContext)
        textRefreshID = UUID()
    }

    /// Markdown → 富文本：`content` 存去标记纯文本（纯文本目标 / 纯文本粘贴用），
    /// `richTextData` 存带样式 RTF（富文本目标粘贴时保留标题、粗体等排版）。
    /// 先 reset 再写入新富文本，避免旧快照回放出转换前的内容。
    private func applyMarkdownRichText() {
        guard let layers = MarkdownTextConverter.toRichTextLayers(item.content),
              layers.plainText != item.content
        else { return }

        item.content = layers.plainText
        if item.codeLanguage == CodeLanguage.markdown.rawValue {
            item.codeLanguage = nil
            if item.contentType == .code { item.contentType = .text }
        }
        item.resetStaleSnapshots()
        item.richTextData = layers.rtfData
        item.richTextType = "rtf"
        item.displayTitle = ClipItem.buildTitle(
            content: item.content,
            contentType: item.contentType,
            imageData: item.imageData,
            filePaths: item.filePaths
        )
        // 敏感标记只升不降，防止格式转换误消敏感标记
        item.isSensitive = item.isSensitive || SensitiveDetector.isSensitive(
            content: item.content,
            sourceAppBundleID: nil,
            contentType: item.contentType
        )
        RichTextCache.shared.invalidate(itemID: item.itemID)
        ClipItemStore.saveAndNotifyContent(modelContext)
        textRefreshID = UUID()
    }

    // MARK: - Content Preview

    @ViewBuilder
    private var contentPreview: some View {
        if item.contentType == .image {
            if item.content != "[Image]", !item.isSingleFileBackedImage {
                // 多张图片一次复制：与快捷面板一致，列出全部文件而非只渲染第一张
                filePreview
            } else if ClipImagePreviewSource.resolve(from: item) != nil {
                zoomableImagePreview
            } else if item.content != "[Image]", item.imageData == nil {
                filePreview
            } else {
                zoomableImagePreview
            }
        } else {
            contentPreviewByType
        }
    }

    @ViewBuilder
    private var contentPreviewByType: some View {
        switch item.contentType {
        case .link:
            linkPreview
        case .video:
            if isSingleVideo { videoPreview } else { filePreview }
        case .audio:
            if isSingleFile { audioPreview } else { filePreview }
        case .file, .document, .archive, .application:
            filePreview
        case .color:
            colorPreview
        case .mixed:
            mixedPreview
        default:
            textPreviewContent
        }
    }

    @ViewBuilder
    private var mixedPreview: some View {
        let paths = (item.filePaths ?? "")
            .components(separatedBy: "\n")
            .filter { !$0.isEmpty }
        let hasText = !item.content.isEmpty && item.content != "[Mixed]"

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if hasText {
                    GlassCard(padding: 12, cornerRadius: PasteMemoVisualStyle.cardRadius) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L10n.tr("mixed.section.text"))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Text(item.content)
                                .font(.system(size: 13))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                    }
                }

                if let data = item.imageData,
                   let image = ImageCache.shared.thumbnail(for: data, key: "\(item.itemID)_mixed_detail", size: 480) ?? NSImage(data: data) {
                    GlassCard(padding: 12, cornerRadius: PasteMemoVisualStyle.cardRadius) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L10n.tr("mixed.section.image"))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Image(nsImage: image)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(maxWidth: .infinity, maxHeight: 260)
                                .clipShape(RoundedRectangle(cornerRadius: PasteMemoVisualStyle.rowRadius, style: .continuous))
                        }
                    }
                }

                if !paths.isEmpty {
                    GlassCard(padding: 12, cornerRadius: PasteMemoVisualStyle.cardRadius) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L10n.tr("mixed.section.files", paths.count))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            LazyVStack(alignment: .leading, spacing: 4) {
                                ForEach(Array(paths.enumerated()), id: \.offset) { _, path in
                                    FileRow(path: path)
                                }
                            }
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private var isSingleFile: Bool {
        item.contentType.isFileBased && item.contentType != .image && !item.content.contains("\n")
    }

    private var detailTitle: String {
        guard item.contentType.isFileBased, item.contentType != .image else { return item.contentType.label }
        let paths = item.content.components(separatedBy: "\n").filter { !$0.isEmpty }
        guard let first = paths.first else { return item.contentType.label }
        let name = URL(fileURLWithPath: first).lastPathComponent
        if paths.count > 1 {
            return "\(name) +\(paths.count - 1)"
        }
        return name
    }

    private var isSingleVideo: Bool {
        item.contentType == .video && !item.content.contains("\n")
    }

    private var audioPreview: some View {
        AudioPlayerView(
            path: item.content.trimmingCharacters(in: .whitespacesAndNewlines),
            iconSize: 64,
            nameFont: .system(size: 15, weight: .medium)
        )
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var videoPreview: some View {
        VideoThumbnailView(
            path: item.content.trimmingCharacters(in: .whitespacesAndNewlines),
            storedThumbnail: item.imageData
        )
            .frame(maxHeight: 400)
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var editableTextPreview: some View {
        ClipTextEditor(
            hasRichText: item.richTextData != nil,
            text: editingContent,
            onTextChange: { editingContent = $0 },
            onEscape: { cancelEdit() }
        )
    }

    @State private var textRefreshID = UUID()

    private var textPreviewContent: some View {
        NativeTextView(
            text: item.content,
            richTextData: item.richTextData,
            richTextType: item.richTextType,
            allowRichRender: richTextPreviewEnabled,
            itemID: item.itemID
        )
            .id("\(item.persistentModelID)-\(textRefreshID)-\(item.content.hashValue)")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @State private var colorDisplayFormat: ColorFormat?
    @State private var pickerColor: Color = .white
    /// 标记当前是否由此颜色条目主动唤起系统取色面板，防止设置页取色器通知跨窗口串改条目内容
    @State private var isPickingItemColor = false

    @ViewBuilder
    private var colorPreview: some View {
        if let parsed = ColorConverter.parse(item.content) {
            let displayFmt = colorDisplayFormat ?? parsed.originalFormat
            VStack(spacing: 16) {
                Circle()
                    .fill(Color(nsColor: parsed.nsColor))
                    .frame(width: 120, height: 120)
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
                    .shadow(color: Color(nsColor: parsed.nsColor).opacity(0.4), radius: 16, y: 6)
                    .onTapGesture {
                        isPickingItemColor = true
                        NSApp.activate(ignoringOtherApps: true)
                        let panel = NSColorPanel.shared
                        panel.color = parsed.nsColor
                        panel.setTarget(nil)
                        panel.level = .floating
                        panel.orderFrontRegardless()
                    }
                    .onReceive(NotificationCenter.default.publisher(for: NSColorPanel.colorDidChangeNotification)) { _ in
                        guard isPickingItemColor else { return }
                        let nsC = NSColorPanel.shared.color.usingColorSpace(.sRGB) ?? NSColorPanel.shared.color
                        let updated = ColorConverter.from(nsColor: nsC)
                        let fmt = colorDisplayFormat ?? parsed.originalFormat
                        item.content = updated.formatted(fmt)
                        item.displayTitle = item.content
                        item.resetStaleSnapshots()
                        ClipItemStore.saveAndNotifyContent(modelContext)
                    }

                Text(parsed.formatted(displayFmt))
                    .font(.system(size: 16, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)

                HStack(spacing: 8) {
                    ForEach(ColorFormat.allCases, id: \.self) { fmt in
                        Button {
                            colorDisplayFormat = fmt
                            item.content = parsed.formatted(fmt)
                            item.displayTitle = item.content
                            item.resetStaleSnapshots()
                            ClipItemStore.saveAndNotifyContent(modelContext)
                        } label: {
                            Text(fmt.rawValue)
                                .font(.system(size: 11, weight: .medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(
                                    displayFmt == fmt
                                        ? Color.accentColor.opacity(0.15)
                                        : Color.primary.opacity(0.05),
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear { pickerColor = Color(nsColor: parsed.nsColor) }
            .onDisappear { isPickingItemColor = false }
            .onChange(of: item.id) {
                colorDisplayFormat = nil
                isPickingItemColor = false
                if let p = ColorConverter.parse(item.content) {
                    pickerColor = Color(nsColor: p.nsColor)
                }
            }
        }
    }

    @ViewBuilder
    private var zoomableImagePreview: some View {
        ZoomableClipImagePreview(
            item: item,
            supplementalData: decodedLinkImageData,
            maxPixelSize: 1400,
            cornerRadius: 8
        )
    }

    @AppStorage("webPreviewEnabled") private var webPreviewEnabled = true
    @AppStorage("imageLinkPreviewEnabled") private var imageLinkPreviewEnabled = true
    @AppStorage("offlineModeEnabled") private var offlineModeEnabled = false
    @AppStorage("richTextPreviewEnabled") private var richTextPreviewEnabled = true

    @ViewBuilder
    private var linkPreview: some View {
        if item.prefersZoomableLinkImagePreview,
           ClipImagePreviewSource.resolve(from: item, supplementalData: decodedLinkImageData) != nil {
            zoomableImagePreview
                .task(id: item.persistentModelID) {
                    decodedLinkImageData = nil
                    guard item.imageData == nil,
                          DataImageURI.isBase64DataImageURI(item.content) else { return }
                    let content = item.content
                    let decoded = await Task.detached(priority: .userInitiated) {
                        DataImageURI.decodedImageData(from: content)
                    }.value
                    guard !Task.isCancelled else { return }
                    decodedLinkImageData = decoded
                }
        } else if let url = item.resolvedURL {
            if !offlineModeEnabled,
               (imageLinkPreviewEnabled && LinkMetadataFetcher.isImageURL(item.content)) || webPreviewEnabled {
                linkWebPreview(url: url)
            } else {
                linkStaticPreview(url: url)
            }
        }
    }

    @State private var isLinkButtonHovered = false

    @ViewBuilder
    private func linkStaticPreview(url: URL) -> some View {
        VStack(spacing: 12) {
            if let img = validFavicon(minSize: 32) {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 64, height: 64)
            } else {
                Image(systemName: "globe")
                    .font(.system(size: 48, weight: .light))
                    .foregroundStyle(.secondary)
                    .frame(width: 64, height: 64)
            }

            Text(url.absoluteString)
                .font(.system(size: 13))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)

            if let title = item.linkTitle {
                Text(title)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Button {
                NSWorkspace.shared.open(url)
            } label: {
                HStack(spacing: 4) {
                    Image(nsImage: defaultBrowserIcon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 16, height: 16)
                    Text(L10n.tr("detail.openInBrowser"))
                        .font(.system(size: 12))
                }
                .foregroundStyle(isLinkButtonHovered ? .primary : .secondary)
            }
            .buttonStyle(.plain)
            .onHover { isLinkButtonHovered = $0 }
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private func validFavicon(minSize: CGFloat) -> NSImage? {
        guard let data = item.faviconData, let img = NSImage(data: data) else { return nil }
        let size = img.representations.first.map { CGFloat(max($0.pixelsWide, $0.pixelsHigh)) } ?? max(img.size.width, img.size.height)
        return size >= minSize ? img : nil
    }

    private var defaultBrowserIcon: NSImage {
        guard let browserURL = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://")!) else {
            return NSWorkspace.shared.icon(for: .html)
        }
        return NSWorkspace.shared.icon(forFile: browserURL.path)
    }

    @ViewBuilder
    private func linkWebPreview(url: URL) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                if let data = item.faviconData, let img = NSImage(data: data) {
                    Image(nsImage: img)
                        .resizable()
                        .frame(width: 14, height: 14)
                } else {
                    Image(systemName: "link")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Text(item.content)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .textSelection(.enabled)
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help(L10n.tr("detail.openInBrowser"))
                Spacer()
            }
            .padding(.bottom, 10)

            WebPreviewView(url: url)
                .id(url)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var filePreview: some View {
        let paths = item.content.components(separatedBy: "\n").filter { !$0.isEmpty }
        if paths.count == 1, let path = paths.first {
            SingleFilePreview(path: path, iconSize: 64, nameFont: .system(size: 15, weight: .medium))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // Lazy on purpose: multi-thousand-file Finder copies would otherwise build
            // every FileRow (icon lookup each) in one body pass and freeze the app.
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(Array(paths.enumerated()), id: \.offset) { index, path in
                    FileRow(path: path, listThumbnail: index == 0 ? item.listThumbnailOfFirstFile : nil)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    // MARK: - Phone Preview

    private var phonePreview: some View {
        let number = item.content.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(spacing: 24) {
            Image(systemName: "phone.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(.mint)

            Text(number)
                .font(.system(size: 28, weight: .semibold, design: .rounded))
                .textSelection(.enabled)

            HStack(spacing: 20) {
                detailPhoneButton(
                    icon: "phone.fill",
                    label: L10n.tr("phone.call"),
                    color: .green
                ) {
                    if let url = URL(string: "tel:\(number)") {
                        NSWorkspace.shared.open(url)
                    }
                }

                detailPhoneButton(
                    icon: "message.fill",
                    label: L10n.tr("phone.message"),
                    color: .blue
                ) {
                    if let url = URL(string: "sms:\(number)") {
                        NSWorkspace.shared.open(url)
                    }
                }

                detailPhoneButton(
                    icon: "doc.on.doc.fill",
                    label: L10n.tr("phone.copy"),
                    color: .orange
                ) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(number, forType: .string)
                }
            }
        }
    }

    private func detailPhoneButton(icon: String, label: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 18))
                    .foregroundStyle(color)
                    .frame(width: 48, height: 48)
                    .background(color.opacity(0.1), in: Circle())
                Text(label)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    // MARK: - Properties Card

    private var propertiesCard: some View {
        ClipPropertiesView(item: item, fontSize: 12) { path in
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.clear)
    }

    private var ocrCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("OCR")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.14), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.5))
                Text(ocrStatusText)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if let text = item.ocrText, !text.isEmpty {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("action.copied"), icon: .success))
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 10))
                            Text(L10n.tr("detail.ocr.copy"))
                                .font(.system(size: 11, weight: .medium))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                if OCRTaskCoordinator.shared.canRetry(item: item) {
                    Button {
                        OCRTaskCoordinator.shared.retry(itemID: item.itemID)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10))
                            Text(L10n.tr("detail.ocr.retry"))
                                .font(.system(size: 11, weight: .medium))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)

            Group {
                if let text = item.ocrText, !text.isEmpty {
                    // 与快捷面板 OCR 卡片同一方案：TextKit 惰性排版（长文本不进
                    // SwiftUI 布局循环），全文显示，高度贴内容、120pt 封顶滚动。
                    NativeTextView(
                        text: text,
                        allowRichRender: false,
                        itemID: item.itemID,
                        fontSize: 12,
                        textColor: .labelColor
                    )
                    .id(item.persistentModelID)
                    .frame(height: ocrCardWidth > 0
                        ? min(max(NativeTextView.measuredHeight(text: text, width: ocrCardWidth, fontSize: 12), 36), 120)
                        : 56)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.width
                    } action: { width in
                        ocrCardWidth = width
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                } else {
                    Text(ocrEmptyText)
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, minHeight: 56, alignment: .topLeading)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 10)
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: PasteMemoVisualStyle.cardRadius, style: .continuous)
                .fill(.thinMaterial)
                .opacity(colorScheme == .dark ? 0.65 : 0.78)
                .overlay(
                    RoundedRectangle(cornerRadius: PasteMemoVisualStyle.cardRadius, style: .continuous)
                        .strokeBorder(PasteMemoVisualStyle.specularRimGradient(isDark: colorScheme == .dark), lineWidth: 0.65)
                )
        )
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var ocrStatusText: String {
        switch item.resolvedOCRStatus {
        case .pending:
            return L10n.tr("detail.ocr.pending")
        case .processing:
            return L10n.tr("detail.ocr.processing")
        case .done:
            return L10n.tr("detail.ocr.ready")
        case .failed:
            return item.ocrErrorMessage ?? L10n.tr("detail.ocr.failed")
        case .skipped:
            return item.ocrText?.isEmpty == false ? L10n.tr("detail.ocr.ready") : L10n.tr("detail.ocr.empty")
        }
    }

    private var ocrEmptyText: String {
        switch item.resolvedOCRStatus {
        case .failed:
            return L10n.tr("detail.ocr.failed")
        case .processing, .pending:
            return L10n.tr("detail.ocr.processing")
        case .done, .skipped:
            return L10n.tr("detail.ocr.empty")
        }
    }

}

// MARK: - File Row with Hover

struct FileRow: View {
    let path: String
    /// The thumbnail the clip's list row already decoded, when this row is that same image
    /// (the first file of a multi-image clip) — shown as is, nothing generated.
    var listThumbnail: NSImage? = nil
    var onOpenInFinder: (() -> Void)?
    @State private var isHovered = false
    /// Image files show a thumbnail instead of the file icon, loaded in the background (see
    /// `ImageCache.fileThumbnail`); the icon stands in until it's there.
    @State private var thumbnail: NSImage?

    private static let THUMBNAIL_SIZE: CGFloat = 32

    private var isImageFile: Bool {
        ClipboardManager.IMAGE_EXTENSIONS.contains(URL(fileURLWithPath: path).pathExtension.lowercased())
    }

    var body: some View {
        HStack(spacing: 8) {
            if let thumb = listThumbnail ?? thumbnail
                ?? (isImageFile ? ImageCache.shared.cachedFileThumbnail(forPath: path, size: Self.THUMBNAIL_SIZE) : nil) {
                Image(nsImage: thumb)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 20, height: 20)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
            } else {
                Image(nsImage: systemIcon(forFile: path))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 20, height: 20)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(URL(fileURLWithPath: path).lastPathComponent)
                    .font(.system(size: 13, weight: .regular))
                    .lineLimit(1)
                Text(path)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Spacer()
            if isHovered {
                Button {
                    onOpenInFinder?()
                    NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: URL(fileURLWithPath: path).deletingLastPathComponent().path)
                } label: {
                    HStack(spacing: 4) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app"))
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 14, height: 14)
                        Text(L10n.tr("detail.openInFinder"))
                            .font(.system(size: 11, weight: .medium))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4.5)
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: 6.5)
                .fill(isHovered ? Color.primary.opacity(0.06) : Color.clear)
        )
        .onHover { isHovered = $0 }
        .task(id: path) {
            thumbnail = nil
            guard isImageFile, listThumbnail == nil,
                  ImageCache.shared.cachedFileThumbnail(forPath: path, size: Self.THUMBNAIL_SIZE) == nil else { return }
            let path = path
            let size = Self.THUMBNAIL_SIZE
            let loaded = await Task.detached(priority: .utility) {
                ImageCache.shared.fileThumbnail(forPath: path, size: size)
            }.value
            if !Task.isCancelled { thumbnail = loaded }
        }
    }
}

// MARK: - Single File Preview (Centered)

struct SingleFilePreview: View {
    let path: String
    var iconSize: CGFloat = 64
    var nameFont: Font = .system(size: 15, weight: .semibold)
    /// Optional keyboard hint (e.g. "⌘O") shown next to the reveal button. The
    /// Quick Panel passes this so users see the shortcut; the main window omits it.
    var shortcutHint: String? = nil
    var onOpenInFinder: (() -> Void)?
    @State private var isButtonHovered = false

    private var finderAppIcon: NSImage {
        NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app")
    }

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: systemIcon(forFile: path))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: iconSize, height: iconSize)
                .shadow(color: .black.opacity(0.12), radius: 8, y: 3)

            Text(URL(fileURLWithPath: path).lastPathComponent)
                .font(nameFont)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)

            Text(path)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .padding(.horizontal, 24)

            Button {
                onOpenInFinder?()
                let resolved = (path as NSString).expandingTildeInPath
                NSWorkspace.shared.selectFile(resolved, inFileViewerRootedAtPath: URL(fileURLWithPath: resolved).deletingLastPathComponent().path)
            } label: {
                HStack(spacing: 6) {
                    Image(nsImage: finderAppIcon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 15, height: 15)
                    Text(L10n.tr("detail.openInFinder"))
                        .font(.system(size: 12, weight: .medium))
                    if let shortcutHint {
                        Text(shortcutHint)
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6.5)
                        .fill(isButtonHovered ? Color.primary.opacity(0.08) : Color.primary.opacity(0.04))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6.5)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                        )
                )
                .foregroundStyle(isButtonHovered ? Color.primary : Color.secondary)
            }
            .buttonStyle(.plain)
            .onHover { isButtonHovered = $0 }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
}

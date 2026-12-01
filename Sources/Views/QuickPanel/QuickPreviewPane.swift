import SwiftUI
import AVFoundation
import AppKit

struct QuickPreviewPane: View {
    let item: ClipItem
    var searchText: String = ""
    @Binding var isEditing: Bool
    @Environment(\.modelContext) private var modelContext
    @AppStorage(OCRTaskCoordinator.enableOCRKey) private var ocrEnabled = true
    @AppStorage("richTextPreviewEnabled") private var richTextPreviewEnabled = true
    @AppStorage(QuickPanelSettings.previewFontSizeKey) private var previewFontSizeStored = QuickPanelPreviewFontSize.defaultPoints
    @State private var allowHeavyPreview = false
    @State private var webPreviewReady = false
    @State private var cachedCodeSummary: CodePreviewSummary?
    @State private var dataURIImageData: Data?
    @State private var ocrCardWidth: CGFloat = 0
    @State private var editingContent = ""

    private var isEditableType: Bool {
        item.contentType == .text || item.contentType == .code
    }

    private var previewFontSize: CGFloat {
        QuickPanelPreviewFontSize.resolvedPoints(previewFontSizeStored)
    }

    /// OCR 卡片略小于正文，避免抢图面；下限 10pt 保证可读。
    private var ocrFontSize: CGFloat {
        max(previewFontSize - 1, 10)
    }

    struct CodePreviewSummary: Equatable {
        let language: CodeLanguage
        let lineCount: Int
        let characterCount: Int
        let snippet: String
        let isTruncated: Bool
        let supportsExpandedPreview: Bool
    }

    private var isContentImage: Bool {
        // 多图文件条目虽然带（第一张的）缩略图，但必须落到 previewContent 的
        // 文件列表分支，不能被这里的单图快速路径短路（否则预览只显示第一张，误导）。
        item.contentType == .image && item.imageData != nil && !item.isMultiFileImage
    }

    private var isSingleFile: Bool {
        item.contentType.isFileBased && item.contentType != .image && !item.content.contains("\n")
    }

    private var isSingleVideo: Bool {
        item.contentType == .video && !item.content.contains("\n")
    }

    /// Absolute path when a `.text` clip is itself an existing filesystem path,
    /// so the preview can render it as a revealable file (see `quickContentArea`).
    private var recognizedTextPath: String? {
        item.contentType == .text ? item.revealableFinderPath : nil
    }

    private var heavyPreviewDelay: Duration {
        switch item.contentType {
        case .code, .link:
            return .milliseconds(260)
        default:
            return .milliseconds(120)
        }
    }

    private var codeSummary: CodePreviewSummary {
        // For huge payloads, buildCodeSummary splits the whole string by
        // newlines — a 10 MB paste can block the main thread for hundreds
        // of ms per render. We lazily cache the result and compute it off
        // the main actor in `.task(id:)`; a lightweight fallback is used
        // only on the very first render.
        if let cached = cachedCodeSummary {
            return cached
        }
        return Self.cheapCodeSummary(text: item.content, language: item.resolvedCodeLanguage)
    }

    /// O(preview limit) summary used as an instant placeholder while the
    /// detached task computes the real summary. It never scans the full
    /// content, so even multi-megabyte items stay responsive.
    static func cheapCodeSummary(
        text: String,
        language: CodeLanguage?,
        previewLineLimit: Int = 8,
        previewCharacterLimit: Int = 420
    ) -> CodePreviewSummary {
        let resolvedLanguage = language ?? .unknown
        let head = String(text.prefix(previewCharacterLimit * 2))
        let lines = head.components(separatedBy: .newlines)
        let previewLines = Array(lines.prefix(previewLineLimit)).joined(separator: "\n")
        var snippet = String(previewLines.prefix(previewCharacterLimit))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let textCount = text.count
        let approxTruncated = text.count > head.count || lines.count > previewLineLimit
        if approxTruncated, !snippet.isEmpty, !snippet.hasSuffix("…") {
            snippet += "…"
        }
        return CodePreviewSummary(
            language: resolvedLanguage,
            lineCount: max(lines.count, 1),
            characterCount: textCount,
            snippet: snippet,
            isTruncated: approxTruncated,
            supportsExpandedPreview: false
        )
    }

    private var quickInspections: [ClipQuickInspection] {
        ClipQuickInspector.inspect(
            content: item.content,
            contentType: item.contentType,
            isSensitive: item.isSensitive
        )
    }

    @ViewBuilder
    var body: some View {
        if item.isDeleted || item.modelContext == nil { EmptyView() } else {
        VStack(spacing: 0) {
            if isEditableType {
                // zIndex：tooltip 气泡向下探进正文区，要压在后面的兄弟视图之上
                editToolbar
                    .zIndex(1)
                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.5)
            }

            if !isEditing, !quickInspections.isEmpty {
                ClipQuickInspectorBar(
                    inspections: quickInspections,
                    onCopy: { copyInspectorText($0) },
                    onReplace: isEditableType ? { text in applyTextTransform({ _ in text }) } : nil
                )
            }

            Group {
                if isEditing {
                    editableContentArea
                } else if item.isSensitive {
                    SensitiveMask { quickContentArea }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    quickContentArea
                }
            }
            // 不铺底色：面板整体是一块 Liquid Glass，这里再压一层 4% 暗色会让预览区
            // 比搜索框/标签区暗一档，看着像两块拼起来的背景。
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)

            propertiesSection
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: item.persistentModelID) {
            cancelEdit()
        }
        .onChange(of: isEditing) {
            editingContent = isEditing ? item.content : ""
        }
        .onAppear {
            if isEditing { editingContent = item.content }
        }
        .task(id: item.persistentModelID) {
            allowHeavyPreview = false
            webPreviewReady = false
            cachedCodeSummary = nil
            dataURIImageData = nil
            retryLinkMetadataIfNeeded()

            if item.contentType == .code {
                let content = item.content
                let lang = item.resolvedCodeLanguage
                let summary = await Task.detached(priority: .userInitiated) {
                    QuickPreviewPane.buildCodeSummary(text: content, language: lang)
                }.value
                if !Task.isCancelled {
                    cachedCodeSummary = summary
                }
            }

            try? await Task.sleep(for: heavyPreviewDelay)
            guard !Task.isCancelled else { return }
            allowHeavyPreview = true

            if item.contentType == .link,
               shouldRenderBase64DataImagePreview,
               item.imageData == nil {
                // Legacy fallback: pre-existing clips without `imageData` need the
                // URI string decoded once. New clips already have bytes in
                // `imageData` from capture-time pre-decode, so we skip this path.
                let content = item.content
                let decoded = await Task.detached(priority: .userInitiated) {
                    DataImageURI.decodedImageData(from: content)
                }.value
                guard !Task.isCancelled else { return }
                dataURIImageData = decoded
            }
        }
        } // zombie-object guard: isDeleted alone is unsafe after deleteAndNotify — see QuickPanelView.swift
    }

    private var editToolbar: some View {
        HStack(spacing: 8) {
            Image(systemName: item.contentType == .code ? "chevron.left.forwardslash.chevron.right" : "text.alignleft")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)

            Text(item.contentType == .code ? L10n.tr("type.code") : L10n.tr("type.text"))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)

            Spacer()

            if isEditing {
                Button {
                    cancelEdit()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
                .modifier(HoverTooltip(text: L10n.tr("action.cancel")))

                Button {
                    saveEdit()
                } label: {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(editingContent.isEmpty)
                .keyboardShortcut("s", modifiers: .command)
                .modifier(HoverTooltip(text: L10n.tr("action.save"), highlight: false, anchorsTrailing: true))
            } else {
                Button {
                    applyMarkdownRichText()
                } label: {
                    Image(systemName: "doc.richtext")
                        .font(.system(size: 11.5, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
                .modifier(HoverTooltip(text: L10n.tr("action.markdownToRichText")))

                Button {
                    applyTextTransform(MarkdownTextConverter.toPlainText, clearsMarkdownLabel: true)
                } label: {
                    Image(systemName: "doc.plaintext")
                        .font(.system(size: 11.5, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
                .modifier(HoverTooltip(text: L10n.tr("action.markdownToPlain")))

                Button {
                    applyTextTransform(MarkdownTextConverter.removeEmptyLines)
                } label: {
                    Image(systemName: "rectangle.compress.vertical")
                        .font(.system(size: 11.5, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
                .modifier(HoverTooltip(text: L10n.tr("action.removeEmptyLines")))

                Button {
                    enterEditMode()
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 11.5, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
                .modifier(HoverTooltip(text: L10n.tr("action.edit"), anchorsTrailing: true))
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(Color.primary.opacity(isEditing ? 0.045 : 0.02))
    }

    private var editableContentArea: some View {
        NativeTextView(
            text: editingContent,
            isEditable: true,
            autoFocus: true,
            onTextChange: { editingContent = $0 },
            onEscape: { cancelEdit() }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(10)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.55))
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
        guard !editingContent.isEmpty else {
            NSSound.beep()
            return
        }
        guard editingContent != item.content else {
            cancelEdit()
            return
        }

        item.content = editingContent
        item.resetStaleSnapshots()
        item.displayTitle = ClipItem.buildTitle(
            content: item.content,
            contentType: item.contentType,
            imageData: item.imageData,
            filePaths: item.filePaths
        )
        // 敏感标记只升不降，防止编辑后意外解除用户手动设置的安全遮罩
        item.isSensitive = item.isSensitive || SensitiveDetector.isSensitive(
            content: item.content,
            sourceAppBundleID: nil,
            contentType: item.contentType
        )
        RichTextCache.shared.invalidate(itemID: item.itemID)
        ClipItemStore.saveAndNotifyContent(modelContext)
        isEditing = false
        editingContent = ""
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
    }

    @ViewBuilder
    private var quickContentArea: some View {
        if isContentImage {
            imagePreviewWithOCR
        } else if isSingleVideo {
            videoPreview
                .padding(10)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if item.contentType == .audio, !item.content.contains("\n") {
            AudioPlayerView(
                path: item.content.trimmingCharacters(in: .whitespacesAndNewlines),
                iconSize: 48,
                nameFont: .system(size: 13, weight: .medium),
                onOpenInFinder: { QuickPanelWindowController.shared.dismiss() }
            )
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if item.contentType == .code {
            codePreview
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let textPath = recognizedTextPath {
            // Plain-text clip whose content is an existing filesystem path → show it
            // like a file so users can reveal it in Finder (⌘O), same as `.file` clips.
            SingleFilePreview(
                path: textPath,
                iconSize: 48,
                nameFont: .system(size: 13, weight: .medium),
                shortcutHint: "⌘O",
                onOpenInFinder: { QuickPanelWindowController.shared.dismiss() }
            )
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let smsText = item.smsMessageText, item.contentType == .text {
            // 短信验证码条目:大号显示码 + 短信原文,不走普通文本渲染
            SMSCodePreview(code: item.content, message: smsText, messageFontSize: previewFontSize)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if item.contentType == .text {
            previewContent
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if item.contentType == .color {
            colorPreview
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if item.contentType == .link {
            linkPreview
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if item.contentType == .phone {
            phonePreview
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if item.contentType == .image, item.isSingleFileBackedImage,
                  ClipImagePreviewSource.resolve(from: item) != nil {
            imagePreviewWithOCR
        } else if isSingleFile {
            SingleFilePreview(
                path: item.content.trimmingCharacters(in: .whitespacesAndNewlines),
                iconSize: 48,
                nameFont: .system(size: 13, weight: .medium),
                shortcutHint: "⌘O",
                onOpenInFinder: { QuickPanelWindowController.shared.dismiss() }
            )
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if item.contentType == .mixed {
            mixedPreview
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) { previewContent }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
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
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.tr("mixed.section.text"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text(item.content)
                            .font(.system(size: previewFontSize))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: PasteMemoVisualStyle.cardRadius, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                    )
                }

                if let data = item.imageData,
                   let thumb = ImageCache.shared.thumbnail(for: data, key: "\(item.itemID)_mixed_quick", size: 320) ?? NSImage(data: data) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.tr("mixed.section.image"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Image(nsImage: thumb)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: 200)
                            .clipShape(RoundedRectangle(cornerRadius: PasteMemoVisualStyle.rowRadius, style: .continuous))
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: PasteMemoVisualStyle.cardRadius, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                    )
                }

                if !paths.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.tr("mixed.section.files", paths.count))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(paths.enumerated()), id: \.offset) { _, path in
                                FileRow(
                                    path: path,
                                    onOpenInFinder: { QuickPanelWindowController.shared.dismiss() }
                                )
                            }
                        }
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: PasteMemoVisualStyle.cardRadius, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                    )
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private func copyInspectorText(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("action.copied"), icon: .success))
    }

    @ViewBuilder
    private var previewContent: some View {
        if item.contentType == .image {
            if item.content != "[Image]", !item.isSingleFileBackedImage {
                // 多张图片一次复制（Finder 多选）：与多文件条目一致，列出全部文件。
                // 不走单图渲染——sourceImageFileURL 只会解析到第一张，预览会误导。
                filePreview
            } else if ClipImagePreviewSource.resolve(from: item) != nil {
                imagePreview
            } else if item.content != "[Image]", item.imageData == nil {
                filePreview
            } else {
                imagePreview
            }
        } else {
            switch item.contentType {
            case .video:
                if isSingleVideo { videoPreview } else { filePreview }
            case .audio:
                if isSingleFile { audioPreview } else { filePreview }
            case .file, .document, .archive, .application:
                filePreview
            case .color:
                colorPreview
            default:
                NativeTextView(
                    text: item.content,
                    richTextData: item.richTextData,
                    richTextType: item.richTextType,
                    allowRichRender: richTextPreviewEnabled && allowHeavyPreview,
                    itemID: item.itemID,
                    // 仅对纯文本类型启用搜索高亮，避免在 code / link / mixed 等
                    // 特殊渲染路径上意外染色（rich-text 分支本身已忽略 searchText）
                    searchText: item.contentType == .text ? searchText : "",
                    fontSize: previewFontSize,
                    hidesScrollerTrack: true
                )
                    .id(item.persistentModelID)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @State private var colorDisplayFormat: ColorFormat?

    @ViewBuilder
    private var colorPreview: some View {
        if let parsed = ColorConverter.parse(item.content) {
            let displayFmt = colorDisplayFormat ?? parsed.originalFormat
            VStack(spacing: 12) {
                Circle()
                    .fill(Color(nsColor: parsed.nsColor))
                    .frame(width: 64, height: 64)
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
                    .shadow(color: Color(nsColor: parsed.nsColor).opacity(0.4), radius: 8, y: 3)

                Text(parsed.formatted(displayFmt))
                    .font(.system(size: previewFontSize, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)

                HStack(spacing: 6) {
                    ForEach(ColorFormat.allCases, id: \.self) { fmt in
                        Button {
                            colorDisplayFormat = fmt
                            item.content = parsed.formatted(fmt)
                            item.displayTitle = item.content
                            item.resetStaleSnapshots()
                            ClipItemStore.saveAndNotifyContent(modelContext)
                        } label: {
                            Text(fmt.rawValue)
                                .font(.system(size: 10, weight: .medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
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
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .onChange(of: item.id) { colorDisplayFormat = nil }
        } else {
            // Fallback: show raw color text if parsing fails
            Text(item.content)
                .font(.system(size: previewFontSize, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
    }

    @ViewBuilder
    private var imagePreview: some View {
        ZoomableClipImagePreview(
            item: item,
            maxPixelSize: 900,
            thumbnailSize: 180,
            cornerRadius: 6,
            onDoubleClick: {
                QuickLookHelper.shared.openInPreviewApp(item: item)
            }
        )
        .pointerCursor()
    }

    private var imagePreviewWithOCR: some View {
        return VStack(spacing: 10) {
            imagePreview
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if ocrEnabled, let ocrText = item.ocrText, !ocrText.isEmpty {
                ocrSnippetCard(text: ocrText)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func ocrSnippetCard(text: String) -> some View {
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("OCR")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.14), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.5))
                Text(L10n.tr("quick.ocrMatch"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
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
            .padding(.horizontal, 12)
            .padding(.top, 10)

            NativeTextView(
                text: text,
                allowRichRender: false,
                itemID: item.itemID,
                searchText: searchText,
                fontSize: ocrFontSize,
                textColor: .secondaryLabelColor,
                hidesScrollerTrack: true
            )
            .id(item.persistentModelID)
            .frame(height: ocrCardWidth > 0
                ? min(max(NativeTextView.measuredHeight(text: text, width: ocrCardWidth, fontSize: ocrFontSize), 36), 120)
                : 56)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                ocrCardWidth = width
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
        }
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.primary.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var videoPreview: some View {
        VideoThumbnailView(
            path: item.content.trimmingCharacters(in: .whitespacesAndNewlines),
            storedThumbnail: item.imageData
        )
            .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private var audioPreview: some View {
        AudioPlayerView(
            path: item.content.trimmingCharacters(in: .whitespacesAndNewlines),
            iconSize: 48,
            nameFont: .system(size: 13, weight: .medium),
            onOpenInFinder: { QuickPanelWindowController.shared.dismiss() }
        )
    }


    @ViewBuilder
    private var filePreview: some View {
        let paths = item.content.components(separatedBy: "\n").filter { !$0.isEmpty }
        if paths.count == 1,
           item.contentType == .image,
           ClipImagePreviewSource.resolve(from: item) != nil {
            imagePreviewWithOCR
        } else if paths.count == 1, let path = paths.first {
            SingleFilePreview(
                path: path,
                iconSize: 48,
                nameFont: .system(size: 13, weight: .medium),
                onOpenInFinder: { QuickPanelWindowController.shared.dismiss() }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // Lazy on purpose: a Finder copy can carry thousands of paths (a 1,920-file
            // copy froze the panel for seconds), and each FileRow does an icon lookup.
            // The enclosing ScrollView only materialises the visible rows this way.
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(Array(paths.enumerated()), id: \.offset) { index, path in
                    FileRow(
                        path: path,
                        listThumbnail: index == 0 ? item.listThumbnailOfFirstFile : nil,
                        onOpenInFinder: { QuickPanelWindowController.shared.dismiss() }
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    @AppStorage("webPreviewEnabled") private var webPreviewEnabled = true
    @AppStorage("imageLinkPreviewEnabled") private var imageLinkPreviewEnabled = true
    @AppStorage("showLinkURL") private var showLinkURL = false
    @AppStorage("offlineModeEnabled") private var offlineModeEnabled = false

    @ViewBuilder
    private var linkPreview: some View {
        if shouldRenderBase64DataImagePreview {
            dataURIImagePreview
        } else if let url = item.resolvedURL {
            let webviewActive = ((imageLinkPreviewEnabled && LinkMetadataFetcher.isImageURL(item.content)) || webPreviewEnabled) && allowHeavyPreview && !offlineModeEnabled
            if webviewActive {
                ZStack {
                    // WebView 始终驻留，加载完成前透明
                    VStack(alignment: .leading, spacing: 0) {
                        linkSummaryHeader(url: url)
                            .padding(.horizontal, 14)
                            .padding(.top, 12)
                            .padding(.bottom, 10)

                        Divider().opacity(0.25)

                        WebPreviewView(url: url) { ready in
                            webPreviewReady = ready
                        }
                        .id(url)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .padding(.horizontal, 10)
                        .padding(.bottom, 10)
                    }
                    .opacity(webPreviewReady ? 1 : 0)

                    // 加载态只显示居中大卡，不显示上方 header/按钮
                    if !webPreviewReady {
                        linkStaticPreview(url: url)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 10)
                    }
                }
            } else {
                linkStaticPreview(url: url)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 10)
            }
        } else {
            NativeTextView(
                text: item.content,
                richTextData: item.richTextData,
                richTextType: item.richTextType,
                allowRichRender: richTextPreviewEnabled && allowHeavyPreview,
                itemID: item.itemID,
                fontSize: previewFontSize,
                hidesScrollerTrack: true
            )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(14)
        }
    }

    private var shouldRenderBase64DataImagePreview: Bool {
        guard imageLinkPreviewEnabled || webPreviewEnabled else { return false }
        // `imageData` set on a `.link` clip means capture-time pre-decode of a
        // base64 data URI — fast path, no need to materialize the URI string here.
        if item.imageData != nil { return true }
        return DataImageURI.isBase64DataImageURI(item.content)
    }

    private var dataURIImagePreview: some View {
        ZoomableClipImagePreview(
            item: item,
            supplementalData: dataURIImageData,
            maxPixelSize: 900,
            thumbnailSize: 180,
            cornerRadius: 6,
            onDoubleClick: {
                QuickLookHelper.shared.openInPreviewApp(item: item)
            }
        )
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .pointerCursor()
    }

    // MARK: - Link Static Preview

    @State private var isLinkButtonHovered = false

    @ViewBuilder
    private var codePreview: some View {
        let summary = codeSummary

        if allowHeavyPreview, summary.supportsExpandedPreview {
            CodePreviewView(
                code: item.content,
                language: item.resolvedCodeLanguage,
                deferredHighlightDelayMs: 120,
                maximumHighlightedCharacters: 12_000,
                fontSize: previewFontSize,
                hidesScrollerTrack: true
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                Text(summary.snippet)
                    .font(.system(size: previewFontSize, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func linkSummaryHeader(url: URL) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                if let img = validFavicon(minSize: 24) {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 28, height: 28)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
                } else {
                    Image(systemName: "globe")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        quickMetadataBadge(Self.displayHost(for: url))
                        if let scheme = url.scheme?.uppercased(), !scheme.isEmpty {
                            quickMetadataBadge(scheme)
                        }

                        Spacer(minLength: 8)

                        Button {
                            NSWorkspace.shared.open(url)
                        } label: {
                            HStack(spacing: 4) {
                                Image(nsImage: defaultBrowserIcon)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: 14, height: 14)
                                Text(L10n.tr("detail.openInBrowser"))
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if let title = item.linkTitle, !title.isEmpty {
                        Text(title)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Text(url.absoluteString)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private func quickMetadataBadge(_ text: String) -> some View {
        let hasLowercase = text.contains(where: { $0.isLowercase })
        return Text(text)
            .font(.system(size: hasLowercase ? 11.5 : 10, weight: .semibold, design: .rounded))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.primary.opacity(0.05))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
                    )
            )
    }

    @ViewBuilder
    private func linkStaticPreview(url: URL) -> some View {
        VStack(spacing: 12) {
            if let img = validFavicon(minSize: 32) {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
                    .shadow(color: .black.opacity(0.1), radius: 8, y: 3)
            } else {
                Image(systemName: "globe")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(.secondary)
                    .frame(width: 52, height: 52)
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.primary.opacity(0.05))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
                            )
                    )
            }

            if let title = item.linkTitle, !title.isEmpty {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }

            HStack(spacing: 6) {
                quickMetadataBadge(Self.displayHost(for: url))
                if let scheme = url.scheme?.uppercased(), !scheme.isEmpty {
                    quickMetadataBadge(scheme)
                }
            }

            Text(url.absoluteString)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)

            let path = Self.displayPath(for: url)
            if !path.isEmpty {
                Text(path)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Button {
                NSWorkspace.shared.open(url)
            } label: {
                HStack(spacing: 6) {
                    Image(nsImage: defaultBrowserIcon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 15, height: 15)
                    Text(L10n.tr("detail.openInBrowser"))
                        .font(.system(size: 12, weight: .medium))
                    Text("⌘O")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6.5)
                        .fill(isLinkButtonHovered ? Color.primary.opacity(0.08) : Color.primary.opacity(0.04))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6.5)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                        )
                )
                .foregroundStyle(isLinkButtonHovered ? Color.primary : Color.secondary)
            }
            .buttonStyle(.plain)
            .onHover { isLinkButtonHovered = $0 }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private func retryLinkMetadataIfNeeded() {
        guard item.contentType == .link,
              !DataImageURI.isDataImageURI(item.content),
              item.linkTitle == nil,
              let context = item.modelContext,
              let _ = URL(string: item.content.trimmingCharacters(in: .whitespacesAndNewlines))
        else { return }
        // Mirror the gate in `ClipboardManager.refreshLinkMetadataIfNeeded` —
        // offline mode (master), web preview, or raw URL preference must all
        // keep the retry path quiet (issue #46).
        if UserDefaults.standard.bool(forKey: "offlineModeEnabled") { return }
        guard webPreviewEnabled, !showLinkURL else { return }
        let targetItem = item
        Task {
            let metadata = await LinkMetadataFetcher.shared.fetchMetadata(urlString: targetItem.content)
            await MainActor.run {
                guard !targetItem.isDeleted else { return }
                if let title = metadata.title, !title.isEmpty { targetItem.linkTitle = title }
                if let favicon = metadata.faviconData, targetItem.faviconData == nil { targetItem.faviconData = favicon }
                ClipItemStore.saveAndNotifyContent(context)
            }
        }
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

    nonisolated static func buildCodeSummary(
        text: String,
        language: CodeLanguage?,
        previewLineLimit: Int = 8,
        previewCharacterLimit: Int = 420,
        expandedPreviewCharacterLimit: Int = 20_000
    ) -> CodePreviewSummary {
        let resolvedLanguage = language ?? .unknown
        let lines = text.components(separatedBy: .newlines)
        let lineCount = max(lines.count, 1)
        let previewLines = Array(lines.prefix(previewLineLimit)).joined(separator: "\n")
        var snippet = String(previewLines.prefix(previewCharacterLimit)).trimmingCharacters(in: .whitespacesAndNewlines)
        let isTruncated = lineCount > previewLineLimit || previewLines.count > previewCharacterLimit

        if snippet.isEmpty {
            snippet = String(text.prefix(min(previewCharacterLimit, text.count))).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if isTruncated, !snippet.isEmpty, !snippet.hasSuffix("…") {
            snippet += "…"
        }

        return CodePreviewSummary(
            language: resolvedLanguage,
            lineCount: lineCount,
            characterCount: text.count,
            snippet: snippet,
            isTruncated: isTruncated,
            supportsExpandedPreview: text.count <= expandedPreviewCharacterLimit
        )
    }

    static func displayHost(for url: URL) -> String {
        let host = url.host(percentEncoded: false) ?? url.host ?? url.absoluteString
        return host.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
    }

    static func displayPath(for url: URL) -> String {
        var parts: [String] = []
        let path = url.path
        if !path.isEmpty, path != "/" {
            parts.append(path)
        }
        if let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.query, !query.isEmpty {
            parts.append("?\(query)")
        }
        return parts.joined()
    }

    // MARK: - Phone Preview

    private var phonePreview: some View {
        let number = item.content.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(spacing: 20) {
            Image(systemName: "phone.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(.mint)

            Text(number)
                .font(.system(size: 24, weight: .semibold, design: .rounded))
                .textSelection(.enabled)

            HStack(spacing: 16) {
                phoneActionButton(
                    icon: "phone.fill",
                    label: L10n.tr("phone.call"),
                    color: .green
                ) {
                    if let url = URL(string: "tel:\(number)") {
                        NSWorkspace.shared.open(url)
                    }
                }

                phoneActionButton(
                    icon: "message.fill",
                    label: L10n.tr("phone.message"),
                    color: .blue
                ) {
                    if let url = URL(string: "sms:\(number)") {
                        NSWorkspace.shared.open(url)
                    }
                }

                phoneActionButton(
                    icon: "doc.on.doc.fill",
                    label: L10n.tr("phone.copy"),
                    color: .orange
                ) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(number, forType: .string)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func phoneActionButton(icon: String, label: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 16))
                    .foregroundStyle(color)
                    .frame(width: 40, height: 40)
                    .background(color.opacity(0.1), in: Circle())
                Text(label)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    // MARK: - Properties

    private var propertiesSection: some View {
        ClipPropertiesView(item: item, fontSize: 11) { path in
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
            QuickPanelWindowController.shared.dismiss()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
    }
}

/// 预览栏图标按钮的悬停提示。系统 `.help()` 走 NSToolTipManager：出字前有约 1s 的
/// 固定延迟且要求鼠标基本静止，挂起的计时还会被 SwiftUI 视图更新取消——选中条目后
/// `allowHeavyPreview` / `cachedCodeSummary` 等异步状态陆续落地触发重渲染，悬停计时
/// 被反复清零，表现为「有时慢、有时不出」。这里改自绘：悬停 0.3s 后在按钮下方弹出
/// 气泡，移开即收；计时与显示都挂在视图状态上，重渲染不打断。`highlight` 给 plain
/// 图标按钮加一圈底色，让用户看得出热区已命中（按钮只有 22pt，偏一点 tooltip 不出
/// 时无从分辨是延迟还是没悬停上）。
private struct HoverTooltip: ViewModifier {
    let text: String
    var highlight = true
    /// 右缘对齐：最右侧按钮的居中气泡会被面板边缘裁掉（德语等长词），改右对齐只向左延展
    var anchorsTrailing = false

    @State private var isHovering = false
    @State private var showsTooltip = false

    private static let delay: Duration = .milliseconds(300)
    /// 气泡与按钮下沿的间距
    private static let gap: CGFloat = 5

    func body(content: Content) -> some View {
        content
            .background {
                if highlight {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.primary.opacity(isHovering ? 0.08 : 0))
                }
            }
            .animation(.easeOut(duration: 0.12), value: isHovering)
            .onHover { entering in
                isHovering = entering
                if !entering { showsTooltip = false }
            }
            .task(id: isHovering) {
                guard isHovering else { return }
                try? await Task.sleep(for: Self.delay)
                guard !Task.isCancelled else { return }
                showsTooltip = true
            }
            .overlay(alignment: anchorsTrailing ? .bottomTrailing : .bottom) {
                // alignmentGuide 必须挂在 overlay 的直接子视图（Group）上：
                // 若写在 `if showsTooltip` 内部，@ViewBuilder 生成的 Optional 容器会吞掉
                // 自定义对齐参考线，导致 overlay 退回默认 .bottom 对齐而把气泡直接盖在按钮上。
                Group {
                    if showsTooltip {
                        Text(text)
                            .font(.system(size: 11))
                            // 外层按钮的 .foregroundStyle(.secondary) 会传进 overlay，这里显式压回
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(Color(nsColor: .controlBackgroundColor))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(.separator, lineWidth: 0.5)
                            )
                            .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
                            .fixedSize()
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }
                // 气泡要整体落在按钮下沿之外 gap 处，即子视图顶端 = 容器高度 + gap。
                // 对齐公式：子视图顶端 = 容器参考线(H) - 子视图参考线，反推子视图
                // 参考 = H - (H + gap) = -gap（负值常量，与气泡自身高度无关）
                .alignmentGuide(.bottom) { _ in -Self.gap }
            }
            .animation(.easeOut(duration: 0.1), value: showsTooltip)
            // .help() 移除后辅助功能读不到按钮含义，用 AX label 补上
            .accessibilityLabel(text)
    }
}

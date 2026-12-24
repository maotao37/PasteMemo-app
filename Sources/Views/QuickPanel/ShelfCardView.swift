import SwiftUI
import AppKit

/// 贴边条卡片的尺寸规则。所有卡片统一宽高：顶部彩色标题带 + 下方内容区，
/// 一排卡片像一叠整齐的索引卡，扫一眼靠标题带颜色和右上角 App 图标就能认出来源。
enum ShelfCardMetrics {
    static let width: CGFloat = 236
    static let height: CGFloat = 228
    /// 顶部彩色标题带：类型名 + 时间，右侧完整嵌入来源 App 图标
    static let headerHeight: CGFloat = 50
    static let bodyHeight: CGFloat = height - headerHeight
    /// 内容区底部两行说明（标题 + 副标题）的高度
    static let captionHeight: CGFloat = 48
    /// 内容区底部单行居中说明（字数、尺寸、语言）的高度
    static let noteHeight: CGFloat = 28
    /// 带两行说明的卡片，上方预览区的高度
    static let previewHeight: CGFloat = bodyHeight - captionHeight
    static let spacing: CGFloat = 14
    static let cornerRadius: CGFloat = 16
    /// 标题带右侧来源 App 图标的边长：完整嵌于标题带内，避免裁切残缺
    static let appIconSize: CGFloat = 42

    static func isMultiFile(_ item: ClipItem) -> Bool {
        item.contentType.isFileBased && item.content.contains("\n")
    }
}

enum ShelfCardText {
    /// 卡片最多显示这么多字，再多也会被裁掉，不必交给排版
    static let previewLimit = 400
    /// 所有文字卡统一正文尺寸与行距，避免长短文本字号跳变造成视觉杂乱
    static let fontSize: CGFloat = 13
    static let lineSpacing: CGFloat = 3

    static func preview(of item: ClipItem) -> String {
        String(item.content.prefix(previewLimit)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// 贴边条里的一张卡片。只负责画；选中、粘贴等行为由 QuickPanelView 处理。
struct ShelfCardView: View {
    let item: ClipItem
    /// 键盘焦点所在的卡片：粗描边 + 内圈白线
    let isFocused: Bool
    /// 被勾选进多选：细描边
    let isPicked: Bool
    /// 勾选顺序，从 1 开始；粘贴按这个顺序
    let pickOrder: Int?
    /// 按住 ⌘ 时显示的 ⌘1–9 编号
    let shortcutNumber: Int?

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false
    @State private var highlightedCode: AttributedString?
    @State private var characterCount: Int?

    private var width: CGFloat { ShelfCardMetrics.width }
    private var radius: CGFloat { ShelfCardMetrics.cornerRadius }
    private var isDark: Bool { colorScheme == .dark }
    private var kind: ShelfCardKind { ShelfCardKind.of(item) }
    private var cardShape: RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: .continuous) }

    /// 来源 App 图标，取不到时不画
    private var sourceIcon: NSImage? {
        appIcon(forBundleID: item.sourceAppBundleID, name: item.sourceApp)
    }

    /// 标题带颜色：取来源 App 图标的主色，图标偏灰取不出颜色（或敏感条目）时退回类型色
    private var accent: Color {
        if !item.isSensitive, let color = ShelfCardAccent.color(of: sourceIcon, cacheKey: sourceIconKey) {
            return Color(nsColor: color)
        }
        return kind.tone.base
    }

    private var sourceIconKey: String {
        "\(item.sourceAppBundleID ?? "")|\(item.sourceApp ?? "")"
    }

    var body: some View {
        let elevated = isHovered || isFocused
        return VStack(spacing: 0) {
            header
            face
                .frame(width: width, height: ShelfCardMetrics.bodyHeight, alignment: .top)
                .clipped()
        }
        .frame(width: width, height: ShelfCardMetrics.height)
        .background(surfaceFill)
        .clipShape(cardShape)
        .overlay(rim)
        .overlay(focusRing)
        .overlay(alignment: .bottomTrailing) {
            if let pickOrder { pickBadge(pickOrder) }
        }
        // 整张卡片合成后再投影，避免内部每层各自出影子
        .compositingGroup()
        .shadow(color: shadowColor, radius: elevated ? 14 : 7, y: elevated ? 7 : 3)
        .scaleEffect(isHovered ? 1.018 : 1)
        .animation(.spring(response: 0.3, dampingFraction: 0.78), value: isHovered)
        .animation(.easeOut(duration: 0.16), value: isFocused)
        .contentShape(cardShape)
        .onHover { isHovered = $0 }
        .task(id: item.itemID) { await countCharacters() }
    }

    // MARK: - 标题带

    /// 彩色标题带：左边类型名 + 时间（按住 ⌘ 时换成 ⌘1–9），右侧完整嵌入来源 App 图标
    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(kind.name)
                        .font(.system(size: 14.5, weight: .semibold, design: .default))
                    if item.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9.5, weight: .bold))
                    }
                }
                if let shortcutNumber {
                    Text("⌘\(shortcutNumber)")
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .padding(.horizontal, 6)
                        .frame(height: 16)
                        .background(Color.black.opacity(0.24), in: Capsule())
                } else {
                    Text(formatTimeAgo(item.lastUsedAt))
                        .font(.system(size: 11.5, weight: .regular, design: .default))
                        .monospacedDigit()
                        .opacity(0.88)
                }
            }
            .lineLimit(1)
            .foregroundStyle(.white)
            Spacer(minLength: 4)
            appIconBadge
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(width: width, height: ShelfCardMetrics.headerHeight)
        .background(headerFill)
    }

    /// 标题带底色：纯粹饱满的高饱和亮色 + 顶部极轻柔光，去掉硬黑边与压暗渐变，呈现明快通透质感
    private var headerFill: some View {
        ZStack {
            accent
            LinearGradient(
                stops: [
                    .init(color: Color.white.opacity(isDark ? 0.08 : 0.11), location: 0),
                    .init(color: .clear, location: 0.55),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    /// 标题带右侧的来源 App 图标：完整展示并带轻微投影，视觉重心稳固
    @ViewBuilder
    private var appIconBadge: some View {
        if let icon = sourceIcon {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: ShelfCardMetrics.appIconSize, height: ShelfCardMetrics.appIconSize)
                .shadow(color: .black.opacity(0.16), radius: 3, y: 1.5)
                .allowsHitTesting(false)
        }
    }

    // MARK: - 内容区

    @ViewBuilder
    private var face: some View {
        if item.isSensitive, !OptionKeyMonitor.shared.isOptionPressed {
            sensitiveFace
        } else if ShelfCardMetrics.isMultiFile(item) {
            fileFace
        } else {
            switch item.contentType {
            case .image: imageFace
            case .link: linkFace
            case .code: codeFace
            case .color:
                if let parsed = ColorConverter.parse(item.content) { colorFace(parsed) } else { textFace }
            case .file, .document, .archive, .application, .video, .audio: fileFace
            case .mixed:
                if item.imageData != nil { imageFace } else { textFace }
            default: textFace
            }
        }
    }

    /// 文字卡：统一字号与字重从左上排起，底部渐隐，最下方居中写字数
    private var textFace: some View {
        let text = ShelfCardText.preview(of: item)
        return VStack(spacing: 0) {
            Text(text)
                .font(.system(size: ShelfCardText.fontSize, weight: .regular, design: .default))
                .lineSpacing(ShelfCardText.lineSpacing)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .mask(bottomFade)
            footnote(info)
        }
    }

    /// 链接卡：上方是带主色晕染的预览区，中间一枚网站图标；下方两行写标题和地址
    private var linkFace: some View {
        VStack(spacing: 0) {
            ZStack {
                LinearGradient(
                    colors: [accent.opacity(isDark ? 0.28 : 0.18), accent.opacity(isDark ? 0.08 : 0.04)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                faviconTile
            }
            .frame(height: ShelfCardMetrics.previewHeight)
            caption(linkTitle, linkAddress)
        }
    }

    /// 图片卡：图片铺满内容区，尺寸以半透明胶囊浮在底部中间
    private var imageFace: some View {
        ZStack(alignment: .bottom) {
            Color.primary.opacity(isDark ? 0.06 : 0.04)
            AsyncPreviewImageView(
                data: item.imageData,
                cacheKey: item.itemID,
                maxPixelSize: 480,
                cornerRadius: 0,
                thumbnailSize: 480,
                fallbackFileURL: item.imageData == nil ? item.sourceImageFileURL : nil,
                contentMode: .fill
            )
            .frame(width: width, height: ShelfCardMetrics.bodyHeight)
            .clipped()
            if let info {
                Text(info)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .frame(height: 21)
                    .background {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(.ultraThinMaterial)
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.black.opacity(0.32)))
                    }
                    .environment(\.colorScheme, .dark)
                    .padding(.bottom, 10)
            }
        }
        .frame(width: width, height: ShelfCardMetrics.bodyHeight)
        // 图片自己的双击手势会吞掉第二次点击，整张卡片的「双击粘贴」就不触发了
        .allowsHitTesting(false)
    }

    /// 代码卡：等宽高亮片段垫一层浅底，底部居中写语言
    private var codeFace: some View {
        VStack(spacing: 0) {
            Text(highlightedCode ?? AttributedString(codeSnippet))
                .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                .lineSpacing(2.5)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: true, vertical: false)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .clipped()
                .mask(bottomFade)
                .background(isDark ? Color.black.opacity(0.22) : Color.primary.opacity(0.03))
            footnote(info)
        }
        .task(id: "\(item.itemID)-\(isDark)") { await highlightCode() }
    }

    /// 颜色卡：色块铺满预览区，下方写色值和另一种格式
    private func colorFace(_ parsed: ParsedColor) -> some View {
        let luminance: CGFloat = 0.299 * parsed.r + 0.587 * parsed.g + 0.114 * parsed.b
        let isPale = luminance / 255 > 0.85
        return VStack(spacing: 0) {
            Color(nsColor: parsed.nsColor)
                .overlay(alignment: .bottom) {
                    // 很浅的颜色和白底分不开，补一条分隔线
                    if isPale { Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 0.5) }
                }
                .frame(height: ShelfCardMetrics.previewHeight)
            caption(
                item.content.trimmingCharacters(in: .whitespacesAndNewlines),
                parsed.formatted(parsed.alternateFormat),
                monospaced: true
            )
        }
    }

    /// 文件卡：图标居中（多个文件叠成扇形），下方写文件名和个数 / 扩展名
    private var fileFace: some View {
        let paths = filePaths
        return VStack(spacing: 0) {
            Group {
                if paths.count > 1 {
                    ZStack {
                        ForEach(Array(paths.prefix(3).enumerated()), id: \.offset) { index, path in
                            fileIcon(path, size: 56)
                                .rotationEffect(.degrees(Double(index - 1) * 10))
                                .offset(x: CGFloat(index - 1) * 20)
                        }
                    }
                } else {
                    fileIcon(paths.first ?? "", size: 68)
                }
            }
            .shadow(color: .black.opacity(0.12), radius: 3, y: 2)
            .frame(maxWidth: .infinity)
            .frame(height: ShelfCardMetrics.previewHeight)
            caption(
                item.displayTitle ?? URL(fileURLWithPath: paths.first ?? "").lastPathComponent,
                info
            )
        }
    }

    private var sensitiveFace: some View {
        VStack(spacing: 8) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 24))
                .foregroundStyle(.orange)
            Text(SensitiveTextMask.partial(item.content))
                .font(.system(size: 12, weight: .medium, design: .default))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 底部说明

    /// 单行居中的小字说明（字数、尺寸、语言）
    private func footnote(_ text: String?) -> some View {
        Text(text ?? " ")
            .font(.system(size: 11, weight: .medium, design: .default))
            .monospacedDigit()
            .foregroundStyle(.tertiary)
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .frame(height: ShelfCardMetrics.noteHeight)
    }

    /// 两行说明：粗体标题 + 灰色副标题，左对齐，顶部一条细分隔线
    private func caption(_ title: String, _ subtitle: String?, monospaced: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2.5) {
            Text(title)
                .font(.system(size: 13, weight: .semibold, design: monospaced ? .monospaced : .default))
                .foregroundStyle(.primary)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 11.5, weight: .regular, design: monospaced ? .monospaced : .default))
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .frame(height: ShelfCardMetrics.captionHeight)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 0.5)
        }
    }

    /// 底部那条信息：文字写字数、图片写尺寸、链接写域名、代码写语言、文件写个数或扩展名。
    /// 敏感条目不给，字数也会泄露信息。
    private var info: String? {
        if item.isSensitive { return nil }
        if ShelfCardMetrics.isMultiFile(item) { return L10n.tr("shelf.card.files", filePaths.count) }
        switch item.contentType {
        case .image:
            guard let size = ImageAspectCache.pixelSize(for: item) else { return nil }
            return "\(Int(size.width)) × \(Int(size.height))"
        case .link:
            return linkHost
        case .code:
            return item.resolvedCodeLanguage?.displayName
        case .file, .document, .archive, .application, .video, .audio:
            let ext = URL(fileURLWithPath: filePaths.first ?? "").pathExtension.uppercased()
            return ext.isEmpty ? nil : ext
        case .color:
            return nil
        case .mixed where item.imageData != nil:
            guard let size = ImageAspectCache.pixelSize(for: item) else { return nil }
            return "\(Int(size.width)) × \(Int(size.height))"
        default:
            return characterCount.map { L10n.tr("shelf.card.chars", $0) }
        }
    }

    /// 字数在后台数：粘贴过特别长的文字时，渲染时现数会卡
    private func countCharacters() async {
        guard characterCount == nil, !item.isSensitive else { return }
        let content = item.content
        let count = await Task.detached(priority: .utility) { content.count }.value
        guard !Task.isCancelled else { return }
        characterCount = count
    }

    // MARK: - 描边、焦点、投影

    /// 卡片底色：浅色为干净纯白，深色为细腻深灰，在通透毛玻璃上呈现鲜明浮起层次
    private var surfaceFill: Color {
        isDark ? Color(white: 0.16).opacity(0.96) : Color.white
    }

    /// 外沿一圈极淡轮廓线：轻柔勾勒卡片边界，不抢焦点框风头
    private var rim: some View {
        cardShape.strokeBorder(
            LinearGradient(
                colors: [
                    Color.white.opacity(isDark ? 0.16 : 0.7),
                    Color.black.opacity(isDark ? 0.25 : 0.06),
                ],
                startPoint: .top,
                endPoint: .bottom
            ),
            lineWidth: 0.5
        )
    }

    /// 焦点卡片：干脆利落的强调色外描边；多选中的卡片使用较细描边区分
    @ViewBuilder
    private var focusRing: some View {
        if isFocused {
            cardShape.strokeBorder(Color.accentColor, lineWidth: 3)
        } else if isPicked {
            cardShape.strokeBorder(Color.accentColor.opacity(0.75), lineWidth: 2)
        }
    }

    private var shadowColor: Color {
        if isFocused { return Color.accentColor.opacity(isDark ? 0.38 : 0.22) }
        if isDark { return Color.black.opacity(isHovered ? 0.48 : 0.28) }
        return Color.black.opacity(isHovered ? 0.14 : 0.08)
    }

    private func pickBadge(_ order: Int) -> some View {
        Text("\(order)")
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white)
            .frame(minWidth: 22, minHeight: 22)
            .background(Color.accentColor, in: Circle())
            .overlay(Circle().strokeBorder(Color.white, lineWidth: 1.5))
            .shadow(color: Color.accentColor.opacity(0.45), radius: 3, y: 1)
            .padding(8)
    }

    // MARK: - 小部件

    private var bottomFade: LinearGradient {
        LinearGradient(stops: [.init(color: .black, location: 0.74), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
    }

    /// 链接预览区中间的网站图标：白色圆角底板托着，像一枚精致 App 图标
    private var faviconTile: some View {
        RoundedRectangle(cornerRadius: 13, style: .continuous)
            .fill(isDark ? Color.white.opacity(0.12) : Color.white)
            .frame(width: 56, height: 56)
            .overlay {
                if let data = item.faviconData, let image = ImageCache.shared.favicon(for: data, key: item.content) {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 32, height: 32)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                } else {
                    Image(systemName: "globe")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(accent)
                }
            }
            .shadow(color: .black.opacity(0.12), radius: 7, y: 3)
    }

    private var linkHost: String {
        guard let host = item.resolvedURL?.host() else { return item.content }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// 链接卡标题：有网页标题用标题，没有就用域名
    private var linkTitle: String {
        if let title = item.linkTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        return linkHost
    }

    /// 链接卡副标题：去掉协议头和 www. 的完整地址
    private var linkAddress: String {
        var address = item.content.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://"] where address.lowercased().hasPrefix(prefix) {
            address = String(address.dropFirst(prefix.count))
        }
        if address.lowercased().hasPrefix("www.") { address = String(address.dropFirst(4)) }
        return address
    }

    private var filePaths: [String] {
        item.content.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func fileIcon(_ path: String, size: CGFloat) -> some View {
        Image(nsImage: ImageCache.shared.fileIcon(forPath: path))
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
    }

    /// 卡片里只看得到前十几行，高亮也只高亮这一段
    private var codeSnippet: String {
        let lines = item.content.prefix(800).split(separator: "\n", omittingEmptySubsequences: false).prefix(14)
        return lines.joined(separator: "\n")
    }

    private func highlightCode() async {
        let snippet = codeSnippet
        let language = item.resolvedCodeLanguage ?? CodeDetector.detectLanguage(snippet) ?? .unknown
        let tokens = await SyntaxHighlightWorker.shared.highlight(code: snippet, language: language.hljsName)
        guard !Task.isCancelled else { return }
        let theme = isDark ? SyntaxTheme.dark : SyntaxTheme.light
        var result = AttributedString()
        for token in tokens {
            var piece = AttributedString(token.text)
            piece.foregroundColor = Color(nsColor: token.scope.map { theme.color(forScope: $0) } ?? theme.plain)
            result += piece
        }
        highlightedCode = result
    }
}

// MARK: - 标题带主色

/// 从来源 App 图标里取主色给标题带用：Safari 蓝、地图绿、备忘录黄……
/// 每个 App 只算一次并缓存；图标偏灰（终端、系统设置这类）取不出鲜明颜色时返回 nil，由调用方退回类型色。
@MainActor
enum ShelfCardAccent {
    private static var cache: [String: NSColor] = [:]
    private static var misses: Set<String> = []

    static func color(of icon: NSImage?, cacheKey: String) -> NSColor? {
        if let cached = cache[cacheKey] { return cached }
        if misses.contains(cacheKey) { return nil }
        guard let icon, let color = dominantColor(of: icon) else {
            misses.insert(cacheKey)
            return nil
        }
        cache[cacheKey] = color
        return color
    }

    /// 把图标缩到 24×24，按色相分 12 桶、以「饱和度 × 亮度」加权投票，取票数最多那桶的平均色。
    /// 有色像素在不透明像素里占比太低，说明图标基本是灰的，返回 nil。
    static func dominantColor(of image: NSImage) -> NSColor? {
        let side = 24
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: side,
            pixelsHigh: side,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()

        var buckets = [HueBucket](repeating: HueBucket(), count: 12)
        var opaqueCount: CGFloat = 0
        for y in 0..<side {
            for x in 0..<side {
                guard let pixel = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                      pixel.alphaComponent > 0.6 else { continue }
                opaqueCount += 1
                var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
                pixel.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
                // 灰、白、黑像素不参与投票
                guard saturation > 0.28, brightness > 0.3 else { continue }
                buckets[min(Int(hue * 12), 11)].add(pixel, weight: saturation * brightness)
            }
        }
        guard opaqueCount > 0,
              let best = buckets.max(by: { $0.weight < $1.weight }),
              best.weight / opaqueCount > 0.1,
              let average = best.average else { return nil }
        return vivid(average)
    }

    /// 把主色收拢到明亮鲜活、通透饱满的区间，确保标题带色彩明快且白字清晰
    static func vivid(_ color: NSColor) -> NSColor {
        let rgb = color.usingColorSpace(.deviceRGB) ?? color
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
        rgb.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
        return NSColor(
            deviceHue: hue,
            saturation: min(max(saturation, 0.82), 0.96),
            brightness: min(max(brightness, 0.84), 0.94),
            alpha: 1
        )
    }

    /// 一个色相桶：累计权重和加权后的 RGB
    private struct HueBucket {
        var weight: CGFloat = 0
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0

        mutating func add(_ color: NSColor, weight: CGFloat) {
            self.weight += weight
            red += color.redComponent * weight
            green += color.greenComponent * weight
            blue += color.blueComponent * weight
        }

        var average: NSColor? {
            guard weight > 0 else { return nil }
            return NSColor(deviceRed: red / weight, green: green / weight, blue: blue / weight, alpha: 1)
        }
    }
}

// MARK: - 类型标识

/// 卡片标题带上的类型名、图标和兜底颜色。来源 App 图标取不出主色时按类型上色：
/// 琥珀是文本、玫红是图片、蓝是链接、紫是代码……
struct ShelfCardKind {
    let name: String
    let symbol: String
    let tone: Tone

    enum Tone {
        case amber, pink, blue, violet, teal, slate, orange, red, emerald, gray
    }

    @MainActor
    static func of(_ item: ClipItem) -> ShelfCardKind {
        if item.isSensitive {
            return ShelfCardKind(name: L10n.tr("filter.sensitive"), symbol: "lock.fill", tone: .orange)
        }
        if ShelfCardMetrics.isMultiFile(item) {
            return ShelfCardKind(name: ClipContentType.file.label, symbol: "doc.on.doc", tone: .slate)
        }
        // 带图片的混合条目在卡片上显示成图片，就标图片
        let type: ClipContentType = item.contentType == .mixed && item.imageData != nil ? .image : item.contentType
        return ShelfCardKind(name: type.label, symbol: type.icon, tone: tone(for: type))
    }

    static func tone(for type: ClipContentType) -> Tone {
        switch type {
        case .text, .email, .phone: return .amber
        case .image: return .pink
        case .link: return .blue
        case .code: return .violet
        case .color: return .teal
        case .file, .document, .archive, .application: return .slate
        case .video: return .red
        case .audio: return .emerald
        case .mixed: return .gray
        }
    }
}

extension ShelfCardKind.Tone {
    /// 标题带兜底用的类型色：采用明快纯粹的系统高亮色阶，保证白字压底时既鲜艳又通透
    var base: Color {
        switch self {
        case .amber: Color(hex: 0xF2B100)
        case .pink: Color(hex: 0xFF334B)
        case .blue: Color(hex: 0x0088FF)
        case .violet: Color(hex: 0x8B5CF6)
        case .teal: Color(hex: 0x10B981)
        case .slate: Color(hex: 0x526075)
        case .orange: Color(hex: 0xFF7A00)
        case .red: Color(hex: 0xFF2D55)
        case .emerald: Color(hex: 0x26C947)
        case .gray: Color(hex: 0x5C6470)
        }
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

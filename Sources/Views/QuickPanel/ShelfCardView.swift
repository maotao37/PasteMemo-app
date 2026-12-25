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
    @State private var typeColors = ClipTypeColorStore.shared
    @State private var appColors = ShelfAppColorStore.shared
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

    /// 卡片参与「内容类型颜色」查表时的归一化类型
    private var resolvedColorType: ClipContentType {
        if ShelfCardMetrics.isMultiFile(item) { return .file }
        if item.contentType == .mixed, item.imageData != nil { return .image }
        return item.contentType
    }

    /// 标题带颜色解析优先级：
    /// 1. 敏感条目固定使用安全橙色，避免暴露来源 App
    /// 2. 「优先跟随 App 图标」模式：手动配置的 App 颜色 → 图标自动提取主色 → 内容类型颜色
    /// 3. 「仅按内容类型」模式：直接使用外观设置中的内容类型颜色
    private var accent: Color {
        if item.isSensitive {
            return PasteMemoVisualStyle.sensitive
        }
        if appColors.mode == .appIcon {
            if let overrideColor = appColors.color(forBundleID: item.sourceAppBundleID) {
                return overrideColor
            }
            if let extracted = ShelfCardAccent.color(of: sourceIcon, cacheKey: sourceIconKey) {
                return Color(nsColor: extracted)
            }
        }
        return typeColors.color(for: resolvedColorType)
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
        .clipShape(cardShape)
        .overlay(rim)
        .overlay(focusRing)
        .overlay(alignment: .bottomTrailing) {
            if let pickOrder { pickBadge(pickOrder) }
        }
        // 投影挂在底层不透明卡片形状上而非整树外层：避免使用 .compositingGroup() 为每张卡片
        // 额外创建 864 KB 离屏合成层，同时也不会让内部文字、图标与描边各自产生杂散影子。
        .background {
            cardShape
                .fill(surfaceFill)
                .shadow(color: shadowColor, radius: elevated ? 14 : 7, y: elevated ? 7 : 3)
        }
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
                // 卡片宽 236pt，ImageCache 内部会 ×2 适配 Retina；传 260 即解码 520px，
                // 刚好覆盖 2x 屏且留有余量，单张位图内存降至原先 480（→960px）的约 1/3.4。
                maxPixelSize: 260,
                cornerRadius: 0,
                thumbnailSize: 260,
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

    /// 卡片底色：浅色为干净纯白，深色为不透明细腻深灰，确保底层卡片投影不透出且层次清晰
    private var surfaceFill: Color {
        isDark ? Color(white: 0.16) : Color.white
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
/// 每个 App 只算一次并缓存；图标基本为黑白灰时返回 nil，由调用方退回外观设置中的内容类型色。
@MainActor
enum ShelfCardAccent {
    private static var cache: [String: NSColor] = [:]
    private static var misses: Set<String> = []
    /// sRGB 感知亮度安全上限：让亮黄/亮绿保持明快金黄与翠绿感（避免发暗偏橄榄色），同时兼顾白色文字可读性
    static let maxPerceivedLuminance: CGFloat = 0.70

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

    /// 供外观设置页在添加 App 时预填默认颜色：优先取图标自动提取主色，取不到则给默认蓝
    static func suggestedHex(for icon: NSImage?) -> String {
        if let icon, let color = dominantColor(of: icon), let hex = Color(nsColor: color).pasteMemoHex {
            return hex
        }
        return "#0A84FF"
    }

    /// 图标主色提取算法（sRGB 统一空间）：
    /// 1. 缩到 32×32 并跳过最外圈 2px 抗锯齿/投影边，叠加温和中心权重；
    /// 2. 放宽深色品牌色亮度阈值（>0.18），面积优先 + 适度饱和度加权，避免小角标反客为主；
    /// 3. 按 24 色相桶做 3 桶环形邻域合并（含 0/1 环绕），彻底解决正红在边界被劈成两半；
    /// 4. 对白底图标友好：只要有效彩色像素占不透明像素 >= 4% 即可提取，纯黑白灰仍返回 nil；
    /// 5. 使用圆周向量求色相均值并按感知亮度约束，兼顾色准与白字可读性。
    static func dominantColor(of image: NSImage) -> NSColor? {
        let side = 32
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: side,
            pixelsHigh: side,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .calibratedRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()

        let bucketCount = 24
        var buckets = [HueBucket](repeating: HueBucket(), count: bucketCount)
        let margin = 2
        let center = CGFloat(side) / 2
        let halfSpan = max(1, center - CGFloat(margin))
        var opaqueCount: CGFloat = 0
        var chromaticCount: CGFloat = 0
        var totalChromaticWeight: CGFloat = 0

        for y in margin..<(side - margin) {
            for x in margin..<(side - margin) {
                guard let pixel = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      pixel.alphaComponent > 0.6 else { continue }
                opaqueCount += 1
                var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
                pixel.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
                // 过滤纯白、灰、纯黑像素，但保留深蓝/深紫/深绿等有明确色相的深色品牌色
                guard saturation > 0.22, brightness > 0.18 else { continue }
                chromaticCount += 1

                let dx = (CGFloat(x) + 0.5 - center) / halfSpan
                let dy = (CGFloat(y) + 0.5 - center) / halfSpan
                let dist = min(1, hypot(dx, dy))
                let spatialWeight = 1.35 - 0.35 * dist
                // 面积占主导、饱和度适度加权，避免边角极小高饱和徽章压过主体大面积底色
                let weight = (0.45 + 0.55 * saturation) * spatialWeight
                totalChromaticWeight += weight

                let normalizedHue = hue >= 1 ? 0 : max(0, hue)
                let index = min(Int(normalizedHue * CGFloat(bucketCount)), bucketCount - 1)
                buckets[index].add(hue: normalizedHue, saturation: saturation, brightness: brightness, weight: weight)
            }
        }

        // 白底彩色图标（如照片、邮件、日历）彩色面积偏小，>=4% 有效彩色即可识别；纯灰/黑白图标仍退回类型色
        guard opaqueCount > 0,
              chromaticCount / opaqueCount >= 0.04,
              totalChromaticWeight > 0 else { return nil }

        // 环形 3 桶邻域滑窗找最优色相簇（含 0 与 bucketCount-1 环绕，防止正红被劈成两半）
        var bestIndex = 0
        var bestScore: CGFloat = 0
        for i in 0..<bucketCount {
            let prev = (i + bucketCount - 1) % bucketCount
            let next = (i + 1) % bucketCount
            let score = buckets[i].weight + (buckets[prev].weight + buckets[next].weight) * 0.75
            if score > bestScore {
                bestScore = score
                bestIndex = i
            }
        }

        let prev = (bestIndex + bucketCount - 1) % bucketCount
        let next = (bestIndex + 1) % bucketCount
        var cluster = HueBucket()
        cluster.merge(buckets[prev])
        cluster.merge(buckets[bestIndex])
        cluster.merge(buckets[next])

        guard cluster.weight / totalChromaticWeight >= 0.12,
              let average = cluster.averageColor else { return nil }
        return vivid(average)
    }

    /// 把主色收拢到明亮鲜活且保证白色文字清晰可读的区间：
    /// 先统一饱和度与明度，再按 sRGB 感知亮度（Rec.709）对亮黄、浅绿、青色温和压稳。
    static func vivid(_ color: NSColor) -> NSColor {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
        rgb.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)

        var tunedSaturation = min(max(saturation, 0.78), 0.95)
        var tunedBrightness = min(max(brightness, 0.76), 0.92)
        var candidate = NSColor(srgbHue: hue, saturation: tunedSaturation, brightness: tunedBrightness, alpha: 1)

        let luminance = perceivedLuminance(of: candidate)
        if luminance > maxPerceivedLuminance {
            // 仅对高感知亮度色相（如黄/青/荧光绿）按比例温和压暗并微提饱和度，避免发脏同时保证白字清晰
            let factor = maxPerceivedLuminance / luminance
            tunedBrightness = max(0.56, tunedBrightness * factor)
            tunedSaturation = min(0.98, tunedSaturation + 0.04)
            candidate = NSColor(srgbHue: hue, saturation: tunedSaturation, brightness: tunedBrightness, alpha: 1)
        }
        return candidate
    }

    /// 计算 sRGB 感知亮度（Rec.709 加权），用于校验白色标题文字的背景对比度
    static func perceivedLuminance(of color: NSColor) -> CGFloat {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        return 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
    }

    /// 一个色相桶：用圆周角向量累加色相，彻底避免跨越 0/1 边界求均值时颜色发灰偏移
    private struct HueBucket {
        var weight: CGFloat = 0
        var cosSum: CGFloat = 0
        var sinSum: CGFloat = 0
        var saturationSum: CGFloat = 0
        var brightnessSum: CGFloat = 0

        mutating func add(hue: CGFloat, saturation: CGFloat, brightness: CGFloat, weight: CGFloat) {
            let angle = hue * 2 * .pi
            self.weight += weight
            cosSum += cos(angle) * weight
            sinSum += sin(angle) * weight
            saturationSum += saturation * weight
            brightnessSum += brightness * weight
        }

        mutating func merge(_ other: HueBucket) {
            weight += other.weight
            cosSum += other.cosSum
            sinSum += other.sinSum
            saturationSum += other.saturationSum
            brightnessSum += other.brightnessSum
        }

        var averageColor: NSColor? {
            guard weight > 0 else { return nil }
            var angle = atan2(sinSum, cosSum)
            if angle < 0 { angle += 2 * .pi }
            let hue = angle / (2 * .pi)
            let saturation = min(max(saturationSum / weight, 0), 1)
            let brightness = min(max(brightnessSum / weight, 0), 1)
            return NSColor(srgbHue: hue, saturation: saturation, brightness: brightness, alpha: 1)
        }
    }
}

private extension NSColor {
    /// 按 sRGB 语义从 HSB 构造颜色，避免受不同显示器 deviceRGB 色域差异干扰
    convenience init(srgbHue hue: CGFloat, saturation: CGFloat, brightness: CGFloat, alpha: CGFloat) {
        let h6 = (hue.truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1) * 6
        let c = brightness * saturation
        let x = c * (1 - abs(h6.truncatingRemainder(dividingBy: 2) - 1))
        let m = brightness - c
        let (r1, g1, b1): (CGFloat, CGFloat, CGFloat) = switch Int(h6) {
        case 0: (c, x, 0)
        case 1: (x, c, 0)
        case 2: (0, c, x)
        case 3: (0, x, c)
        case 4: (x, 0, c)
        default: (c, 0, x)
        }
        self.init(srgbRed: r1 + m, green: g1 + m, blue: b1 + m, alpha: alpha)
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

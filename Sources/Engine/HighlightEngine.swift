import AppKit
import JavaScriptCore

// MARK: - Highlight Token

struct HighlightToken: Sendable {
    let text: String
    let scope: String?
}

// MARK: - 共享线程安全语法高亮核心（单 JSVirtualMachine + 空闲自动回收）

/// 封装单一 JSVirtualMachine 与 JSContext，通过串行锁供主线程检测与后台 Actor 高亮共用，
/// 避免同时常驻两份 highlight.js 虚拟机；并在空闲超时后自动释放 VM 与缓存，归还 WebKit Malloc 内存。
final class HighlightJSCore: @unchecked Sendable {
    static let shared = HighlightJSCore(onIdleRelease: {
        Task { @MainActor in
            SyntaxHighlighter.clearCache()
        }
    })

    /// 默认空闲回收阈值（秒）：60 秒无语法检测或高亮调用则释放 JS VM
    static let defaultIdleReleaseInterval: TimeInterval = 60

    private let lock = NSLock()
    private let jsSourceProvider: @Sendable () -> String
    private let idleReleaseInterval: TimeInterval
    private var cachedVM: JSVirtualMachine?
    private var cachedContext: JSContext?
    private var idleReleaseWorkItem: DispatchWorkItem?
    private let onIdleRelease: (@Sendable () -> Void)?

    /// LRU 缓存：哈希键 → 解析后的 Token 列表
    private var highlightCache: [Int: [HighlightToken]] = [:]
    private var cacheKeys: [Int] = []
    private let maxCacheSize = 50

    private let candidateLanguages = [
        "c", "cpp", "csharp", "python", "swift", "java", "kotlin",
        "go", "rust", "javascript", "typescript", "sql", "bash", "shell",
        "css", "json", "xml", "yaml", "markdown", "ruby", "php",
        "objectivec", "dart", "scala", "lua", "dockerfile", "powershell",
        "diff", "makefile", "perl",
    ]

    init(
        jsSourceProvider: @escaping @Sendable () -> String = HighlightJSCore.loadBundledJSSource,
        idleReleaseInterval: TimeInterval = HighlightJSCore.defaultIdleReleaseInterval,
        onIdleRelease: (@Sendable () -> Void)? = nil
    ) {
        self.jsSourceProvider = jsSourceProvider
        self.idleReleaseInterval = idleReleaseInterval
        self.onIdleRelease = onIdleRelease
    }

    convenience init(
        jsSource: String,
        idleReleaseInterval: TimeInterval = HighlightJSCore.defaultIdleReleaseInterval,
        onIdleRelease: (@Sendable () -> Void)? = nil
    ) {
        self.init(
            jsSourceProvider: { jsSource },
            idleReleaseInterval: idleReleaseInterval,
            onIdleRelease: onIdleRelease
        )
    }

    /// 当前是否持有活跃的 JavaScriptCore 虚拟机（用于状态观测与单元测试）
    var hasActiveVM: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cachedVM != nil && cachedContext != nil
    }

    /// 立即释放 JSContext、JSVirtualMachine 与 Token 缓存，回收常驻 WebKit Malloc 内存
    func releaseIdleResourcesNow() {
        var didRelease = false
        lock.lock()
        idleReleaseWorkItem?.cancel()
        idleReleaseWorkItem = nil
        if cachedVM != nil || cachedContext != nil || !highlightCache.isEmpty {
            cachedContext = nil
            cachedVM = nil
            highlightCache.removeAll()
            cacheKeys.removeAll()
            didRelease = true
        }
        lock.unlock()

        if didRelease {
            onIdleRelease?()
            ImageCache.shared.reclaimFreedMemory()
        }
    }

    static func loadBundledJSSource() -> String {
        guard let url = Bundle.pasteMemoResources.url(
            forResource: "highlight.min",
            withExtension: "js",
            subdirectory: "Resources"
        ) else {
            fatalError("highlight.min.js not found in bundle")
        }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    struct DetectionResult {
        let language: String
        let relevance: Int
    }

    func detectLanguage(_ code: String) -> DetectionResult? {
        lock.lock()
        defer {
            scheduleIdleReleaseLocked()
            lock.unlock()
        }

        let ctx = getContextLocked()
        // 直接注入 JS 全局变量，省去多轮字符串转义与大段脚本拼接拷贝
        ctx.setObject(code, forKeyedSubscript: "__pmDetectCode" as NSString)
        ctx.setObject(candidateLanguages, forKeyedSubscript: "__pmCandidateLangs" as NSString)
        let script = "(function(){var r=hljs.highlightAuto(__pmDetectCode,__pmCandidateLangs);__pmDetectCode='';return JSON.stringify({language:r.language,relevance:r.relevance});})()"

        guard let result = ctx.evaluateScript(script),
              !result.isUndefined,
              let json = result.toString(),
              let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let language = dict["language"] as? String,
              let relevance = dict["relevance"] as? Int
        else { return nil }

        guard relevance >= 5 else { return nil }
        return DetectionResult(language: language, relevance: relevance)
    }

    func highlight(_ code: String, language: String) -> [HighlightToken] {
        var hasher = Hasher()
        hasher.combine(language)
        hasher.combine(code)
        let cacheKey = hasher.finalize()

        lock.lock()
        defer {
            scheduleIdleReleaseLocked()
            lock.unlock()
        }

        if let cached = highlightCache[cacheKey] {
            if let idx = cacheKeys.firstIndex(of: cacheKey) {
                cacheKeys.remove(at: idx)
                cacheKeys.append(cacheKey)
            }
            return cached
        }

        let ctx = getContextLocked()
        // 通过上下文变量传参，零字符串转义开销
        ctx.setObject(code, forKeyedSubscript: "__pmCode" as NSString)
        ctx.setObject(language, forKeyedSubscript: "__pmLang" as NSString)
        let script = "(function(){var v=hljs.highlight(__pmCode,{language:__pmLang,ignoreIllegals:true}).value;__pmCode='';return v;})()"

        guard let result = ctx.evaluateScript(script),
              !result.isUndefined,
              let html = result.toString()
        else { return [HighlightToken(text: code, scope: nil)] }

        let tokens = parseTokens(from: html)
        putCacheLocked(cacheKey, tokens)
        return tokens
    }

    private func putCacheLocked(_ key: Int, _ tokens: [HighlightToken]) {
        if highlightCache[key] != nil {
            cacheKeys.removeAll { $0 == key }
        } else if cacheKeys.count >= maxCacheSize, let oldest = cacheKeys.first {
            cacheKeys.removeFirst()
            highlightCache.removeValue(forKey: oldest)
        }
        highlightCache[key] = tokens
        cacheKeys.append(key)
    }

    /// 重置空闲释放计时器（必须在持有 `lock` 时调用）
    private func scheduleIdleReleaseLocked() {
        idleReleaseWorkItem?.cancel()
        guard idleReleaseInterval > 0 else {
            idleReleaseWorkItem = nil
            return
        }
        let workItem = DispatchWorkItem { [weak self] in
            self?.releaseIdleResourcesNow()
        }
        idleReleaseWorkItem = workItem
        DispatchQueue.global(qos: .utility).asyncAfter(
            deadline: .now() + idleReleaseInterval,
            execute: workItem
        )
    }

    private func parseTokens(from html: String) -> [HighlightToken] {
        var tokens: [HighlightToken] = []
        var scopeStack: [String?] = [nil]
        let chars = Array(html.utf16)
        let count = chars.count
        var i = 0

        chars.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            while i < count {
                if chars[i] == 0x3C { // '<'
                    if let tagEnd = findClosingAngle(chars, from: i, count: count) {
                        let tagStr = String(utf16CodeUnits: base + i, count: tagEnd - i + 1)

                        if tagStr.hasPrefix("<span") {
                            scopeStack.append(extractScope(from: tagStr))
                        } else if tagStr == "</span>" {
                            if scopeStack.count > 1 { scopeStack.removeLast() }
                        }
                        i = tagEnd + 1
                        continue
                    }
                }

                var textEnd = i
                while textEnd < count && chars[textEnd] != 0x3C { textEnd += 1 }

                if i < textEnd {
                    let raw = String(utf16CodeUnits: base + i, count: textEnd - i)
                    let decoded = decodeHTMLEntities(raw)
                    tokens.append(HighlightToken(text: decoded, scope: scopeStack.last ?? nil))
                }
                i = textEnd
            }
        }

        return tokens
    }

    private func findClosingAngle(_ chars: [UInt16], from start: Int, count: Int) -> Int? {
        var idx = start
        while idx < count {
            if chars[idx] == 0x3E { return idx } // '>'
            idx += 1
        }
        return nil
    }

    private func extractScope(from tag: String) -> String? {
        guard let classRange = tag.range(of: "class=\"hljs-") else { return nil }
        let scopeStart = classRange.upperBound
        guard let quoteEnd = tag[scopeStart...].firstIndex(of: "\"") else { return nil }
        return String(tag[scopeStart..<quoteEnd])
    }

    private func decodeHTMLEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return text.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
    }

    private func getContextLocked() -> JSContext {
        if let ctx = cachedContext { return ctx }
        let vm = JSVirtualMachine()!
        let ctx = JSContext(virtualMachine: vm)!
        ctx.exceptionHandler = { _, _ in }
        // 按需从资源包加载 highlight.min.js，避免在 VM 释放后仍在堆上长期保留一份 167KB 源码字符串
        ctx.evaluateScript(jsSourceProvider())
        cachedVM = vm
        cachedContext = ctx
        return ctx
    }
}

// MARK: - 主线程共享引擎入口

/// 主线程同步检测与高亮入口（复用全局单一 HighlightJSCore，不再额外常驻第二份 JS VM）
@MainActor
final class HighlightEngine {
    static let shared = HighlightEngine()

    private let core: HighlightJSCore

    private init() {
        core = HighlightJSCore.shared
    }

    typealias DetectionResult = HighlightJSCore.DetectionResult

    func detectLanguage(_ code: String) -> DetectionResult? {
        core.detectLanguage(code)
    }

    func highlight(_ code: String, language: String) -> [HighlightToken] {
        core.highlight(code, language: language)
    }
}

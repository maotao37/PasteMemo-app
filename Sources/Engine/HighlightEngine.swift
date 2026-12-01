import AppKit
import JavaScriptCore

// MARK: - Highlight Token

struct HighlightToken: Sendable {
    let text: String
    let scope: String?
}

// MARK: - 独立非隔离语法高亮核心（供主线程与后台 Actor 各自独占使用）

/// 封装独立的 JSVirtualMachine 与 JSContext，避免跨线程共享同一虚拟机或把高亮任务推回主线程。
final class HighlightJSCore {
    private let jsSource: String
    private var cachedVM: JSVirtualMachine?
    private var cachedContext: JSContext?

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

    init(jsSource: String) {
        self.jsSource = jsSource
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
        let ctx = getContext()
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
        if let cached = highlightCache[cacheKey] {
            if let idx = cacheKeys.firstIndex(of: cacheKey) {
                cacheKeys.remove(at: idx)
                cacheKeys.append(cacheKey)
            }
            return cached
        }

        let ctx = getContext()
        // 通过上下文变量传参，零字符串转义开销
        ctx.setObject(code, forKeyedSubscript: "__pmCode" as NSString)
        ctx.setObject(language, forKeyedSubscript: "__pmLang" as NSString)
        let script = "(function(){var v=hljs.highlight(__pmCode,{language:__pmLang,ignoreIllegals:true}).value;__pmCode='';return v;})()"

        guard let result = ctx.evaluateScript(script),
              !result.isUndefined,
              let html = result.toString()
        else { return [HighlightToken(text: code, scope: nil)] }

        let tokens = parseTokens(from: html)
        putCache(cacheKey, tokens)
        return tokens
    }

    private func putCache(_ key: Int, _ tokens: [HighlightToken]) {
        if highlightCache[key] != nil {
            cacheKeys.removeAll { $0 == key }
        } else if cacheKeys.count >= maxCacheSize, let oldest = cacheKeys.first {
            cacheKeys.removeFirst()
            highlightCache.removeValue(forKey: oldest)
        }
        highlightCache[key] = tokens
        cacheKeys.append(key)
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

    private func getContext() -> JSContext {
        if let ctx = cachedContext { return ctx }
        let vm = JSVirtualMachine()!
        let ctx = JSContext(virtualMachine: vm)!
        ctx.exceptionHandler = { _, _ in }
        ctx.evaluateScript(jsSource)
        cachedVM = vm
        cachedContext = ctx
        return ctx
    }
}

// MARK: - 主线程共享引擎入口

/// 主线程同步检测与高亮入口（保持既有对外接口兼容）
@MainActor
final class HighlightEngine {
    static let shared = HighlightEngine()

    static let bundledJSSource: String = HighlightJSCore.loadBundledJSSource()
    private let core: HighlightJSCore

    private init() {
        core = HighlightJSCore(jsSource: Self.bundledJSSource)
    }

    typealias DetectionResult = HighlightJSCore.DetectionResult

    func detectLanguage(_ code: String) -> DetectionResult? {
        core.detectLanguage(code)
    }

    func highlight(_ code: String, language: String) -> [HighlightToken] {
        core.highlight(code, language: language)
    }
}

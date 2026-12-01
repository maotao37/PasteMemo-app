import SwiftUI

@MainActor
enum L10n {
    static let supportedLanguages: [(code: String, name: String)] = [
        ("zh-Hans", "简体中文"),
        ("zh-Hant", "繁體中文"),
        ("en", "English"),
        ("ja", "日本語"),
        ("ko", "한국어"),
        ("fr", "Français"),
        ("de", "Deutsch"),
        ("es", "Español"),
        ("it", "Italiano"),
        ("ru", "Русский"),
        ("id", "Bahasa Indonesia"),
    ]

    /// 缓存当前语言对应的资源 Bundle，避免每次调用 L10n.tr 重复遍历文件系统并实例化 Bundle
    private static var cachedLanguageBundle: (code: String, bundle: Bundle)?

    static func tr(_ key: String) -> String {
        let lang = LanguageManager.shared.current
        let bundle: Bundle
        if let cached = cachedLanguageBundle, cached.code == lang {
            bundle = cached.bundle
        } else {
            let resolved: Bundle
            if let path = Bundle.pasteMemoResources.path(forResource: lang, ofType: "lproj")
                ?? Bundle.pasteMemoResources.paths(forResourcesOfType: "lproj", inDirectory: nil)
                    .first(where: { $0.lowercased().contains(lang.lowercased()) }),
               let lprojBundle = Bundle(path: path) {
                resolved = lprojBundle
            } else {
                resolved = .pasteMemoResources
            }
            cachedLanguageBundle = (lang, resolved)
            bundle = resolved
        }
        return NSLocalizedString(key, bundle: bundle, comment: "")
    }

    static func tr(_ key: String, _ args: CVarArg...) -> String {
        String(format: tr(key), arguments: args)
    }

    /// The resource bundle that holds our `.lproj` directories.
    /// Exposed for tests; production code resolves via `Bundle.pasteMemoResources`
    /// (the generated `Bundle.module` can't find the bundle in signed builds).
    static var resourceBundle: Bundle { .pasteMemoResources }
}

@MainActor
final class LanguageManager: ObservableObject {
    static let shared = LanguageManager()
    @AppStorage("appLanguage") var current: String = ""

    private init() {
        // Auto-detect system language on first launch
        if current.isEmpty {
            current = detectSystemLanguage()
        }
    }

    func setLanguage(_ lang: String) {
        current = lang
        objectWillChange.send()
    }

    /// Detect system language and match to supported languages
    private func detectSystemLanguage() -> String {
        let preferred = Locale.preferredLanguages
        let supportedCodes = L10n.supportedLanguages.map(\.code)

        for lang in preferred {
            // Exact match
            if supportedCodes.contains(lang) {
                return lang
            }
            // Prefix match: "zh-Hans-CN" → "zh-Hans", "ja-JP" → "ja"
            for code in supportedCodes {
                if lang.hasPrefix(code) {
                    return code
                }
            }
            // Base language match: "zh" → "zh-Hans"
            let base = lang.components(separatedBy: "-").first ?? lang
            if let match = supportedCodes.first(where: { $0.hasPrefix(base) }) {
                return match
            }
        }

        return "en"
    }
}

@MainActor
struct LocalizedViewModifier: ViewModifier {
    @ObservedObject private var languageManager = LanguageManager.shared

    func body(content: Content) -> some View {
        content
            .id(languageManager.current)
    }
}

extension View {
    @MainActor
    func localized() -> some View {
        modifier(LocalizedViewModifier())
    }
}

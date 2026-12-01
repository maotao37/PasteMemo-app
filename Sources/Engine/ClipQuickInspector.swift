//
//  ClipQuickInspector.swift
//  PasteMemo
//
//  Created by mao.tao on 2026/12/01.
//

import Foundation

/// 剪贴板条目轻量内容洞察结果，用于详情区与快捷预览区的即时检测与一键转换
struct ClipQuickInspection: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case json(summary: String, formatted: String, minified: String)
        case base64(preview: String, decoded: String)
        case trackedURL(cleanedURL: String)
        case encodedURL(decodedURL: String)
        case unixTimestamp(localTime: String, iso8601: String)
        case jwt(headerJSON: String, payloadJSON: String, expirationText: String?)
    }

    let kind: Kind
}

/// 纯本地内容特征检测与转换工具：识别 JSON、Base64、带追踪参数或编码的 URL、Unix 时间戳及 JWT 令牌。
enum ClipQuickInspector {
    /// 检测大小上限（128 KB），避免大文本拖动滚动或切行时卡顿
    static let maxInspectBytes = 128 * 1024

    /// 常见链接追踪参数模式（与内置清理规则保持一致并补充常见跟踪键）
    private static let trackingParamPatterns = [
        "utm_*", "fbclid", "gclid", "mc_cid", "mc_eid",
        "igshid", "si", "msclkid", "yclid", "_hsenc", "_hsmi", "mkt_tok", "spm"
    ]

    static func inspect(
        content: String,
        contentType: ClipContentType,
        isSensitive: Bool,
        now: Date = Date()
    ) -> [ClipQuickInspection] {
        guard !isSensitive else { return [] }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= maxInspectBytes else { return [] }
        guard contentType == .text || contentType == .code || contentType == .link else { return [] }

        var results: [ClipQuickInspection] = []

        if let jsonResult = inspectJSON(trimmed) {
            results.append(jsonResult)
        }
        if let jwtResult = inspectJWT(trimmed, now: now) {
            results.append(jwtResult)
        } else if let base64Result = inspectBase64(trimmed) {
            results.append(base64Result)
        }
        if let timestampResult = inspectUnixTimestamp(trimmed) {
            results.append(timestampResult)
        }
        if contentType == .link || trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            if let cleaned = cleanTrackingParams(from: trimmed) {
                results.append(.init(kind: .trackedURL(cleanedURL: cleaned)))
            }
            if trimmed.contains("%"),
               let decoded = trimmed.removingPercentEncoding,
               decoded != trimmed {
                results.append(.init(kind: .encodedURL(decodedURL: decoded)))
            }
        }

        return results
    }

    /// 使用纯 Foundation 剔除常见追踪查询参数，避免与视图层或业务规则类型耦合
    private static func cleanTrackingParams(from urlString: String) -> String? {
        guard var components = URLComponents(string: urlString),
              let queryItems = components.queryItems,
              !queryItems.isEmpty
        else { return nil }

        let filtered = queryItems.filter { item in
            let lower = item.name.lowercased()
            return !trackingParamPatterns.contains { pattern in
                if pattern.hasSuffix("*") {
                    return lower.hasPrefix(String(pattern.dropLast()))
                }
                return lower == pattern
            }
        }
        guard filtered.count < queryItems.count else { return nil }
        components.queryItems = filtered.isEmpty ? nil : filtered
        guard let cleaned = components.string, cleaned != urlString else { return nil }
        return cleaned
    }

    // MARK: - 分项检测

    private static func inspectJSON(_ trimmed: String) -> ClipQuickInspection? {
        guard (trimmed.hasPrefix("{") && trimmed.hasSuffix("}"))
            || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]"))
        else { return nil }
        guard let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: [])
        else { return nil }

        let formatted = TextTools.formatJSON(trimmed)
        let minified = TextTools.minifyJSON(trimmed)

        let summary: String
        if let dict = object as? [String: Any] {
            summary = "JSON {\(dict.count)}"
        } else if let array = object as? [Any] {
            summary = "JSON [\(array.count)]"
        } else {
            summary = "JSON"
        }
        return .init(kind: .json(summary: summary, formatted: formatted, minified: minified))
    }

    private static func inspectBase64(_ trimmed: String) -> ClipQuickInspection? {
        // 仅针对单行且长度 >= 12 的标准 Base64 文本，排除普通单词与短标识符误报
        guard !trimmed.contains(where: \.isWhitespace),
              trimmed.count >= 12,
              trimmed.count % 4 == 0
        else { return nil }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=")
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        // 若既不包含数字/+ / = 也没有大小写混合，很可能是纯字母英文单词，跳过避免噪音
        let hasDigitOrSymbol = trimmed.contains(where: { $0.isNumber || $0 == "+" || $0 == "/" || $0 == "=" })
        let hasUpper = trimmed.contains(where: \.isUppercase)
        let hasLower = trimmed.contains(where: \.isLowercase)
        guard hasDigitOrSymbol || (hasUpper && hasLower) else { return nil }

        let decoded = TextTools.base64Decode(trimmed)
        guard !decoded.isEmpty,
              decoded != trimmed,
              isPrintableUTF8(decoded)
        else { return nil }

        let flat = decoded.replacingOccurrences(of: "\n", with: " ")
        let preview = flat.count > 64 ? String(flat.prefix(64)) + "…" : flat
        return .init(kind: .base64(preview: preview, decoded: decoded))
    }

    private static func inspectUnixTimestamp(_ trimmed: String) -> ClipQuickInspection? {
        // 精确识别 10 位秒级或 13 位毫秒级整数时间戳（区间限定 2000-01-01 ~ 2100-01-01）
        guard trimmed.count == 10 || trimmed.count == 13,
              trimmed.allSatisfy(\.isASCII) && trimmed.allSatisfy(\.isNumber),
              let rawValue = Double(trimmed)
        else { return nil }

        let seconds = trimmed.count == 13 ? rawValue / 1000.0 : rawValue
        guard seconds >= 946_684_800, seconds <= 4_102_444_800 else { return nil }

        let date = Date(timeIntervalSince1970: seconds)
        let localFormatter = DateFormatter()
        localFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        localFormatter.timeZone = .current

        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.timeZone = TimeZone(secondsFromGMT: 0)
        return .init(
            kind: .unixTimestamp(
                localTime: localFormatter.string(from: date),
                iso8601: isoFormatter.string(from: date)
            )
        )
    }

    private static func inspectJWT(_ trimmed: String, now: Date) -> ClipQuickInspection? {
        guard !trimmed.contains(where: \.isWhitespace) else { return nil }
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].hasPrefix("eyJ"),
              let headerData = decodeBase64URL(String(parts[0])),
              let payloadData = decodeBase64URL(String(parts[1])),
              let headerObj = try? JSONSerialization.jsonObject(with: headerData),
              let payloadObj = try? JSONSerialization.jsonObject(with: payloadData),
              let headerPretty = prettyJSONString(headerObj),
              let payloadPretty = prettyJSONString(payloadObj)
        else { return nil }

        var expText: String? = nil
        if let dict = payloadObj as? [String: Any], let exp = dict["exp"] as? Double {
            let expDate = Date(timeIntervalSince1970: exp)
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
            formatter.timeZone = .current
            let suffix = expDate < now ? " (Expired)" : ""
            expText = formatter.string(from: expDate) + suffix
        }

        return .init(
            kind: .jwt(
                headerJSON: headerPretty,
                payloadJSON: payloadPretty,
                expirationText: expText
            )
        )
    }

    private static func decodeBase64URL(_ segment: String) -> Data? {
        guard !segment.isEmpty else { return nil }
        var base64 = segment
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: base64)
    }

    private static func prettyJSONString(_ object: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: data, encoding: .utf8)
        else { return nil }
        return str
    }

    private static func isPrintableUTF8(_ string: String) -> Bool {
        var controlCount = 0
        for scalar in string.unicodeScalars {
            if scalar.value < 0x20 && scalar != "\n" && scalar != "\r" && scalar != "\t" {
                controlCount += 1
            }
        }
        return controlCount == 0
    }
}

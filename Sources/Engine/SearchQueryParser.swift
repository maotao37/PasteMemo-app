//
//  SearchQueryParser.swift
//  PasteMemo
//
//  Created by mao.tao on 2026/12/01.
//

import Foundation

/// 结构化搜索语法解析结果，支持高级过滤算子与自由文本词元混合查询
struct ParsedSearchQuery: Equatable, Sendable {
    enum StateFilter: Equatable, Sendable {
        case pinned
        case favorite
        case sensitive
        case hasOCR
        case sms
    }

    struct Clause: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case contentType(ClipContentType)
            case sourceApp(String)
            case groupName(String)
            case state(StateFilter)
        }

        let kind: Kind
        let isNegated: Bool
    }

    let clauses: [Clause]
    let freeTokens: [String]
}

/// 将搜索框输入解析为结构化过滤算子（如 `type:image`、`app:"Google Chrome"`、`is:pinned`、`-is:sensitive`）与全文关键词。
enum SearchQueryParser {
    static func parse(_ raw: String) -> ParsedSearchQuery {
        let rawTokens = splitRespectingQuotes(raw)
        var clauses: [ParsedSearchQuery.Clause] = []
        var freeTokens: [String] = []

        for token in rawTokens {
            if let clause = parseOperator(token) {
                clauses.append(clause)
            } else {
                // 保持与常规分词一致：去引号后非空再作为文本词元
                let cleaned = stripOuterQuotes(token)
                if !cleaned.isEmpty {
                    freeTokens.append(cleaned)
                }
            }
        }
        return ParsedSearchQuery(clauses: clauses, freeTokens: freeTokens)
    }

    /// 识别单个过滤算子；若不是合法算子则返回 nil，退回普通全文关键词匹配
    private static func parseOperator(_ token: String) -> ParsedSearchQuery.Clause? {
        var working = token
        var isNegated = false
        if working.hasPrefix("-") || working.hasPrefix("!") {
            isNegated = true
            working.removeFirst()
        }

        guard let colonIdx = working.firstIndex(of: ":") else { return nil }
        let key = String(working[..<colonIdx]).lowercased()
        let rawValue = stripOuterQuotes(String(working[working.index(after: colonIdx)...]))
        guard !rawValue.isEmpty else { return nil }

        switch key {
        case "type", "t", "类型":
            guard let contentType = resolveContentType(rawValue) else { return nil }
            return .init(kind: .contentType(contentType), isNegated: isNegated)
        case "app", "source", "应用":
            return .init(kind: .sourceApp(rawValue), isNegated: isNegated)
        case "group", "g", "分组":
            return .init(kind: .groupName(rawValue), isNegated: isNegated)
        case "is", "status", "状态":
            guard let state = resolveState(rawValue) else { return nil }
            return .init(kind: .state(state), isNegated: isNegated)
        default:
            return nil
        }
    }

    static func resolveContentType(_ raw: String) -> ClipContentType? {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let exact = ClipContentType(rawValue: normalized) {
            return exact
        }
        switch normalized {
        case "txt", "plain", "文本", "文字":
            return .text
        case "snippet", "代码":
            return .code
        case "url", "web", "链接", "网址":
            return .link
        case "img", "pic", "photo", "图片", "图像":
            return .image
        case "hex", "rgb", "颜色", "色值":
            return .color
        case "files", "文件":
            return .file
        case "vid", "movie", "视频":
            return .video
        case "sound", "music", "音频":
            return .audio
        case "doc", "pdf", "文档":
            return .document
        case "zip", "压缩", "压缩包":
            return .archive
        case "app", "应用", "程序":
            return .application
        case "混合":
            return .mixed
        default:
            return nil
        }
    }

    private static func resolveState(_ raw: String) -> ParsedSearchQuery.StateFilter? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "pin", "pinned", "置顶":
            return .pinned
        case "fav", "favorite", "favorites", "star", "starred", "收藏":
            return .favorite
        case "sensitive", "secret", "private", "敏感":
            return .sensitive
        case "ocr", "text_ocr", "识字", "文字识别":
            return .hasOCR
        case "sms", "otp", "code", "验证码", "短信":
            return .sms
        default:
            return nil
        }
    }

    /// 按空白切分，同时保留成对引号内的空格（如 `app:"Google Chrome"`）
    private static func splitRespectingQuotes(_ raw: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuotes = false

        for ch in raw {
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
            } else if ch.isWhitespace && !inQuotes {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private static func stripOuterQuotes(_ value: String) -> String {
        var result = value
        if result.hasPrefix("\""), result.hasSuffix("\""), result.count >= 2 {
            result.removeFirst()
            result.removeLast()
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

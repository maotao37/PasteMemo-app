//
//  ClipQuickInspectorTests.swift
//  PasteMemoTests
//
//  Created by mao.tao on 2026/12/01.
//

import Foundation
import Testing
@testable import PasteMemo

@Suite("剪贴板智能特征洞察测试")
struct ClipQuickInspectorTests {

    @Test("敏感条目不触发快速洞察以避免泄密")
    func sensitiveItemsSkipped() {
        let items = ClipQuickInspector.inspect(
            content: #"{"token":"secret"}"#,
            contentType: .text,
            isSensitive: true
        )
        #expect(items.isEmpty)
    }

    @Test("JSON 识别、格式化与压缩")
    func jsonDetection() {
        let results = ClipQuickInspector.inspect(
            content: #"{"b":2,"a":1}"#,
            contentType: .code,
            isSensitive: false
        )
        #expect(results.count == 1)
        if case .json(let summary, let formatted, let minified) = results.first?.kind {
            #expect(summary == "JSON {2}")
            #expect(formatted.contains("\n"))
            #expect(minified == #"{"b":2,"a":1}"#)
        } else {
            Issue.record("预期检测到 JSON 类型")
        }
    }

    @Test("Base64 可读文本解码且屏蔽纯普通英文词")
    func base64Detection() {
        let valid = ClipQuickInspector.inspect(
            content: "SGVsbG8gUGFzdGVNZW1vIQ==",
            contentType: .text,
            isSensitive: false
        )
        #expect(valid.contains {
            if case .base64(_, let decoded) = $0.kind {
                return decoded == "Hello PasteMemo!"
            }
            return false
        })

        let plainWord = ClipQuickInspector.inspect(
            content: "Notification",
            contentType: .text,
            isSensitive: false
        )
        #expect(plainWord.isEmpty)
    }

    @Test("链接去除追踪参数与百分比解码")
    func urlCleaningAndDecoding() {
        let raw = "https://example.com/search?q=hello%20world&utm_source=x&fbclid=123"
        let results = ClipQuickInspector.inspect(
            content: raw,
            contentType: .link,
            isSensitive: false
        )
        #expect(results.contains {
            if case .trackedURL(let cleaned) = $0.kind {
                return !cleaned.contains("utm_source") && !cleaned.contains("fbclid")
            }
            return false
        })
        #expect(results.contains {
            if case .encodedURL(let decoded) = $0.kind {
                return decoded.contains("q=hello world")
            }
            return false
        })
    }

    @Test("Unix 10 位秒级时间戳识别")
    func unixTimestampDetection() {
        let results = ClipQuickInspector.inspect(
            content: "1700000000",
            contentType: .text,
            isSensitive: false
        )
        #expect(results.contains {
            if case .unixTimestamp(_, let iso) = $0.kind {
                return iso == "2023-11-14T22:13:20Z"
            }
            return false
        })
    }

    @Test("JWT 结构解析与过期判定")
    func jwtInspection() {
        // header: {"alg":"HS256","typ":"JWT"} -> eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9
        // payload: {"sub":"42","exp":1700000000} -> eyJzdWIiOiI0MiIsImV4cCI6MTcwMDAwMDAwMH0
        let jwt = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiI0MiIsImV4cCI6MTcwMDAwMDAwMH0.sig"
        let results = ClipQuickInspector.inspect(
            content: jwt,
            contentType: .text,
            isSensitive: false,
            now: Date(timeIntervalSince1970: 1_800_000_000)
        )
        #expect(results.contains {
            if case .jwt(let header, let payload, let exp) = $0.kind {
                return header.contains("HS256")
                    && payload.contains("\"sub\" : \"42\"")
                    && (exp?.contains("(Expired)") == true)
            }
            return false
        })
    }
}

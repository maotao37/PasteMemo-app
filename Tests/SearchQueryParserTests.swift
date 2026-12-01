//
//  SearchQueryParserTests.swift
//  PasteMemoTests
//
//  Created by mao.tao on 2026/12/01.
//

import Foundation
import Testing
@testable import PasteMemo

@Suite("结构化搜索语法解析测试")
struct SearchQueryParserTests {

    @Test("基础类型、应用与自由词混排解析")
    func mixedOperatorsAndTokens() {
        let parsed = SearchQueryParser.parse(#"type:image app:"Google Chrome" error log"#)
        #expect(parsed.clauses == [
            .init(kind: .contentType(.image), isNegated: false),
            .init(kind: .sourceApp("Google Chrome"), isNegated: false),
        ])
        #expect(parsed.freeTokens == ["error", "log"])
    }

    @Test("支持否定前缀与状态算子")
    func negatedAndStateClauses() {
        let parsed = SearchQueryParser.parse("-is:sensitive !type:file is:favorite group:工作")
        #expect(parsed.clauses == [
            .init(kind: .state(.sensitive), isNegated: true),
            .init(kind: .contentType(.file), isNegated: true),
            .init(kind: .state(.favorite), isNegated: false),
            .init(kind: .groupName("工作"), isNegated: false),
        ])
        #expect(parsed.freeTokens.isEmpty)
    }

    @Test("未知前缀与空值退回自由文本搜索")
    func unknownOperatorFallsBackToFreeText() {
        let parsed = SearchQueryParser.parse("https://example.com foo: bar:baz")
        #expect(parsed.clauses.isEmpty)
        #expect(parsed.freeTokens == ["https://example.com", "foo:", "bar:baz"])
    }

    @Test("中文别名与类型简写映射")
    func aliasResolution() {
        let parsed = SearchQueryParser.parse("类型:图片 t:url is:置顶 is:ocr")
        #expect(parsed.clauses == [
            .init(kind: .contentType(.image), isNegated: false),
            .init(kind: .contentType(.link), isNegated: false),
            .init(kind: .state(.pinned), isNegated: false),
            .init(kind: .state(.hasOCR), isNegated: false),
        ])
    }
}

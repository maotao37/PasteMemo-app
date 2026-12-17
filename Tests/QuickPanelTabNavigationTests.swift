//
//  QuickPanelTabNavigationTests.swift
//  PasteMemoTests
//
//  Created by mao.tao on 2026-12-17.
//

import Testing
@testable import PasteMemo

@Suite("QuickPanel tab navigation")
struct QuickPanelTabNavigationTests {
    private let tabs = ["pinned", "all", "text", "image", "link"]

    @Test("从全部向前切换到置顶")
    func stepBackwardFromAllReachesPinned() {
        let target = QuickPanelTabNavigation.steppedFilter(in: tabs, current: "all", delta: -1)
        #expect(target == "pinned")
    }

    @Test("已在最前分类（置顶）时再往前保持不动")
    func stepBackwardAtFirstStaysPut() {
        let target = QuickPanelTabNavigation.steppedFilter(in: tabs, current: "pinned", delta: -1)
        #expect(target == nil)
    }

    @Test("已在最后分类时再往后保持不动")
    func stepForwardAtLastStaysPut() {
        let target = QuickPanelTabNavigation.steppedFilter(in: tabs, current: "link", delta: 1)
        #expect(target == nil)
    }

    @Test("中间分类正常向后与向前步进")
    func stepMiddleItems() {
        #expect(QuickPanelTabNavigation.steppedFilter(in: tabs, current: "all", delta: 1) == "text")
        #expect(QuickPanelTabNavigation.steppedFilter(in: tabs, current: "image", delta: -1) == "text")
    }

    @Test("当前分类不在列表中时按方向兜底")
    func missingCurrentFallsBackByDirection() {
        #expect(QuickPanelTabNavigation.steppedFilter(in: tabs, current: "unknown", delta: 1) == "pinned")
        #expect(QuickPanelTabNavigation.steppedFilter(in: tabs, current: "unknown", delta: -1) == "link")
    }

    @Test("空列表安全返回 nil")
    func emptyListReturnsNil() {
        #expect(QuickPanelTabNavigation.steppedFilter(in: [String](), current: "all", delta: 1) == nil)
        #expect(QuickPanelTabNavigation.steppedFilter(in: [String](), current: "all", delta: -1) == nil)
    }
}

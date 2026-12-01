//
//  ClipQuickInspectorBar.swift
//  PasteMemo
//
//  Created by mao.tao on 2026/12/01.
//

import SwiftUI

/// 剪贴板智能特征洞察条：展示 JSON/Base64/URL/时间戳/JWT 的一键复制、替换与只读解析浮层
struct ClipQuickInspectorBar: View {
    let inspections: [ClipQuickInspection]
    let onCopy: (String) -> Void
    var onReplace: ((String) -> Void)? = nil

    @State private var jwtSheetContent: JWTModalPayload?
    @Environment(\.colorScheme) private var colorScheme

    private struct JWTModalPayload: Identifiable {
        let id = UUID()
        let header: String
        let payload: String
        let expiration: String?
    }

    var body: some View {
        if !inspections.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(inspections.enumerated()), id: \.offset) { _, item in
                        chips(for: item)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            .background(
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .opacity(colorScheme == .dark ? 0.55 : 0.72)
            )
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07))
                    .frame(height: 0.5)
            }
            .popover(item: $jwtSheetContent, arrowEdge: .bottom) { modal in
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(L10n.tr("inspector.jwt.inspect"), systemImage: "key.viewfinder")
                            .font(.system(size: 13, weight: .semibold))
                        Spacer()
                        if let exp = modal.expiration {
                            Text(L10n.tr("inspector.jwt.expires", exp))
                                .font(.system(size: 11))
                                .foregroundStyle(exp.contains("Expired") ? .red : .secondary)
                        }
                    }
                    jwtSection(title: L10n.tr("inspector.jwt.header"), json: modal.header)
                    jwtSection(title: L10n.tr("inspector.jwt.payload"), json: modal.payload)
                }
                .padding(14)
                .frame(width: 380)
            }
        }
    }

    @ViewBuilder
    private func chips(for inspection: ClipQuickInspection) -> some View {
        switch inspection.kind {
        case .json(let summary, let formatted, let minified):
            badgePill(summary, icon: "curlybraces", tint: .orange)
            actionChip(L10n.tr("inspector.json.format"), icon: "text.alignleft", replaceValue: { formatted }) {
                onCopy(formatted)
            }
            actionChip(L10n.tr("inspector.json.minify"), icon: "arrow.down.right.and.arrow.up.left", replaceValue: { minified }) {
                onCopy(minified)
            }

        case .base64(let preview, let decoded):
            actionChip(L10n.tr("inspector.base64.copy", preview), icon: "lock.open.rotation", replaceValue: { decoded }) {
                onCopy(decoded)
            }

        case .trackedURL(let cleanedURL):
            actionChip(L10n.tr("inspector.url.clean"), icon: "sparkles", replaceValue: { cleanedURL }) {
                onCopy(cleanedURL)
            }

        case .encodedURL(let decodedURL):
            actionChip(L10n.tr("inspector.url.decode"), icon: "link", replaceValue: { decodedURL }) {
                onCopy(decodedURL)
            }

        case .unixTimestamp(let localTime, let iso8601):
            actionChip(localTime, icon: "clock") {
                onCopy(localTime)
            }
            actionChip(L10n.tr("inspector.timestamp.copyISO"), icon: "calendar") {
                onCopy(iso8601)
            }

        case .jwt(let header, let payload, let expiration):
            actionChip(L10n.tr("inspector.jwt.inspect"), icon: "key.viewfinder") {
                jwtSheetContent = JWTModalPayload(header: header, payload: payload, expiration: expiration)
            }
        }
    }

    private func badgePill(_ title: String, icon: String, tint: Color) -> some View {
        let isDark = colorScheme == .dark
        return HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
            Text(title)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
        }
        .foregroundStyle(isDark ? Color.white.opacity(0.92) : tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(tint.opacity(isDark ? 0.22 : 0.12), in: Capsule())
        .overlay(
            Capsule().strokeBorder(tint.opacity(isDark ? 0.36 : 0.22), lineWidth: 0.65)
        )
    }

    @ViewBuilder
    private func actionChip(
        _ title: String,
        icon: String,
        replaceValue: (() -> String)? = nil,
        action: @escaping () -> Void
    ) -> some View {
        let isDark = colorScheme == .dark
        let baseButton = Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .medium))
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(isDark ? 0.10 : 0.055), in: Capsule())
            .overlay(
                Capsule().strokeBorder(Color.primary.opacity(isDark ? 0.16 : 0.10), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .pointerCursor()

        if let replaceValue, let onReplace {
            baseButton.contextMenu {
                Button(L10n.tr("inspector.applyReplace")) {
                    onReplace(replaceValue())
                }
            }
        } else {
            baseButton
        }
    }

    private func jwtSection(title: String, json: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    onCopy(json)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .pointerCursor()
            }
            ScrollView {
                Text(json)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .frame(maxHeight: 130)
            .background(
                RoundedRectangle(cornerRadius: PasteMemoVisualStyle.thumbRadius, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )
        }
    }
}

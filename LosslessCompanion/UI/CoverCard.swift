//
//  CoverCard.swift
//  LosslessCompanion
//
//  封面卡片。專輯、播放列表、串流專輯與目錄結果共用，滑過、按下與鍵盤的反應才會一致。
//

import SwiftUI

enum CoverCardMetrics {
    static let side: CGFloat = 170
}

/// 封面與標題點了會打開；滑過時封面左下角出現播放鈕。副標題可以是連結，所以放在按鈕外面
struct CoverCard<Cover: View, Subtitle: View>: View {
    let title: String
    var play: (() -> Void)?
    /// 點了會離開 App（Apple Music 目錄），滑過時用箭頭先說清楚
    var opensExternally = false
    let open: () -> Void
    @ViewBuilder let cover: () -> Cover
    @ViewBuilder let subtitle: () -> Subtitle

    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 6) {
                    cover()
                        .frame(width: CoverCardMetrics.side, height: CoverCardMetrics.side)
                        .shadow(color: .black.opacity(0.14), radius: 6, y: 3)
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                }
                .frame(width: CoverCardMetrics.side, alignment: .leading)
            }
            .buttonStyle(CoverButtonStyle())
            .overlay(alignment: .topLeading) {
                corner
                    .padding(8)
                    .frame(width: CoverCardMetrics.side, height: CoverCardMetrics.side, alignment: .bottomLeading)
                    .opacity(isHovering ? 1 : 0)
                    .animation(Motion.hover, value: isHovering)
                    .allowsHitTesting(isHovering)
                    .accessibilityHidden(true)
            }
            subtitle()
        }
        .frame(width: CoverCardMetrics.side, alignment: .leading)
        .tracksHover($isHovering)
        .accessibilityActions {
            if let play { Button("播放", action: play) }
        }
    }

    @ViewBuilder
    private var corner: some View {
        if let play {
            Button(action: play) {
                // 三角形的重心偏左，往右移一點看起來才置中
                Image(systemName: "play.fill").offset(x: 1)
            }
            .buttonStyle(CoverPlayButtonStyle())
            .focusable(false)
            .help("播放")
        }
        else if opensExternally {
            Image(systemName: "arrow.up.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.onAccent)
                .frame(width: 24, height: 24)
                .background(Theme.accent, in: Circle())
                .allowsHitTesting(false)
        }
    }
}

/// 卡片的副標題
struct CardSubtitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Theme.secondaryInk)
            .lineLimit(1)
    }
}

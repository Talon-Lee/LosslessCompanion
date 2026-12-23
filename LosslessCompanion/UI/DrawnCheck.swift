//
//  DrawnCheck.swift
//  LosslessCompanion
//
//  自己畫出來的勾：核取方塊、圓形的選取記號、做完時收成一個勾的進度環。
//  底色先到，勾再一筆畫完，共 180ms；取消時往回收並淡掉，120ms。從鍵盤來的直接到位。
//

import SwiftUI

extension Motion {
    /// 勾一筆畫完
    static let draw = Animation.easeOut(duration: 0.18)
}

/// 勾的那一筆，從左邊的短畫開始
struct CheckStroke: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX + rect.width * 0.27, y: rect.minY + rect.height * 0.53))
            path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.44, y: rect.minY + rect.height * 0.70))
            path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.75, y: rect.minY + rect.height * 0.33))
        }
    }
}

struct DrawnCheck: View {
    let isOn: Bool
    var isRound = false
    var side: CGFloat = 14
    /// 還沒勾時有沒有外框。進度環自己就是框
    var showsOutline = true

    /// 「減少動態效果」時勾不用畫的，跟著底色一起淡入
    private var drawn: CGFloat { isOn || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : 0 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: isRound ? side / 2 : side * 0.26, style: isRound ? .circular : .continuous)
        ZStack {
            if showsOutline { shape.strokeBorder(Theme.secondaryInk.opacity(0.75), lineWidth: 1) }
            shape.fill(Theme.accent)
                .opacity(isOn ? 1 : 0)
                .animation(Motion.unlessKeyboard(Motion.hover), value: isOn)
            CheckStroke()
                .trim(from: 0, to: drawn)
                .stroke(Theme.onAccent, style: StrokeStyle(lineWidth: side * 0.12, lineCap: .round, lineJoin: .round))
                .opacity(isOn ? 1 : 0)
                .animation(Motion.unlessKeyboard(isOn ? Motion.draw : Motion.hover), value: isOn)
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

/// 和系統核取方塊一樣大、一樣用，勾是畫出來的，顏色跟著主題
struct DrawnCheckboxStyle: ToggleStyle {
    /// 整列已經說明是什麼時不畫文字，輔助使用仍然念得到
    var showsLabel = true

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 7) {
                DrawnCheck(isOn: configuration.isOn)
                if showsLabel { configuration.label.foregroundStyle(Theme.ink) }
            }
            // 方塊只有 14pt，點擊區往外多出來
            .contentShape(Rectangle().inset(by: -7))
        }
        .buttonStyle(CheckButtonStyle())
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.checkbox)
        }
    }
}

private struct CheckButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
            .animation(configuration.isPressed ? nil : Motion.hover, value: configuration.isPressed)
            .animation(Motion.hover, value: isEnabled)
    }
}

/// 進度環。做完時環走滿，收成一個勾
struct ProgressCheck: View {
    let fraction: Double
    let isDone: Bool
    var side: CGFloat = 18

    private static let lineWidth: CGFloat = 2

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(Theme.ink.opacity(0.14), lineWidth: Self.lineWidth)
            Circle()
                .inset(by: Self.lineWidth / 2)
                .trim(from: 0, to: isDone ? 1 : fraction)
                .stroke(Theme.accent, style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(Motion.hover, value: isDone ? 1 : fraction)
            DrawnCheck(isOn: isDone, isRound: true, side: side, showsOutline: false)
        }
        .frame(width: side, height: side)
        .accessibilityRepresentation { ProgressView(value: isDone ? 1 : fraction) }
    }
}

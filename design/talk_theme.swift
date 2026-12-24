import SwiftUI
import AppKit

enum TalkTheme: String, CaseIterable, Identifiable {
    case aurora, lavender, paper, matcha, sakura, graphite, amber, obsidian
    var id: String { rawValue }
    var title: String {
        switch self {
        case .aurora: "极光玻璃"
        case .lavender: "暮霭紫藤"
        case .paper: "暖纸奶油"
        case .matcha: "青苔抹茶"
        case .sakura: "落樱薄雾"
        case .graphite: "午夜石墨"
        case .amber: "琥珀书房"
        case .obsidian: "深海曜石"
        }
    }
    var subtitle: String {
        switch self {
        case .aurora: "一点清透，一点灵感"
        case .lavender: "黄昏时分的一缕微光"
        case .paper: "像翻开一本随手笔记"
        case .matcha: "雨后窗台的淡绿"
        case .sakura: "微风掠过淡粉晨光"
        case .graphite: "留一盏安静的夜灯"
        case .amber: "暖黄台灯下的旧木桌"
        case .obsidian: "潜入静谧的靛蓝深海"
        }
    }
    var modeLabel: String {
        switch appearance?.name {
        case nil: "跟随系统"
        case .darkAqua: "深色"
        default: "浅色"
        }
    }
    var accent: Color {
        switch self {
        case .aurora: Color(red: 0.55, green: 0.75, blue: 0.95)
        case .lavender: Color(red: 0.56, green: 0.47, blue: 0.84)
        case .paper: Color(red: 0.69, green: 0.34, blue: 0.22)
        case .matcha: Color(red: 0.26, green: 0.51, blue: 0.37)
        case .sakura: Color(red: 0.73, green: 0.34, blue: 0.45)
        case .graphite: Color(red: 0.46, green: 0.79, blue: 0.72)
        case .amber: Color(red: 0.84, green: 0.62, blue: 0.32)
        case .obsidian: Color(red: 0.34, green: 0.65, blue: 0.96)
        }
    }
    /// 悬浮入口使用饱和实色，不影响聊天界面的柔和强调色。
    var iconAccent: Color {
        switch self {
        case .aurora: Color(red: 0.16, green: 0.46, blue: 0.90)
        case .lavender: Color(red: 0.44, green: 0.33, blue: 0.78)
        case .paper, .matcha, .sakura: accent
        case .graphite: Color(red: 0.20, green: 0.65, blue: 0.54)
        case .amber: Color(red: 0.82, green: 0.56, blue: 0.22)
        case .obsidian: Color(red: 0.22, green: 0.54, blue: 0.92)
        }
    }
    var iconBackground: Color {
        switch self {
        case .aurora: Self.adaptive(
            light: NSColor(calibratedRed: 0.96, green: 0.98, blue: 1, alpha: 1),
            dark: NSColor(calibratedRed: 0.13, green: 0.18, blue: 0.24, alpha: 1))
        case .lavender: Self.adaptive(
            light: NSColor(calibratedRed: 0.97, green: 0.96, blue: 1, alpha: 1),
            dark: NSColor(calibratedRed: 0.16, green: 0.14, blue: 0.23, alpha: 1))
        default: card
        }
    }
    var onAccent: Color {
        switch self {
        case .aurora: Color(red: 0.12, green: 0.28, blue: 0.45)
        case .amber: Color(red: 0.16, green: 0.11, blue: 0.05)
        case .obsidian: Color(red: 0.05, green: 0.12, blue: 0.22)
        default: .white
        }
    }
    var ink: Color {
        switch self {
        case .aurora: Self.adaptive(
            light: NSColor(calibratedRed: 0.18, green: 0.40, blue: 0.65, alpha: 1),
            dark: NSColor(calibratedRed: 0.64, green: 0.82, blue: 1, alpha: 1))
        case .lavender: Self.adaptive(
            light: NSColor(calibratedRed: 0.38, green: 0.28, blue: 0.66, alpha: 1),
            dark: NSColor(calibratedRed: 0.76, green: 0.70, blue: 0.96, alpha: 1))
        case .amber: Color(red: 0.90, green: 0.71, blue: 0.43)
        case .obsidian: Color(red: 0.52, green: 0.77, blue: 1)
        default: accent
        }
    }
    var background: Color {
        switch self {
        case .aurora: Self.adaptive(
            light: NSColor(calibratedRed: 0.94, green: 0.97, blue: 1, alpha: 0.94),
            dark: NSColor(calibratedRed: 0.10, green: 0.15, blue: 0.22, alpha: 0.94))
        case .lavender: Self.adaptive(
            light: NSColor(calibratedRed: 0.96, green: 0.95, blue: 0.99, alpha: 0.94),
            dark: NSColor(calibratedRed: 0.13, green: 0.12, blue: 0.19, alpha: 0.94))
        case .paper: Color(red: 0.98, green: 0.96, blue: 0.91)
        case .matcha: Color(red: 0.94, green: 0.97, blue: 0.94)
        case .sakura: Color(red: 0.99, green: 0.95, blue: 0.96)
        case .graphite: Color(red: 0.10, green: 0.12, blue: 0.14)
        case .amber: Color(red: 0.12, green: 0.10, blue: 0.09)
        case .obsidian: Color(red: 0.07, green: 0.10, blue: 0.15)
        }
    }
    var card: Color {
        switch self {
        case .aurora: Self.adaptive(
            light: NSColor(calibratedRed: 0.98, green: 0.99, blue: 1, alpha: 0.85),
            dark: NSColor(calibratedRed: 0.14, green: 0.20, blue: 0.28, alpha: 0.85))
        case .lavender: Self.adaptive(
            light: NSColor(calibratedRed: 0.99, green: 0.985, blue: 1, alpha: 0.86),
            dark: NSColor(calibratedRed: 0.18, green: 0.16, blue: 0.25, alpha: 0.86))
        case .paper: Color(red: 1, green: 0.99, blue: 0.96)
        case .matcha: Color(red: 0.98, green: 0.995, blue: 0.98)
        case .sakura: Color(red: 1, green: 0.985, blue: 0.99)
        case .graphite: Color(red: 0.15, green: 0.17, blue: 0.19)
        case .amber: Color(red: 0.17, green: 0.15, blue: 0.13)
        case .obsidian: Color(red: 0.11, green: 0.15, blue: 0.22)
        }
    }
    /// 由原生窗口统一控制外观；nil 明确移除覆盖，恢复跟随系统。
    var appearance: NSAppearance? {
        switch self {
        case .aurora, .lavender: nil
        case .paper, .matcha, .sakura: NSAppearance(named: .aqua)
        case .graphite, .amber, .obsidian: NSAppearance(named: .darkAqua)
        }
    }

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }
}

struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) { }
}

struct CornerMark: View {
    var color: Color
    var size: CGFloat = 30
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.31).fill(color)
            HStack(alignment: .top, spacing: size * 0.09) {
                Capsule().frame(width: size * 0.13, height: size * 0.29)
                Capsule().frame(width: size * 0.13, height: size * 0.22).offset(y: size * 0.07)
            }
            .foregroundStyle(.white).rotationEffect(.degrees(14))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct QuietIconButton: View {
    let symbol: String
    let help: String
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary).frame(width: 28, height: 28)
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
}

import SwiftUI

/// 用户主页、账户菜单、账户页共用的样式组件

/// 等级徽章：按等级换色
struct LevelBadge: View {
    let level: Int
    var compact = false

    static func color(_ level: Int) -> Color {
        switch level {
        case ...1: .gray
        case 2: .green
        case 3: .teal
        case 4: .blue
        case 5: .purple
        default: .orange
        }
    }

    var body: some View {
        let c = Self.color(level)
        Text("Lv\(level)")
            .font(.system(size: compact ? 10 : 11, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, compact ? 5 : 7)
            .padding(.vertical, compact ? 1 : 2)
            .background(Capsule().fill(LinearGradient(colors: [c, c.opacity(0.7)], startPoint: .topLeading,
                                                      endPoint: .bottomTrailing)))
    }
}

/// 彩色圆角方块里的白色图标（系统设置风格）
struct IconTile: View {
    let systemName: String
    let color: Color
    var size: CGFloat = 22

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).fill(color.gradient))
            .accessibilityHidden(true)
    }
}

/// 大号数字 + 小标签
struct StatItem: View {
    let value: String
    let label: String

    var body: some View {
        VStack(spacing: 2) {
            Text(value).font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// 头像外加一圈描边
struct RingAvatar: View {
    let uid: Int
    var size: CGFloat = 64

    var body: some View {
        Avatar(uid: uid, size: size)
            .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: max(size / 22, 2)))
            .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
    }
}

/// 等级进度条：圆头、按等级着色
struct LevelBar: View {
    let fraction: Double
    let color: Color
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule().fill(LinearGradient(colors: [color.opacity(0.7), color], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(geo.size.width * min(max(fraction, 0), 1), height))
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityValue("\(Int(fraction * 100))%")
    }
}

/// 鼠标移上去整行高亮
struct HoverHighlight: ViewModifier {
    var cornerRadius: CGFloat = 6
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(hovering ? Color.primary.opacity(0.07) : .clear))
            .onHover { hovering = $0 }
    }
}

extension View {
    /// 卡片：浅底、细边、圆角；浅色和深色模式都看得出层次
    func card(padding: CGFloat = 16) -> some View {
        self.padding(padding)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.035)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }

    func hoverHighlight(cornerRadius: CGFloat = 6) -> some View { modifier(HoverHighlight(cornerRadius: cornerRadius)) }
}

extension Int {
    /// 1608 → "1,608"
    var grouped: String { formatted(.number) }
}

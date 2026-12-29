import SwiftUI

/// 界面共用的语义颜色、字体、间距和动效；正文主题由 ReadTheme 管理。
enum DS {

    // MARK: - 间距标度（4pt 基准）

    enum Spacing {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 28
    }

    // MARK: - 圆角

    enum Radius {
        static let sm: CGFloat = 6
        static let md: CGFloat = 10
        static let lg: CGFloat = 14
        static let xl: CGFloat = 20
        /// 封面圆角
        static let cover: CGFloat = 8
    }

    // MARK: - 封面尺寸

    enum Cover {
        /// 书架网格封面宽度
        static let gridWidth: CGFloat = 104
        /// 标准 2:3 比例
        static let ratio: CGFloat = 3.0 / 2.0
        static var gridHeight: CGFloat { gridWidth * ratio }
        /// 列表 / 搜索结果封面
        static let listWidth: CGFloat = 60
        static var listHeight: CGFloat { listWidth * ratio }
        /// 详情页大封面
        static let detailWidth: CGFloat = 120
        static var detailHeight: CGFloat { detailWidth * ratio }
    }

    // MARK: - 动效

    enum Motion {
        static let quick: Animation = .spring(response: 0.3, dampingFraction: 0.9)
        static let standard: Animation = .spring(response: 0.35, dampingFraction: 0.85)
        static let gentle: Animation = .spring(response: 0.4, dampingFraction: 1.0)
    }

    // MARK: - 品牌色

    /// 主色：墨青，偏冷的沉稳色，长时间阅读不刺眼
    static let accent = Color(light: .init(hex: 0x2C6E63), dark: .init(hex: 0x4FA396))
    /// 次要强调：暖橙，用于更新提示、角标
    static let highlight = Color(light: .init(hex: 0xD97706), dark: .init(hex: 0xF59E0B))

    /// 卡片背景
    static let card = Color(light: .init(hex: 0xFFFFFF), dark: .init(hex: 0x1C1C1E))
    /// 页面背景
    static let canvas = Color(light: .init(hex: 0xF6F6F8), dark: .init(hex: 0x000000))
    /// 分隔线
    static let separator = Color.primary.opacity(0.08)
    /// 封面占位
    static let placeholder = Color.primary.opacity(0.06)
}

// MARK: - Color 便利构造

extension Color {
    /// 十六进制构造
    init(hex: UInt32, alpha: Double = 1) {
        let r = Double((hex >> 16) & 0xFF) / 255
        let g = Double((hex >> 8) & 0xFF) / 255
        let b = Double(hex & 0xFF) / 255
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }

    /// 按深浅色模式取不同值
    init(light: Color, dark: Color) {
        #if canImport(UIKit)
        self.init(uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light)
        })
        #else
        self = light
        #endif
    }
}

// MARK: - 通用修饰器

/// 卡片容器样式（统一毛玻璃质感）。
/// 全 App 的 .cardStyle() 调用共用此实现，与发现页的玻璃卡观感一致。
struct CardStyle: ViewModifier {
    var padding: CGFloat = DS.Spacing.md

    func body(content: Content) -> some View {
        content.modifier(GlassCardStyle(padding: padding))
    }
}

/// 毛玻璃质感卡片。
///
/// 参考「列表界面如何做出设计感」的做法：上透下实的白色渐变（玻璃通透感）
/// + 反向渐变描边（折射厚度）+ 系统材质模糊 + 柔和外投影（与背景拉开距离）。
struct GlassCardStyle: ViewModifier {
    var padding: CGFloat = DS.Spacing.md

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.9), Color.white.opacity(0.62)],
                            startPoint: .top, endPoint: .bottom
                        )
                    )
                    .background(
                        .ultraThinMaterial,
                        in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.9), Color.white.opacity(0.15)],
                            startPoint: .top, endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
            )
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
            .shadow(color: DS.accent.opacity(0.12), radius: 12, x: 0, y: 6)
    }
}

/// 全 App 通用的清透渐变背景，衬托毛玻璃卡片的轻质感。
struct AppBackground: View {
    var body: some View {
        // 用户要求主界面白色背景（深色模式下为纯黑）
        Color(light: .white, dark: .black)
            .ignoresSafeArea()
    }
}

/// 兼容旧名：发现页曾用 DiscoverBackground，现统一为 AppBackground。
typealias DiscoverBackground = AppBackground

/// 浮动功能层的磨砂玻璃：系统材质负责真实模糊，薄高光渐变只补边缘折射感。
/// 只用于顶栏、底栏等 chrome，不用于正文或内容卡片，避免浅色叠浅色发糊。
struct FrostedChromeStyle: ViewModifier {
    var radius: CGFloat = 28
    var material: Material = .thinMaterial

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                ZStack {
                    shape.fill(material)
                    shape.fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.30), Color.white.opacity(0.08)],
                            startPoint: .top, endPoint: .bottom
                        )
                    )
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.85), Color.white.opacity(0.18)],
                        startPoint: .top, endPoint: .bottom
                    ),
                    lineWidth: 1
                )
            )
            .shadow(color: Color.black.opacity(0.16), radius: 18, x: 0, y: 8)
    }
}

/// 按下即反馈：轻微缩放与变淡，松手以弹簧回到原位。
struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.85),
                       value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PressableButtonStyle {
    static var pressable: PressableButtonStyle { PressableButtonStyle() }
}

extension View {
    func frostedChrome(radius: CGFloat = 28,
                       material: Material = .thinMaterial) -> some View {
        modifier(FrostedChromeStyle(radius: radius, material: material))
    }

    func cardStyle(padding: CGFloat = DS.Spacing.md) -> some View {
        modifier(CardStyle(padding: padding))
    }

    /// 毛玻璃卡片样式
    func glassCardStyle(padding: CGFloat = DS.Spacing.md) -> some View {
        modifier(GlassCardStyle(padding: padding))
    }

    /// 轻量胶囊标签
    func chipStyle(color: Color = DS.accent) -> some View {
        self
            .font(.caption2)
            .padding(.horizontal, DS.Spacing.sm)
            .padding(.vertical, DS.Spacing.xxs)
            .background(color.opacity(0.12))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}

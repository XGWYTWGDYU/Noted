import SwiftUI

/// 流光:Noted 的设计语言。
/// 光从物体内部发出,在边缘收成一圈亮边;一切内容都放在卡片上。
/// 三种材质:Card 浮在底上,Tint 是一层平的底色,Glow 是会发光的可按物体。
/// 凹陷的 Groove 只留给窗口左上角的三颗圆钮,别处不用。
/// 正文保持安静:只有「卡片」子页面才用 Card,其余的块最多一层平的底色。
enum Flux {
    static let canvas = adaptive(0xE9EAED, 0x111215)
    static let card = adaptive(0xF6F7F9, 0x1C1D21)
    static let raised = adaptive(0xFFFFFF, 0x26282D)
    static let ink = adaptive(0x22252B, 0xECEEF2)
    static let soft = adaptive(0x5D636E, 0xA9AEB8)
    static let faint = adaptive(0x8A909B, 0x7D828D)
    static let line = adaptive(0xDCDEE3, 0x33353B)

    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        #if os(macOS)
        Color(nsColor: NSColor(name: nil) { a in
            NSColor(Color(hex: a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light))
        })
        #else
        Color(uiColor: UIColor { UIColor(Color(hex: $0.userInterfaceStyle == .dark ? dark : light)) })
        #endif
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

/// 界面默认是中性的墨色 `ink`,没有主题色。其余六种颜色只用在颜色有含义的地方:标签、提示块、状态。
/// 每种颜色带一个能在浅底上读清的深色,用于字形。
enum Glow: String, CaseIterable, Identifiable {
    case ink, sky, mint, amber, coral, rose, violet
    /// 供标签等按名字取色,不含墨色。
    static let allCases: [Glow] = [.sky, .mint, .amber, .coral, .rose, .violet]
    var id: String { rawValue }
    var color: Color {
        switch self {
        case .ink: Flux.ink.opacity(0.45)  // 只用来铺底,本身就要淡
        case .sky: Color(hex: 0x38BDFB)
        case .mint: Color(hex: 0x4FD39A)
        case .amber: Color(hex: 0xF7BC4B)
        case .coral: Color(hex: 0xF58A7C)
        case .rose: Color(hex: 0xF07DB4)
        case .violet: Color(hex: 0x9B8CFA)
        }
    }
    var deep: Color {
        switch self {
        case .ink: Flux.ink
        case .sky: Flux.adaptive(0x0873A8, 0x7CD5FF)
        case .mint: Flux.adaptive(0x14794D, 0x86E8BD)
        case .amber: Flux.adaptive(0x8A5A00, 0xFFD588)
        case .coral: Flux.adaptive(0xA8392A, 0xFFB3A8)
        case .rose: Flux.adaptive(0xA52B69, 0xFFADD2)
        case .violet: Flux.adaptive(0x5643C4, 0xC2B8FF)
        }
    }
    /// 主按钮描边的细光:自己的颜色,中间只掺一点相邻的光色。
    var rim: [Color] {
        let near: Glow = switch self {
        case .ink: .ink
        case .sky: .violet
        case .mint: .sky
        case .amber: .coral
        case .coral: .rose
        case .rose: .violet
        case .violet: .sky
        }
        return self == .ink ? [Flux.ink.opacity(0.3), Flux.ink.opacity(0.12), Flux.ink.opacity(0.3)] : [color, near.color, color]
    }
    var name: String {
        switch self {
        case .ink: "墨"
        case .sky: "晴空"
        case .mint: "薄荷"
        case .amber: "琥珀"
        case .coral: "珊瑚"
        case .rose: "蔷薇"
        case .violet: "紫藤"
        }
    }
    /// 同一个名字总是得到同一种颜色。
    static func of(_ s: String) -> Glow {
        allCases[Int(s.unicodeScalars.reduce(UInt32(7)) { $0 &* 31 &+ $1.value } % UInt32(allCases.count))]
    }
}

// MARK: - 卡片

struct FluxCard: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    var radius: CGFloat
    var fill: Color
    var lifted: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let dark = scheme == .dark
        content
            .background {
                shape.fill(fill)
                    .shadow(color: .black.opacity(dark ? 0.4 : lifted ? 0.13 : 0.06), radius: lifted ? 22 : 9, y: lifted ? 12 : 4)
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: dark ? [.white.opacity(0.2), .white.opacity(0.05), .white.opacity(0.1)] : [.white, .white.opacity(0.65), .white],
                        startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: dark ? 1 : 1.5)
                .allowsHitTesting(false)
            }
    }
}

/// 凹槽:上缘有内阴影,下缘接住一道光。整个应用只有 Mac 窗口左上角的三颗圆钮用它。
struct FluxGroove<S: InsettableShape>: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    var shape: S
    func body(content: Content) -> some View {
        let dark = scheme == .dark
        content.background {
            shape.fill(
                (dark ? Color.black.opacity(0.28) : Color(hex: 0xEDEEF1))
                    .shadow(.inner(color: .black.opacity(dark ? 0.55 : 0.12), radius: 3, y: 2)))
            shape.strokeBorder(LinearGradient(colors: [.clear, .white.opacity(dark ? 0.12 : 1)], startPoint: .center, endPoint: .bottom), lineWidth: 1)
        }
    }
}

extension View {
    func fluxCard(_ radius: CGFloat = 22, fill: Color = Flux.card, lifted: Bool = false) -> some View {
        modifier(FluxCard(radius: radius, fill: fill, lifted: lifted))
    }
    func fluxGroove() -> some View { modifier(FluxGroove(shape: Capsule())) }
    /// 正文里的块用的底色:平的,不浮起,不发光。
    func fluxTint(_ color: Color = Flux.ink.opacity(0.045), radius: CGFloat = 12) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(color))
    }
}

// MARK: - 按钮

/// 主按钮:一片透明的玻璃,边缘有一圈很淡的静止细光。底色是平的,没有渐变、高光条和彩色投影。
struct GlowButtonStyle: ButtonStyle {
    var glow: Glow = .ink
    var compact = false
    func makeBody(configuration: Configuration) -> some View { Face(style: self, configuration: configuration) }

    private struct Face: View {
        let style: GlowButtonStyle
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @State private var hover = false

        var body: some View {
            configuration.label
                .font(.system(size: style.compact ? 13 : 15, weight: .semibold))
                .foregroundStyle(style.glow.deep)
                .padding(.horizontal, style.compact ? 16 : 24)
                .frame(minHeight: style.compact ? 32 : 44)
                .modifier(GlassCapsule(interactive: enabled))
                .overlay {
                    Capsule().strokeBorder(LinearGradient(colors: style.glow.rim, startPoint: .leading, endPoint: .trailing), lineWidth: 1)
                        .opacity(hover && enabled ? 0.95 : 0.6).allowsHitTesting(false)
                }
                .contentShape(Capsule())
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .saturation(enabled ? 1 : 0.2)
                .opacity(enabled ? 1 : 0.55)
                .onHover { hover = $0 }
                .animation(.snappy(duration: 0.18), value: hover)
                .animation(.snappy(duration: 0.18), value: configuration.isPressed)
        }
    }
}

/// 系统的液态玻璃;macOS 26 / iOS 26 之前没有,退回一片平的小卡。
private struct GlassCapsule: ViewModifier {
    var interactive: Bool
    func body(content: Content) -> some View {
        if #available(macOS 26.0, iOS 26.0, *) {
            content.glassEffect(.regular.interactive(interactive), in: Capsule())
        } else {
            content.background { Capsule().fill(Flux.raised).shadow(color: .black.opacity(0.07), radius: 5, y: 2) }
        }
    }
}

/// 次级按钮:一片小卡片。
struct ChipButtonStyle: ButtonStyle {
    var active = false
    var glow: Glow = .ink
    var size: CGFloat = 34
    func makeBody(configuration: Configuration) -> some View { Face(style: self, configuration: configuration) }
    private struct Face: View {
        let style: ChipButtonStyle
        let configuration: Configuration
        @State private var hover = false
        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(style.active ? style.glow.deep : Flux.ink)
                .padding(.horizontal, 10)
                .frame(minWidth: style.size, minHeight: style.size)
                .background {
                    Capsule().fill(style.active ? AnyShapeStyle(style.glow.color.opacity(0.2)) : AnyShapeStyle(Flux.raised.opacity(hover ? 1 : 0.8)))
                        .shadow(color: .black.opacity(hover ? 0.12 : 0.06), radius: hover ? 7 : 3, y: 2)
                    Capsule().strokeBorder(style.active ? style.glow.color.opacity(0.7) : .white.opacity(0.5), lineWidth: 1)
                }
                .contentShape(Capsule())
                .scaleEffect(configuration.isPressed ? 0.95 : 1)
                .onHover { hover = $0 }
                .animation(.snappy(duration: 0.18), value: hover)
        }
    }
}

/// 面板里的一格:平的底色,选中时加深;提示块三格用各自的颜色。
struct TileButtonStyle: ButtonStyle {
    var active = false
    var glow: Glow = .ink
    func makeBody(configuration: Configuration) -> some View { Face(style: self, configuration: configuration) }
    private struct Face: View {
        let style: TileButtonStyle
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @State private var hover = false
        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(style.active ? style.glow.deep : Flux.ink)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background { shape.fill(style.active ? style.glow.color.opacity(0.22) : Flux.ink.opacity(hover && enabled ? 0.09 : 0.045)) }
                .contentShape(shape)
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .opacity(enabled ? 1 : 0.35)
                .onHover { hover = $0 }
                .animation(.snappy(duration: 0.18), value: hover)
        }
    }
}

/// 行按钮:悬停或选中时浮起一张小卡。
struct RowButtonStyle: ButtonStyle {
    var active = false
    var glow: Glow = .ink
    func makeBody(configuration: Configuration) -> some View { Face(style: self, configuration: configuration) }
    private struct Face: View {
        let style: RowButtonStyle
        let configuration: Configuration
        @State private var hover = false
        var body: some View {
            configuration.label
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .background {
                    if style.active {
                        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(style.glow.color.opacity(0.2))
                    } else if hover || configuration.isPressed {
                        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Flux.ink.opacity(0.05))
                    }
                }
                .onHover { hover = $0 }
        }
    }
}

/// 凹槽里的发光圆钮。字形始终可见,不只靠颜色区分。
struct Orb: View {
    var glow: Glow
    var symbol: String
    var label: String
    var size: CGFloat = 16
    var action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.5, weight: .heavy))
                .foregroundStyle(glow.deep)
                .frame(width: size, height: size)
                .background(Circle().fill(glow.color.opacity(hover ? 1 : 0.75)).shadow(color: glow.color.opacity(0.6), radius: hover ? 6 : 3, y: 2))
                .contentShape(Circle().inset(by: -4))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(.smooth(duration: 0.2), value: hover)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// 分段选择:平的底色上,选中项是一片浮起的小卡。
struct GrooveSwitch<T: Hashable>: View {
    @Binding var value: T
    var items: [(T, String, String)]
    var showsText = false
    @Namespace private var space
    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.0) { item in
                Button { withAnimation(.snappy(duration: 0.25)) { value = item.0 } } label: {
                    HStack(spacing: 5) {
                        Image(systemName: item.1)
                        if showsText { Text(item.2) }
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(value == item.0 ? Flux.ink : Flux.soft)
                    .padding(.horizontal, 11).frame(height: 28)
                    .background { if value == item.0 { Color.clear.fluxCard(14, fill: Flux.raised).matchedGeometryEffect(id: "on", in: space) } }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(item.2).accessibilityLabel(item.2)
                .accessibilityAddTraits(value == item.0 ? .isSelected : [])
            }
        }
        .padding(3).fluxTint(radius: 17)
    }
}

// MARK: - 小件

struct SectionLabel: View {
    var text: String
    init(_ t: String) { text = t }
    var body: some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(Flux.faint).accessibilityAddTraits(.isHeader)
    }
}

/// 没有内容时只安静地说一句,不放图标、不劝人做什么。
/// detail 只留给出错时说明原因。
struct EmptyHint: View {
    var text: String
    var detail: String?
    init(_ text: String, detail: String? = nil) { self.text = text; self.detail = detail }
    var body: some View {
        VStack(spacing: 6) {
            Text(text).font(.system(size: 14)).foregroundStyle(Flux.faint)
            if let detail { Text(detail).font(.system(size: 13)).foregroundStyle(Flux.soft).textSelection(.enabled) }
        }
        .multilineTextAlignment(.center).padding(24).frame(maxWidth: 420)
    }
}

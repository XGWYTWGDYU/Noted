import SwiftUI

#if os(macOS)
typealias PFont = NSFont
typealias PColor = NSColor
typealias PView = NSView
typealias PImage = NSImage
#else
typealias PFont = UIFont
typealias PColor = UIColor
typealias PView = UIView
typealias PImage = UIImage
#endif

/// 界面全部使用系统控件与系统颜色,这里只留下系统没有的几样。
enum Look {
    /// 备忘录的黄。只用在内容上:光标、链接、勾选的圆圈、选中的笔记和文件夹图标。按钮不用它。
    static let accent = adaptive(0xDFB136, 0xE9BE45)
    /// 按钮:浅色下是黑,深色下是白。选中的按钮用它填底,上面的字用 `onControl`。
    static let control = adaptive(0x000000, 0xFFFFFF)
    static let onControl = adaptive(0xFFFFFF, 0x000000)
    /// 可以点的文字比图标深一些,在白纸上才读得清。
    static let link = adaptive(0xC38F0A, 0xE9BE45)
    static let highlight = adaptive(0xFBE59A, 0x6B5517)
    static func adaptive(_ light: UInt32, _ dark: UInt32) -> PColor {
        #if os(macOS)
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(hex: dark) : NSColor(hex: light) }
        #else
        UIColor { UIColor(hex: $0.userInterfaceStyle == .dark ? dark : light) }
        #endif
    }
    #if os(macOS)
    static let text = NSColor.labelColor, secondary = NSColor.secondaryLabelColor, faint = NSColor.tertiaryLabelColor
    static let fill = adaptive(0xF1F1F1, 0x2E2E2E)
    /// 编辑区的纸。
    static let paper = adaptive(0xFFFFFF, 0x1E1E1E)
    #else
    static let text = UIColor.label, secondary = UIColor.secondaryLabel, faint = UIColor.tertiaryLabel
    static let fill = UIColor.secondarySystemFill
    static let paper = UIColor.systemBackground
    #endif
}

extension PColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
}
extension Color {
    init(hex: UInt32) { self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255) }
    init(_ c: PColor) {
        #if os(macOS)
        self.init(nsColor: c)
        #else
        self.init(uiColor: c)
        #endif
    }
}

extension Array { subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil } }

struct FlowLayout: Layout {
    var spacing: CGFloat
    private func place(_ w: CGFloat, _ subs: Subviews) -> ([CGPoint], CGSize) {
        var p: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for s in subs {
            let z = s.sizeThatFits(.unspecified)
            if x > 0, x + z.width > w { x = 0; y += row + spacing; row = 0 }
            p.append(CGPoint(x: x, y: y))
            x += z.width + spacing; row = max(row, z.height); widest = max(widest, x - spacing)
        }
        return (p, CGSize(width: widest, height: y + row))
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { place(proposal.width ?? .infinity, subviews).1 }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (s, p) in zip(subviews, place(b.width, subviews).0) { s.place(at: CGPoint(x: b.minX + p.x, y: b.minY + p.y), proposal: .unspecified) }
    }
}

extension View {
    /// 新系统上是液态玻璃,旧系统上是普通材质。
    @ViewBuilder func glassCapsule() -> some View {
        if #available(iOS 26, macOS 26, *) { glassEffect(.regular.interactive(), in: .capsule) } else { background(.regularMaterial, in: .capsule) }
    }
}

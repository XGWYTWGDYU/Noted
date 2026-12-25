// 生成应用图标(原创图形):swift scripts/make-icon.swift
// 两张竖着的白卡片,一道光从左边的上沿流到右边的下沿,合起来是字母 N。
import AppKit

enum Look { case light, dark, tinted }

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ h: UInt32, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: space, components: [CGFloat(h >> 16 & 255) / 255, CGFloat(h >> 8 & 255) / 255, CGFloat(h & 255) / 255, a])! }
func gradient(_ c: [(CGColor, CGFloat)]) -> CGGradient { CGGradient(colorsSpace: space, colors: c.map(\.0) as CFArray, locations: c.map(\.1))! }
func rounded(_ r: CGRect, _ k: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: k, cornerHeight: k, transform: nil) }

/// inset 为 true 时按 macOS 的习惯留出外边距与圆角;iOS 由系统裁切,必须铺满。
func icon(_ px: Int, _ look: Look, inset: Bool, to path: String) throws {
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                      bitmapInfo: inset ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)!
    let k = CGFloat(px) / 1024  // 阴影不随坐标变换缩放,要自己乘
    func shadow(_ y: CGFloat, _ blur: CGFloat, _ color: CGColor) { c.setShadow(offset: CGSize(width: 0, height: -y * k), blur: blur * k, color: color) }
    let small = px <= 32
    c.scaleBy(x: k, y: k)
    if inset {
        let p = rounded(CGRect(x: 100, y: 100, width: 824, height: 824), 186)
        c.saveGState(); shadow(12, 28, rgb(0, 0.28)); c.addPath(p); c.setFillColor(rgb(0xE8EBF0)); c.fillPath(); c.restoreGState()
        c.addPath(p); c.clip(); c.translateBy(x: 100, y: 100); c.scaleBy(x: 824 / 1024, y: 824 / 1024)
    }

    // 底
    let ground: [(CGColor, CGFloat)] = switch look {
    case .light: small ? [(rgb(0xDDE3EB), 0), (rgb(0xCFD7E2), 1)] : [(rgb(0xF1F3F6), 0), (rgb(0xD9DFE8), 1)]
    case .dark: [(rgb(0x2B2F37), 0), (rgb(0x14161B), 1)]
    case .tinted: [(rgb(0x1E1E1E), 0), (rgb(0x0C0C0C), 1)]
    }
    c.drawLinearGradient(gradient(ground), start: CGPoint(x: 0, y: 1024), end: .zero, options: [])

    // 两张卡片,右边略低
    let w: CGFloat = small ? 208 : 204, h: CGFloat = 660, r: CGFloat = small ? 56 : 66
    let left = CGRect(x: 216, y: small ? 188 : 200, width: w, height: h), right = CGRect(x: 808 - w, y: small ? 172 : 164, width: w, height: h)
    for card in [left, right] {
        c.saveGState()
        if !small { shadow(22, 52, look == .light ? rgb(0x3B4B66, 0.3) : rgb(0, 0.5)) }
        c.addPath(rounded(card, r)); c.setFillColor(look == .tinted ? rgb(0xC8C8C8) : rgb(0xFFFFFF)); c.fillPath(); c.restoreGState()
    }

    // 光:从左边的上沿流到右边的下沿。缝隙里是实色,进了卡片才渐渐化白,所以没有接缝
    let a = CGPoint(x: left.minX, y: left.maxY), b = CGPoint(x: right.maxX, y: right.minY), t: CGFloat = small ? 300 : 268
    let band = CGMutablePath()
    band.move(to: a); band.addLine(to: CGPoint(x: b.x, y: b.y + t)); band.addLine(to: b); band.addLine(to: CGPoint(x: a.x, y: a.y - t)); band.closeSubpath()
    let cards = CGMutablePath(); cards.addPath(rounded(left, r)); cards.addPath(rounded(right, r))
    let area = CGMutablePath(); area.addPath(cards); area.addRect(CGRect(x: left.midX, y: 0, width: right.midX - left.midX, height: 1024))
    let mono = look == .tinted
    let core = mono ? rgb(0xFFFFFF) : rgb(0x1FB0F7), pale: UInt32 = mono ? 0xFFFFFF : 0x5CCBFF
    // 沿光的方向渐变,起止点取在光带的中线上
    let from = CGPoint(x: a.x, y: a.y - t / 2), to = CGPoint(x: b.x, y: b.y + t / 2)
    let tail: CGFloat = small ? 0.45 : 0.14
    if !small {
        // 光落在纸上的一圈柔晕
        c.saveGState(); c.addPath(cards); c.clip()
        for card in [left, right] {
            let edge = card == left ? card.maxX : card.minX
            let y = from.y + (to.y - from.y) * (edge - from.x) / (to.x - from.x)
            c.drawRadialGradient(gradient([(rgb(pale, 0.42), 0), (rgb(pale, 0.16), 0.5), (rgb(pale, 0), 1)]), startCenter: CGPoint(x: edge, y: y), startRadius: 0, endCenter: CGPoint(x: edge, y: y), endRadius: 250, options: [])
        }
        c.restoreGState()
    }
    c.saveGState(); c.addPath(area); c.clip(); c.addPath(band); c.clip()
    c.drawLinearGradient(gradient([(rgb(pale, tail), 0.02), (rgb(pale, 0.68), 0.17), (core, 0.35), (core, 0.65), (rgb(pale, 0.68), 0.83), (rgb(pale, tail), 0.98)]),
                         start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    if !small, !mono {
        // 中心最亮,像光源在里面
        c.translateBy(x: 512, y: (from.y + to.y) / 2); c.rotate(by: atan2(to.y - from.y, to.x - from.x)); c.scaleBy(x: 1.9, y: 1)
        c.drawRadialGradient(gradient([(rgb(0x8FE0FF, 0.75), 0), (rgb(0x8FE0FF, 0), 1)]), startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 105, options: [])
    }
    c.restoreGState()
    try NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

let out = CommandLine.arguments.dropFirst().first.map { $0 + "/" } ?? "apps/Shared/Assets.xcassets/AppIcon.appiconset/"
var images: [[String: Any]] = []
for (look, name) in [(Look.light, "ios-1024"), (.dark, "ios-dark-1024"), (.tinted, "ios-tinted-1024")] {
    try icon(1024, look, inset: false, to: out + name + ".png")
    var e: [String: Any] = ["filename": name + ".png", "idiom": "universal", "platform": "ios", "size": "1024x1024"]
    if look != .light { e["appearances"] = [["appearance": "luminosity", "value": look == .dark ? "dark" : "tinted"]] }
    images.append(e)
}
for px in [16, 32, 64, 128, 256, 512, 1024] { try icon(px, .light, inset: true, to: out + "mac-\(px).png") }
for s in [16, 32, 128, 256, 512] { for k in [1, 2] { images.append(["filename": "mac-\(s * k).png", "idiom": "mac", "scale": "\(k)x", "size": "\(s)x\(s)"]) } }
let json: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: out + "Contents.json"))

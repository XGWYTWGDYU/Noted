import SwiftUI

/// 画廊:每篇笔记的缩略图。
struct Gallery: View {
    var groups: [DocGroup]
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.colorScheme) private var scheme
    #if os(macOS)
    private let least: CGFloat = 160
    #else
    @Environment(\.horizontalSizeClass) private var width
    private var least: CGFloat { width == .compact ? 100 : 170 }
    #endif
    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: least, maximum: 220), spacing: 18, alignment: .top)], alignment: .leading, spacing: 22) {
                ForEach(groups) { g in
                    Section {
                        ForEach(g.docs) { d in
                            Button { router.open(d.id) } label: { card(d) }.buttonStyle(.plain).draggable(d.id).contextMenu { DocMenu(ids: [d.id]) }
                        }
                    } header: { if !g.id.isEmpty { Text(g.id).font(.title3.bold()).frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader) } }
                }
            }.padding(20)
        }
        .background(Color(Look.paper))
    }
    private func card(_ d: DocSummary) -> some View {
        VStack(spacing: 5) {
            Color(Look.paper).aspectRatio(4 / 3, contentMode: .fit)
                .overlay { if let i = Thumbnail.image(d, app, dark: scheme == .dark) { Image(decorative: i, scale: 1).resizable().aspectRatio(contentMode: .fill) } }
                .clipShape(.rect(cornerRadius: 10)).overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.14)) }
            Text(d.title).font(.callout.weight(.semibold)).lineLimit(1).padding(.top, 3)
            Text(d.modified.short).font(.caption).foregroundStyle(.secondary)
        }.contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}

/// 用编辑区同一套排版画出笔记的第一屏。
@MainActor enum Thumbnail {
    private static let cache = NSCache<NSString, ImageCache.CGImageBox>()

    static func image(_ d: DocSummary, _ app: AppModel, dark: Bool) -> CGImage? {
        let key = "\(d.id) \(d.modified) \(dark) \(d.meta.title)" as NSString
        if let b = cache.object(forKey: key) { return b.image }
        guard let body = try? app.core.body(id: d.id), let img = render(d.meta.title, body, app, dark) else { return nil }
        cache.setObject(.init(img), forKey: key)
        return img
    }

    private static func render(_ title: String, _ body: String, _ app: AppModel, _ dark: Bool) -> CGImage? {
        #if os(macOS)
        let page = CGSize(width: 440, height: 330)
        #else
        let page = CGSize(width: 520, height: 390)
        #endif
        // 只看得见第一屏,长文截断后再排版。
        let text = title + "\n" + body.prefix(1600)
        let st = NSTextStorage(string: text), lm = NoteLayout(), margin: CGFloat = 24
        let c = NSTextContainer(size: CGSize(width: page.width - margin * 2, height: 5000))
        c.lineFragmentPadding = 0
        lm.addTextContainer(c)
        st.addLayoutManager(lm)
        let o = Outline(text)
        let height: (Int) -> CGFloat = { WidgetView.estimate(o.pieces[$0].block, app, width: c.size.width) }

        func draw(_ cg: CGContext) {
            cg.setFillColor(Look.paper.cgColor)
            cg.fill(CGRect(origin: .zero, size: page))
            Typeset.apply(st, o, from: 0, to: st.length, Typeset.Context(selection: nil, height: height))
            let g = lm.glyphRange(for: c), at = CGPoint(x: margin, y: 18)
            lm.drawBackground(forGlyphRange: g, at: at)
            lm.drawGlyphs(forGlyphRange: g, at: at)
            for (i, p) in o.pieces.enumerated() where p.isWidget && p.block.kind != .divider && p.block.kind != .pageBreak {
                let r = lm.row(p.range.location).0
                guard r.minY < page.height else { break }
                let box = CGRect(x: at.x, y: at.y + r.minY + 4, width: c.size.width, height: max(8, height(i) - 8))
                if p.block.kind == .image, let u = app.assetURL(p.block.target), u.pathExtension != "svg", let img = ImageCache.shared.image(u, max: 600) {
                    // 图片的坐标系朝上,画的时候翻过来。
                    let w = min(box.width, box.height * CGFloat(img.width) / CGFloat(max(1, img.height)))
                    cg.saveGState()
                    cg.translateBy(x: box.minX, y: box.maxY); cg.scaleBy(x: 1, y: -1)
                    cg.draw(img, in: CGRect(x: 0, y: 0, width: w, height: box.height))
                    cg.restoreGState()
                } else {
                    cg.setFillColor(Look.fill.cgColor)
                    cg.addPath(CGPath(roundedRect: box, cornerWidth: 6, cornerHeight: 6, transform: nil)); cg.fillPath()
                }
            }
        }

        #if os(macOS)
        guard let cg = CGContext(data: nil, width: Int(page.width * 2), height: Int(page.height * 2), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        cg.scaleBy(x: 2, y: -2)
        cg.translateBy(x: 0, y: -page.height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance { draw(cg) }
        NSGraphicsContext.restoreGraphicsState()
        return cg.makeImage()
        #else
        let f = UIGraphicsImageRendererFormat()
        f.scale = 2
        var out: CGImage?
        UITraitCollection(userInterfaceStyle: dark ? .dark : .light).performAsCurrent {
            out = UIGraphicsImageRenderer(size: page, format: f).image { draw($0.cgContext) }.cgImage
        }
        return out
        #endif
    }
}

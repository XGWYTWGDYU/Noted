import SwiftUI

extension NSAttributedString.Key {
    static let notedTarget = NSAttributedString.Key("notedTarget")
    static let notedDeco = NSAttributedString.Key("notedDeco")
}

/// 由排版器画在文字之外的东西:项目符号、圆圈、引用竖线、代码底色。
final class Deco: NSObject {
    enum Kind { case bullet, dash, check(Bool), quote, code, divider, pageBreak, fold(Bool) }
    let kind: Kind
    let indent: CGFloat
    init(_ k: Kind, indent: CGFloat = 0) { kind = k; self.indent = indent }
}

/// 把 Markdown 源码排成备忘录的样子。只改外观,一个字符都不动。
@MainActor enum Typeset {
    enum Role { case title, heading, subheading, body, mono, small }

    /// 用户在「显示」菜单里放大缩小的倍率。
    static var zoom: CGFloat { let z = UserDefaults.standard.double(forKey: "zoom"); return z == 0 ? 1 : z }

    #if os(macOS)
    private static func points(_ r: Role) -> CGFloat { switch r { case .title: 20; case .heading: 16; case .subheading, .body: 13; case .mono: 12; case .small: 11 } }
    static let gap: CGFloat = 6, step: CGFloat = 23, ring: CGFloat = 16
    #else
    private static func points(_ r: Role) -> CGFloat {
        let base: CGFloat = switch r { case .title: 28; case .heading: 22; case .subheading, .body: 17; case .mono: 15; case .small: 13 }
        return UIFontMetrics(forTextStyle: .body).scaledValue(for: base)
    }
    static let gap: CGFloat = 8, step: CGFloat = 29, ring: CGFloat = 21
    #endif

    static func font(_ r: Role, bold: Bool = false, italic: Bool = false, mono: Bool = false) -> PFont {
        let size = points(r) * zoom
        let weight: PFont.Weight = r == .title || r == .heading || r == .subheading || bold ? .bold : .regular
        var f = mono || r == .mono ? PFont.monospacedSystemFont(ofSize: mono ? size * 0.92 : size, weight: weight) : PFont.systemFont(ofSize: size, weight: weight)
        if italic {
            #if os(macOS)
            f = NSFont(descriptor: f.fontDescriptor.withSymbolicTraits(f.fontDescriptor.symbolicTraits.union(.italic)), size: 0) ?? f
            #else
            if let d = f.fontDescriptor.withSymbolicTraits(f.fontDescriptor.symbolicTraits.union(.traitItalic)) { f = UIFont(descriptor: d, size: 0) }
            #endif
        }
        return f
    }

    static func attributes(_ r: Role, first: CGFloat = 0, head: CGFloat = 0, tail: CGFloat = 0, color: PColor = Look.text) -> [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 1.5
        p.firstLineHeadIndent = first
        p.headIndent = head
        p.tailIndent = -tail
        return [.font: font(r), .foregroundColor: color, .paragraphStyle: p]
    }

    private static let tiny = PFont.systemFont(ofSize: 0.1)
    /// 占住指定高度、自身看不见的一行。
    private static func spacer(_ h: CGFloat) -> [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = h; p.maximumLineHeight = h
        return [.font: tiny, .foregroundColor: PColor.clear, .paragraphStyle: p]
    }

    /// 收起一段语法。最后一个字符保留正常字号、宽度抵消为零,这样空行的行高和光标都是对的。
    private static func hide(_ st: NSTextStorage, _ r: NSRange, keepLast: Bool = false) {
        guard r.length > 0, r.upperBound <= st.length else { return }
        var head = r
        if keepLast {
            head.length -= 1
            let last = NSRange(location: r.upperBound - 1, length: 1)
            let f = st.attribute(.font, at: last.location, effectiveRange: nil) as? PFont ?? font(.body)
            let w = ((st.string as NSString).substring(with: last) as NSString).size(withAttributes: [.font: f]).width
            st.addAttributes([.kern: -w, .foregroundColor: PColor.clear], range: last)
        }
        if head.length > 0 { st.addAttributes([.font: tiny, .foregroundColor: PColor.clear, .backgroundColor: PColor.clear], range: head) }
    }

    struct Context {
        /// 光标附近的行内记号要显示出来;nil 表示没有在编辑。
        var selection: NSRange?
        var folded: [NSRange] = []
        var foldedHeads: Set<Int> = []
        var height: (Int) -> CGFloat = { _ in 0 }
    }

    /// 重排 `from` 到 `to` 之间的各行,两端都要落在行首。
    static func apply(_ st: NSTextStorage, _ o: Outline, from: Int, to: Int, _ c: Context) {
        st.beginEditing()
        defer { st.endEditing() }
        var at = from
        while at < min(to, st.length) {
            let l = o.line(at), full = NSRange(location: l.location, length: min(l.length + 1, st.length - l.location))
            if let f = c.folded.first(where: { NSLocationInRange(at, $0) }) {
                let r = NSRange(location: at, length: min(f.upperBound, st.length) - at)
                st.setAttributes(spacer(0.01), range: r)
                at = r.upperBound
            } else if l.location == 0 {
                st.setAttributes(attributes(.title), range: full)
                at = full.upperBound
            } else if let i = o.index(at: at) {
                let p = o.pieces[i], r = NSRange(location: p.range.location, length: min(p.range.length + 1, st.length - p.range.location))
                piece(st, o, i, r, c)
                at = r.upperBound
            } else {
                st.setAttributes(o.isSeparator(l) ? spacer(gap) : attributes(.body), range: full)
                at = full.upperBound
            }
        }
    }

    /// 光标处新输入的文字该用的外观。
    static func typing(_ o: Outline, at loc: Int) -> [NSAttributedString.Key: Any] {
        guard loc > o.titleEnd else { return attributes(.title) }
        guard let p = o.piece(at: loc) else { return attributes(.body) }
        switch p.block.kind {
        case .heading: return attributes(role(p))
        case .code: return attributes(.mono, first: 10, head: 10, tail: 10)
        case .bullet, .ordered, .toggle, .check: let x = step * CGFloat(p.level + 1); return attributes(.body, first: x, head: x)
        case .quote, .callout: return attributes(.body, first: 12, head: 12)
        default: return attributes(.body)
        }
    }

    private static func role(_ p: Piece) -> Role { p.block.level == 1 ? .title : p.block.level == 2 ? .heading : .subheading }

    private static func piece(_ st: NSTextStorage, _ o: Outline, _ i: Int, _ r: NSRange, _ c: Context) {
        let p = o.pieces[i], b = p.block
        if p.isWidget {
            st.setAttributes(spacer(0.01), range: r)
            let l = o.line(r.location)
            let first = NSRange(location: r.location, length: min(l.length + 1, r.length))
            let plain = b.kind == .divider || b.kind == .pageBreak
            st.setAttributes(spacer(plain ? 22 : c.height(i)), range: first)
            if plain { st.addAttribute(.notedDeco, value: Deco(b.kind == .divider ? .divider : .pageBreak), range: NSRange(location: r.location, length: 1)) }
            return
        }
        var lines: [NSRange] = [], at = p.range.location
        while at <= p.range.upperBound { let l = o.line(at); lines.append(l); at = l.upperBound + 1 }
        switch b.kind {
        case .code:
            st.setAttributes(attributes(.mono, first: 10, head: 10, tail: 10), range: r)
            for l in lines where o.isFence(l) { st.setAttributes(spacer(6), range: NSRange(location: l.location, length: min(l.length + 1, st.length - l.location))) }
            st.addAttribute(.notedDeco, value: Deco(.code), range: p.range)
            return
        case .html:
            var a = attributes(.small, color: Look.faint)
            a[.font] = font(.small, mono: true)
            st.setAttributes(a, range: r)
            return
        case .heading:
            st.setAttributes(attributes(role(p)), range: r)
            inline(st, o, p, role(p), c)
            hide(st, NSRange(location: r.location, length: Int(b.prefix)))
            // 和备忘录一样,折叠箭头只在光标来到这个标题、或它已经折叠时出现。
            let closed = c.foldedHeads.contains(r.location), here = c.selection.map { $0.location <= p.range.upperBound && $0.upperBound >= p.range.location } ?? false
            if closed || here && o.section(i) != nil { st.addAttribute(.notedDeco, value: Deco(.fold(closed)), range: NSRange(location: r.location, length: 1)) }
        case .bullet, .ordered, .toggle, .check:
            guard let x = Prefix(o.string(lines[0])) else { return st.setAttributes(attributes(.body), range: r) }
            let indent = step * CGFloat(p.level + 1)
            let done = b.kind == .check && b.checked
            var first = indent
            let mark = NSRange(location: r.location + x.lead, length: x.length - x.lead)
            if x.kind == .number { first = max(0, indent - (o.string(mark) as NSString).size(withAttributes: [.font: font(.body)]).width) }
            st.setAttributes(attributes(.body, first: first, head: indent, color: done ? Look.secondary : Look.text), range: r)
            inline(st, o, p, .body, c)
            if lines.count > 1 {
                let rest = NSRange(location: lines[1].location, length: r.upperBound - lines[1].location)
                st.addAttribute(.paragraphStyle, value: attributes(.body, first: indent, head: indent)[.paragraphStyle]!, range: rest)
                for l in lines.dropFirst() { hide(st, NSRange(location: l.location, length: o.continuation(l))) }
            }
            if x.kind == .number { hide(st, NSRange(location: r.location, length: x.lead)) } else {
                hide(st, NSRange(location: r.location, length: x.length), keepLast: true)
                let k: Deco.Kind = x.kind == .check ? .check(x.checked) : x.kind == .dash ? .dash : .bullet
                st.addAttribute(.notedDeco, value: Deco(k, indent: indent), range: NSRange(location: r.location, length: 1))
            }
        case .quote, .callout:
            st.setAttributes(attributes(.body, first: 12, head: 12), range: r)
            inline(st, o, p, .body, c)
            for (n, l) in lines.enumerated() {
                let x = o.prefix(l)?.length ?? 0
                hide(st, NSRange(location: l.location, length: x), keepLast: true)
                if n == 0, b.kind == .callout {
                    let s = o.string(l) as NSString, a = s.range(of: "[!"), z = s.range(of: "]")
                    st.addAttributes([.font: font(.small, bold: true), .foregroundColor: Look.secondary], range: NSRange(location: l.location + a.upperBound, length: max(0, z.location - a.upperBound)))
                    hide(st, NSRange(location: l.location + a.location, length: 2))
                    hide(st, NSRange(location: l.location + z.location, length: 1))
                }
            }
            st.addAttribute(.notedDeco, value: Deco(.quote), range: p.range)
        default:
            st.setAttributes(attributes(.body), range: r)
            inline(st, o, p, .body, c)
        }
    }

    private static func inline(_ st: NSTextStorage, _ o: Outline, _ p: Piece, _ role: Role, _ c: Context) {
        let base = p.range.location, spans = inlineSpans(text: p.block.text)
        func range(_ x: Span) -> NSRange { NSRange(location: base + Int(x.start), length: Int(x.end - x.start)) }
        var bold = IndexSet(), italic = IndexSet()
        for x in spans where x.style == .bold || x.style == .italic {
            let r = range(x)
            if x.style == .bold { bold.insert(integersIn: r.location..<r.upperBound) } else { italic.insert(integersIn: r.location..<r.upperBound) }
        }
        for r in bold.union(italic).rangeView {
            var i = r.lowerBound
            while i < r.upperBound {
                var j = i + 1
                while j < r.upperBound, bold.contains(j) == bold.contains(i), italic.contains(j) == italic.contains(i) { j += 1 }
                st.addAttribute(.font, value: font(role, bold: bold.contains(i), italic: italic.contains(i)), range: NSRange(location: i, length: j - i))
                i = j
            }
        }
        let markers = spans.filter { $0.style == .marker }
        var shown = Set<UInt32>()
        for x in spans {
            let r = range(x)
            guard r.upperBound <= st.length else { continue }
            switch x.style {
            case .strike: st.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: r)
            case .highlight: st.addAttribute(.backgroundColor, value: Look.highlight, range: r)
            case .code: st.addAttributes([.font: font(role, mono: true), .backgroundColor: Look.fill], range: r)
            case .math: st.addAttribute(.font, value: font(role, italic: true, mono: true), range: r)
            case .link, .wikiLink, .image:
                st.addAttributes([.foregroundColor: Look.link, .underlineStyle: NSUnderlineStyle.single.rawValue, .notedTarget: (x.style == .wikiLink ? "[[" : "") + (x.target ?? "")], range: r)
            case .tag: st.addAttributes([.foregroundColor: Look.link, .notedTarget: "#" + (x.target ?? "")], range: r)
            case .bold, .italic, .marker: break
            }
            // 光标碰到这一段时,把紧挨着它的记号显示出来。
            if let s = c.selection {
                let near = markers.filter { x.style == .marker ? $0.start == x.start : $0.end == x.start || $0.start == x.end }
                let a = min(r.location, near.first.map { base + Int($0.start) } ?? r.location), z = max(r.upperBound, near.last.map { base + Int($0.end) } ?? r.upperBound)
                if s.location <= z, s.upperBound >= a { shown.formUnion(near.map(\.start)) }
            }
        }
        for m in markers {
            if shown.contains(m.start) { st.addAttributes([.foregroundColor: Look.faint, .underlineStyle: 0, .strikethroughStyle: 0], range: range(m)) } else { hide(st, range(m)) }
        }
    }
}

/// 在系统排版之外,补画列表记号、引用线和代码底色。
final class NoteLayout: NSLayoutManager {
    override func drawBackground(forGlyphRange g: NSRange, at origin: CGPoint) {
        MainActor.assumeIsolated { decorate(g, origin) }
        super.drawBackground(forGlyphRange: g, at: origin)
    }

    /// 一个字符所在那一行的矩形与基线,容器坐标。
    func row(_ char: Int) -> (CGRect, CGFloat) {
        let g = glyphIndexForCharacter(at: char)
        let r = lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
        return (r, r.minY + location(forGlyphAt: g).y)
    }

    @MainActor private func decorate(_ glyphs: NSRange, _ origin: CGPoint) {
        guard let st = textStorage, st.length > 0 else { return }
        #if os(macOS)
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        #else
        guard let cg = UIGraphicsGetCurrentContext() else { return }
        #endif
        let chars = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil), whole = NSRange(location: 0, length: st.length)
        st.enumerateAttribute(.notedDeco, in: chars) { v, r, _ in
            guard let d = v as? Deco else { return }
            var all = NSRange()
            st.attribute(.notedDeco, at: r.location, longestEffectiveRange: &all, in: whole)
            let (top, base) = row(all.location)
            let font = Typeset.font(.body), mid = origin.y + base - font.capHeight / 2, x = origin.x + d.indent
            cg.saveGState()
            defer { cg.restoreGState() }
            switch d.kind {
            case .bullet:
                let s = font.pointSize * 0.38
                cg.setFillColor(Look.text.cgColor)
                cg.fillEllipse(in: CGRect(x: x - font.pointSize * 0.82 - s / 2, y: mid - s / 2, width: s, height: s))
            case .dash:
                cg.setFillColor(Look.text.cgColor)
                cg.fill(CGRect(x: x - font.pointSize * 1.05, y: mid - 0.6, width: font.pointSize * 0.5, height: 1.2))
            case .check(let on):
                let s = Typeset.ring, box = CGRect(x: x - s - 6, y: mid - s / 2, width: s, height: s).insetBy(dx: 0.75, dy: 0.75)
                if on {
                    cg.setFillColor(Look.accent.cgColor); cg.fillEllipse(in: box)
                    cg.setStrokeColor(PColor.white.cgColor); cg.setLineWidth(s * 0.1); cg.setLineCap(.round); cg.setLineJoin(.round)
                    cg.addLines(between: [CGPoint(x: box.minX + s * 0.25, y: box.midY + s * 0.02), CGPoint(x: box.minX + s * 0.41, y: box.midY + s * 0.18), CGPoint(x: box.minX + s * 0.68, y: box.midY - s * 0.17)])
                    cg.strokePath()
                } else {
                    cg.setStrokeColor(Look.faint.cgColor); cg.setLineWidth(1.25); cg.strokeEllipse(in: box)
                }
            case .quote:
                let bottom = row(all.upperBound - 1).0.maxY
                cg.setFillColor(Look.faint.cgColor)
                cg.addPath(CGPath(roundedRect: CGRect(x: origin.x, y: origin.y + top.minY, width: 3, height: bottom - top.minY), cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
                cg.fillPath()
            case .code:
                let bottom = row(all.upperBound - 1).0.maxY
                cg.setFillColor(Look.fill.cgColor)
                cg.addPath(CGPath(roundedRect: CGRect(x: origin.x, y: origin.y + top.minY, width: top.width, height: max(12, bottom - top.minY)), cornerWidth: 5, cornerHeight: 5, transform: nil))
                cg.fillPath()
            case .divider, .pageBreak:
                cg.setStrokeColor(Look.faint.cgColor); cg.setLineWidth(1)
                if case .pageBreak = d.kind { cg.setLineDash(phase: 0, lengths: [4, 4]) }
                let y = origin.y + top.midY.rounded() + 0.5
                cg.move(to: CGPoint(x: origin.x, y: y)); cg.addLine(to: CGPoint(x: origin.x + top.width, y: y)); cg.strokePath()
            case .fold(let closed):
                #if os(macOS)
                let s: CGFloat = 3.5
                #else
                let s: CGFloat = 4
                #endif
                let line = (st.attribute(.font, at: min(all.location + 8, st.length - 1), effectiveRange: nil) as? PFont)?.capHeight ?? font.capHeight
                let p = CGPoint(x: origin.x - 11, y: origin.y + base - line / 2)
                cg.setStrokeColor((closed ? Look.accent : Look.faint).cgColor); cg.setLineWidth(1.5); cg.setLineCap(.round); cg.setLineJoin(.round)
                cg.addLines(between: closed ? [CGPoint(x: p.x - s / 2, y: p.y - s), CGPoint(x: p.x + s / 2, y: p.y), CGPoint(x: p.x - s / 2, y: p.y + s)]
                    : [CGPoint(x: p.x - s, y: p.y - s / 2), CGPoint(x: p.x, y: p.y + s / 2), CGPoint(x: p.x + s, y: p.y - s / 2)])
                cg.strokePath()
            }
        }
    }
}

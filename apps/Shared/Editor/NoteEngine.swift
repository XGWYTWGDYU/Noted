import SwiftUI

/// 正文里一个控件(图片、表格、公式……)的状态。源码变了也沿用同一个视图,正在输入的单元格不会丢掉焦点。
@MainActor @Observable
final class WidgetBox: Identifiable {
    let id = UUID()
    var block: Block
    var height: CGFloat
    var selected = false
    init(_ b: Block, height: CGFloat) { block = b; self.height = height }
}

/// 编辑区的共用部分:维护结构、增量重排、摆放控件。Mac 与 iOS 的文字视图只负责输入。
@MainActor final class NoteEngine {
    struct Slot { let box: WidgetBox; let host: PView; var piece: Int }
    private struct Key: Equatable { var text: String; var gap: String; var level: Int; var near: NSRange?; var hidden: Bool; var closed: Bool; var height: CGFloat }

    unowned let editor: EditorModel
    unowned let view: NoteView
    private(set) var outline = Outline("")
    private(set) var forbidden: [NSRange] = []
    private(set) var slots: [Slot] = []
    /// 已折叠标题的位置,随编辑平移。
    private var folds: [Int] = []
    private var keys: [Key] = []
    private var titleLength = -1

    init(_ e: EditorModel, _ v: NoteView) { editor = e; view = v }

    private var folded: [NSRange] { folds.compactMap { f in outline.index(at: f).flatMap { outline.section($0) } } }

    /// 文字即将改变:折叠位置跟着平移。
    func willChange(_ r: NSRange, by d: Int) { folds = folds.compactMap { $0 >= r.upperBound ? $0 + d : $0 < r.location ? $0 : nil } }

    func toggleFold(_ loc: Int) {
        if folds.contains(loc) { folds.removeAll { $0 == loc } } else { folds.append(loc) }
        refresh()
        view.settleCaret()
    }

    // MARK: 重排

    func refresh(force: Bool = false) {
        guard let st = view.storage else { return }
        outline = Outline(st.string)
        folds = folds.filter { f in outline.pieces.contains { $0.range.location == f && $0.block.kind == .heading } }
        syncSlots()
        let sections = folded, sel = view.isEditingText ? view.selection : nil
        forbidden = outline.forbidden(folded: sections)
        let byPiece = Dictionary(uniqueKeysWithValues: slots.map { ($0.piece, $0.box.height) })
        var last = outline.titleEnd + 1
        let new = outline.pieces.enumerated().map { i, p in
            defer { last = p.range.upperBound }
            var near: NSRange?
            if let sel, sel.location <= p.range.upperBound, sel.upperBound >= p.range.location {
                let a = max(sel.location, p.range.location), b = min(sel.upperBound, p.range.upperBound)
                near = NSRange(location: a - p.range.location, length: b - a)
            }
            return Key(text: p.block.text, gap: p.range.location > last ? outline.string(NSRange(location: last, length: p.range.location - last)) : "", level: p.level, near: near,
                       hidden: sections.contains { NSLocationInRange(p.range.location, $0) }, closed: folds.contains(p.range.location), height: byPiece[i] ?? 0)
        }
        let c = Typeset.Context(selection: sel, folded: sections, foldedHeads: Set(folds), height: { byPiece[$0] ?? 0 })
        var a = 0, z = 0
        if !force {
            while a < min(new.count, keys.count), new[a] == keys[a] { a += 1 }
            while z < min(new.count, keys.count) - a, new[new.count - 1 - z] == keys[keys.count - 1 - z] { z += 1 }
        }
        let title = outline.titleEnd
        if force || title != titleLength { Typeset.apply(st, outline, from: 0, to: min(title + 1, st.length), c) }
        let from = a == 0 ? min(title + 1, st.length) : min(outline.pieces[a - 1].range.upperBound + 1, st.length)
        let to = z == 0 ? st.length : outline.pieces[new.count - z].range.location
        if from < to { Typeset.apply(st, outline, from: from, to: to, c) }
        if z > 0, let end = outline.pieces.last?.range.upperBound, end + 1 < st.length { Typeset.apply(st, outline, from: end + 1, to: st.length, c) }
        keys = new
        titleLength = title
        view.setTyping(Typeset.typing(outline, at: view.selection.location))
        view.redraw()
    }

    // MARK: 光标

    /// 把落在隐藏记号里的光标挪到最近的可停处。
    func settle(_ p: Int, from old: Int) -> Int {
        let n = outline.text.length, p = min(p, n)
        func hit(_ x: Int) -> NSRange? { forbidden.first { NSLocationInRange(x, $0) } }
        guard hit(p) != nil else { return p }
        // 从正文里往回跳进行首记号,停在正文开头;本来就在开头时才去上一行。
        let start = outline.contentStart(outline.line(p))
        if p < old, start > p, old > start, hit(start) == nil { return start }
        func walk(_ ahead: Bool) -> Int? {
            var q = p
            while let r = hit(q) {
                q = ahead ? r.upperBound : r.location - 1
                if q < 0 || q > n { return nil }
            }
            return q
        }
        return (p >= old ? walk(true) ?? walk(false) : walk(false) ?? walk(true)) ?? min(old, n)
    }
    func allows(_ p: Int) -> Bool { !forbidden.contains { NSLocationInRange(p, $0) } }

    // MARK: 点按

    enum Hit { case check(Int), fold(Int), link(String), widget(Int) }

    /// `p` 是文字容器里的坐标。
    func hit(_ p: CGPoint) -> Hit? {
        guard let st = view.storage, let lm = view.notes, st.length > 0 else { return nil }
        let g = lm.glyphIndex(for: p, in: view.container)
        let row = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
        guard p.y >= row.minY, p.y <= row.maxY else { return nil }
        let char = lm.characterIndexForGlyph(at: g), l = outline.line(char)
        if let i = outline.index(at: char), outline.pieces[i].isWidget { return .widget(i) }
        if let x = outline.prefix(l), let i = outline.index(at: char) {
            let indent = Typeset.step * CGFloat(outline.pieces[i].level + 1)
            if x.kind == .check, p.x < indent, p.x > indent - Typeset.ring - 14 { return .check(l.location) }
            if x.kind == .heading, p.x < 0, outline.section(i) != nil { return .fold(l.location) }
        }
        if lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: view.container).insetBy(dx: -2, dy: -2).contains(p), let t = st.attribute(.notedTarget, at: char, effectiveRange: nil) as? String { return .link(t) }
        return nil
    }

    // MARK: 控件

    private func syncSlots() {
        let want = outline.pieces.indices.filter { let p = outline.pieces[$0]; return p.isWidget && p.block.kind != .divider && p.block.kind != .pageBreak }
        var free = slots, picked: [Int: Slot] = [:]
        // 先按源码认,再按种类和顺序认:改动过的那个仍然是它自己。
        for i in want { if let n = free.firstIndex(where: { $0.box.block.text == outline.pieces[i].block.text }) { picked[i] = free.remove(at: n) } }
        for i in want where picked[i] == nil { if let n = free.firstIndex(where: { $0.box.block.kind == outline.pieces[i].block.kind }) { picked[i] = free.remove(at: n) } }
        for s in free { s.host.removeFromSuperview() }
        slots = want.map { i in
            let b = outline.pieces[i].block
            if var s = picked[i] {
                if s.box.block != b { s.box.block = b }
                s.piece = i
                return s
            }
            let box = WidgetBox(b, height: WidgetView.estimate(b, editor.app, width: view.contentWidth))
            let host = view.host(WidgetView(box: box, editor: editor) { [weak self, weak box] h in
                guard let self, let box, abs(box.height - h) > 0.5, h > 0 else { return }
                box.height = h
                // 正在排版时不能再改文字属性,放到下一轮。
                DispatchQueue.main.async { [weak self] in self?.refresh() }
            })
            return Slot(box: box, host: host, piece: i)
        }
    }

    /// 控件盖在为它留出的那一行上。
    func placeSlots() {
        guard let lm = view.notes, let st = view.storage else { return }
        let sections = folded, o = view.containerOrigin
        for s in slots {
            guard let p = outline.pieces[safe: s.piece], p.range.upperBound <= st.length else { continue }
            let hidden = sections.contains { NSLocationInRange(p.range.location, $0) }
            if s.host.isHidden != hidden { s.host.isHidden = hidden }
            guard !hidden else { continue }
            let r = lm.row(p.range.location).0
            let f = CGRect(x: o.x, y: o.y + r.minY, width: view.contentWidth, height: r.height)
            if s.host.frame != f { s.host.frame = f }
        }
    }

    func markSelection() {
        let sel = view.selection
        for s in slots {
            guard let r = outline.pieces[safe: s.piece]?.range else { continue }
            let on = sel.length > 0 && sel.location <= r.location && sel.upperBound >= r.upperBound
            if s.box.selected != on { s.box.selected = on }
        }
    }

    func range(of box: WidgetBox) -> NSRange? { slots.first { $0.box === box }.flatMap { outline.pieces[safe: $0.piece]?.range } }
}

extension NoteView {
    /// 把一次编辑写进文字视图:只替换真正变了的那一段,可以撤销。
    func apply(_ s: TextState?) {
        guard let s else { return }
        let old = plain as NSString, new = s.text as NSString
        var a = 0, z = 0
        let n = min(old.length, new.length)
        while a < n, old.character(at: a) == new.character(at: a) { a += 1 }
        while z < n - a, old.character(at: old.length - 1 - z) == new.character(at: new.length - 1 - z) { z += 1 }
        // 不从一个表情中间切开。
        if a > 0, UTF16.isLeadSurrogate(new.character(at: a - 1)) || UTF16.isLeadSurrogate(old.character(at: a - 1)) { a -= 1 }
        if z > 0, UTF16.isTrailSurrogate(new.character(at: new.length - z)) || UTF16.isTrailSurrogate(old.character(at: old.length - z)) { z -= 1 }
        let r = NSRange(location: a, length: old.length - a - z)
        if r.length > 0 || new.length != old.length { substitute(r, new.substring(with: NSRange(location: a, length: new.length - a - z))) }
        select(NSRange(location: min(s.sel.location, new.length), length: min(s.sel.length, new.length - min(s.sel.location, new.length))))
    }
    var state: TextState { TextState(plain, selection) }
}

import Foundation

/// 备忘录里的段落样式,各自对应一种 Markdown 写法。
enum Style: CaseIterable, Hashable {
    case title, heading, subheading, body, mono, bullet, dash, number, check, quote
    var name: String {
        switch self {
        case .title: "标题"
        case .heading: "小标题"
        case .subheading: "副标题"
        case .body: "正文"
        case .mono: "等宽样式"
        case .bullet: "项目符号列表"
        case .dash: "短划线列表"
        case .number: "编号列表"
        case .check: "核对清单"
        case .quote: "块引用"
        }
    }
    var marker: String {
        switch self {
        case .title: "# "
        case .heading: "## "
        case .subheading: "### "
        case .bullet: "- "
        case .dash: "+ "
        case .number: "1. "
        case .check: "- [ ] "
        case .quote: "> "
        case .body, .mono: ""
        }
    }
    var isList: Bool { [.bullet, .dash, .number, .check].contains(self) }
}

enum Inline: CaseIterable, Hashable {
    case bold, italic, strike, highlight, code
    var mark: String { switch self { case .bold: "**"; case .italic: "*"; case .strike: "~~"; case .highlight: "=="; case .code: "`" } }
    var span: SpanStyle { switch self { case .bold: .bold; case .italic: .italic; case .strike: .strike; case .highlight: .highlight; case .code: .code } }
    var name: String { switch self { case .bold: "粗体"; case .italic: "斜体"; case .strike: "删除线"; case .highlight: "高亮"; case .code: "行内代码" } }
}

/// 整篇文字加选区。所有编辑规则都是它到它的纯函数,与界面无关。
struct TextState: Equatable {
    var text: String
    var sel: NSRange
    init(_ text: String, _ sel: NSRange) { self.text = text; self.sel = sel }
    init(_ text: String, at p: Int) { self.init(text, NSRange(location: p, length: 0)) }

    var outline: Outline { Outline(text) }

    mutating func replace(_ r: NSRange, _ s: String, caret: Int? = nil) {
        text = (text as NSString).replacingCharacters(in: r, with: s)
        if let caret { sel = NSRange(location: caret, length: 0) } else {
            // 选区随前面的增减平移。
            let d = s.utf16.count - r.length
            func shift(_ p: Int) -> Int { p >= r.upperBound ? p + d : min(p, r.location + s.utf16.count) }
            let a = shift(sel.location), b = shift(sel.upperBound)
            sel = NSRange(location: a, length: max(0, b - a))
        }
    }

    // MARK: 回车

    /// 返回 nil 表示照常插入一个换行。
    func enter() -> TextState? {
        var s = self
        if sel.length > 0 { s.replace(sel, "", caret: sel.location) }
        let o = s.outline, p = s.sel.location, l = o.line(p), piece = o.piece(at: p)
        if p <= o.titleEnd { s.replace(s.sel, "\n", caret: p + 1); return s }
        if let piece, piece.block.kind == .code {
            // 最后一行空着再回车,就离开代码。
            let next = o.line(l.upperBound + 1)
            if o.blank(l), o.isFence(next), l.location > o.line(piece.range.location).upperBound + 1 {
                s.replace(NSRange(location: l.location - 1, length: l.length + 1), "", caret: 0)
                let end = piece.range.upperBound - l.length - 1
                return s.newParagraph(after: end)
            }
            s.replace(s.sel, "\n", caret: p + 1)
            return s
        }
        if o.blank(l) { s.replace(s.sel, "\n", caret: p + 1); return s }
        if let x = o.prefix(l), x.kind != .heading {
            if l.upperBound <= l.location + x.length { return s.demote() }
            let at = max(p, l.location + x.length)
            let lead = String(repeating: " ", count: x.lead)
            let head: String
            switch x.kind {
            case .quote: head = "> "
            case .check: head = lead + "- [ ] "
            case .number: head = lead + "\((Int(o.string(l).drop { $0 == " " }.prefix(while: \.isNumber)) ?? 0) + 1). "
            case .dash: head = lead + "+ "
            default: head = lead + "- "
            }
            s.replace(NSRange(location: at, length: 0), "\n" + head, caret: at + 1 + head.utf16.count)
            return s.renumbered()
        }
        // 列表项的后续行里回车,同样开始下一项。
        if let piece, piece.isList, let x = o.prefix(o.line(piece.range.location)) {
            let head = String(repeating: " ", count: x.lead) + (x.kind == .check ? "- [ ] " : x.kind == .number ? "1. " : x.kind == .dash ? "+ " : "- ")
            s.replace(s.sel, "\n" + head, caret: p + 1 + head.utf16.count)
            return s.renumbered()
        }
        // 段落之间在 Markdown 里要隔一个空行。后面已经有空行时少补一个。
        let atEnd = p == l.upperBound, follows = l.upperBound < o.text.length && o.blank(o.line(l.upperBound + 1))
        s.replace(s.sel, atEnd && follows ? "\n" : "\n\n", caret: p + 2)
        return s
    }

    /// 段内换行:行尾两个空格是 Markdown 的硬换行。
    func softBreak() -> TextState? {
        var s = self
        let o = outline
        var p = sel.location
        guard sel.length == 0, p > o.titleEnd, let piece = o.piece(at: p), piece.block.kind != .code, piece.block.kind != .heading, !o.blank(o.line(p)) else { return enter() }
        let l = o.line(p), x = o.prefix(o.line(piece.range.location))
        let lead = x?.kind == .quote ? "> " : x.map { String(repeating: " ", count: $0.column) } ?? ""
        // 后面只剩空格时从行尾断开,不留下一行看不见的空格。
        if o.string(NSRange(location: p, length: l.upperBound - p)).allSatisfy(\.isWhitespace) { p = l.upperBound }
        let new = (p == l.upperBound && o.string(l).hasSuffix("  ") ? "\n" : "  \n") + lead
        s.replace(NSRange(location: p, length: 0), new, caret: p + new.utf16.count)
        return s
    }

    /// 在某处之后另起一段,光标放进去。
    func newParagraph(after p: Int) -> TextState {
        var s = self
        let o = outline, atEnd = p >= o.text.length
        let follows = !atEnd && o.blank(o.line(p + 1))
        s.replace(NSRange(location: min(p, o.text.length), length: 0), follows ? "\n" : "\n\n", caret: p + 2)
        return s
    }

    // MARK: 删除

    /// 光标在行首时的退格。返回 nil 表示照常删除一个字符。
    func backspace() -> TextState? {
        let o = outline, p = sel.location
        if sel.length > 0 { return removingWidget() }
        guard p > 0, p > o.titleEnd else { return nil }
        let l = o.line(p)
        guard p <= o.contentStart(l) else { return nil }
        var s = self
        if o.prefix(l) != nil { return demote() }
        if let c = o.piece(at: p), c.block.kind == .code {
            // 在代码的第一行行首退格,变回正文。
            return l.location == o.line(c.range.location).upperBound + 1 ? styled(.body) : nil
        }
        let cont = o.continuation(l)
        if cont > 0 { s.replace(NSRange(location: l.location - 1, length: cont + 1), "", caret: l.location - 1); return s }
        guard l.location - 1 > o.titleEnd else { return nil }
        let up = o.line(l.location - 1)
        let sep = o.isSeparator(up), above = sep ? o.line(up.location - 1) : up
        if let w = o.piece(at: above.location), w.isWidget || w.block.kind == .code {
            // 上面是图片、表格这类整块的东西:空行就删掉这一行,再退格先选中它。
            if o.blank(l), l.upperBound < o.text.length || !sep {
                s.replace(NSRange(location: l.location - 1, length: l.length + 1), "", caret: l.location - 1)
                s.sel = w.isWidget ? w.range : NSRange(location: o.line(w.range.upperBound).location - 1, length: 0)
                return s
            }
            if w.isWidget { s.sel = w.range; return s }
            if o.blank(l) { s.sel = NSRange(location: o.line(w.range.upperBound).location - 1, length: 0); return s }
            return self
        }
        guard sep else { return nil }
        s.replace(NSRange(location: above.upperBound, length: l.location - above.upperBound), "", caret: above.upperBound)
        return s
    }

    /// 行尾的向前删除:把下一行的文字接上来,不带它的记号。
    func forwardDelete() -> TextState? {
        let o = outline, p = sel.location
        if sel.length > 0 { return removingWidget() }
        guard p == o.line(p).upperBound, p < o.text.length, p > o.titleEnd, o.piece(at: p)?.block.kind != .code else { return nil }
        var next = o.line(p + 1)
        if o.isSeparator(next), next.upperBound < o.text.length { next = o.line(next.upperBound + 1) }
        var s = self
        if let w = o.piece(at: next.location), w.isWidget { s.sel = w.range; return s }
        s.replace(NSRange(location: p, length: o.contentStart(next) - p), "", caret: p)
        return s
    }

    /// 选中的正好是一个控件时,连同它后面的分段符一起删。
    private func removingWidget() -> TextState? {
        let o = outline
        guard let w = o.piece(at: sel.location), w.isWidget, w.range == sel else { return nil }
        var s = self, r = sel
        while r.upperBound < o.text.length, o.text.character(at: r.upperBound) == 10, r.length < sel.length + 2 { r.length += 1 }
        s.replace(r, "", caret: r.location)
        // 不让光标落在分段符上。
        if s.outline.isSeparator(s.outline.line(s.sel.location)) { s.replace(s.sel, "\n", caret: s.sel.location + 1) }
        return s
    }

    /// 去掉这一行的块级语法;嵌套的列表项先退一级。
    private func demote() -> TextState {
        let o = outline, l = o.line(sel.location)
        guard let x = o.prefix(l) else { return self }
        if x.isList, let p = o.piece(at: l.location), p.level > 0 { return indented(-1) }
        var s = self
        s.replace(NSRange(location: l.location, length: x.length), "", caret: l.location)
        s.isolate(l.location)
        // 引用里还套着列表时,去掉引用后露出的列表记号也不能停光标。
        let n = s.outline
        s.sel.location = max(s.sel.location, n.contentStart(n.line(s.sel.location)))
        return s.renumbered()
    }

    /// 让这一行成为独立的段落:与相邻的非空行之间各隔一个空行。
    private mutating func isolate(_ loc: Int) {
        var o = outline
        let l = o.line(loc)
        if l.upperBound < o.text.length, !o.blank(o.line(l.upperBound + 1)) {
            let keep = sel
            replace(NSRange(location: l.upperBound, length: 0), "\n")
            sel = keep
            o = outline
        }
        if l.location - 1 > o.titleEnd, !o.blank(o.line(l.location - 1)) { replace(NSRange(location: l.location, length: 0), "\n") }
    }

    // MARK: 输入之后的整理

    /// 普通输入之后调用。只在文字会被 Markdown 误并进相邻段落,或刚敲出围栏时改动。
    func tidied(wasBlank: Bool) -> TextState? {
        let o = outline, p = sel.location, l = o.line(p)
        guard sel.length == 0, l.location > o.titleEnd, let piece = o.piece(at: p) else { return nil }
        var s = self
        let line = o.string(l)
        // 只有一行的围栏还不算代码,会被认成段落。
        if [.code, .paragraph].contains(piece.block.kind), l.location == piece.range.location, line == "```", !o.codeClosed(piece) {
            s.replace(NSRange(location: l.upperBound, length: 0), "\n\n```" + (l.upperBound < o.text.length ? "\n" : ""), caret: l.upperBound + 1)
            return s
        }
        if [.math, .paragraph].contains(piece.block.kind), line == "$$", l.location == piece.range.location, piece.range.length == 2 || !piece.block.text.dropFirst(2).contains("$$") {
            s.replace(NSRange(location: l.upperBound, length: 0), "\n\n$$\n\n" + (l.upperBound < o.text.length ? "\n" : ""), caret: l.upperBound + 6)
            return s
        }
        guard wasBlank, !o.blank(l), [.paragraph, .bullet, .ordered, .toggle, .check].contains(piece.block.kind) else { return nil }
        var changed = false
        if piece.range.upperBound > l.upperBound {
            let keep = s.sel
            s.replace(NSRange(location: l.upperBound, length: 0), "\n")
            s.sel = keep
            changed = true
        }
        if piece.range.location < l.location, !o.string(o.line(l.location - 1)).hasSuffix("  ") {
            s.replace(NSRange(location: l.location, length: 0), "\n")
            changed = true
        }
        return changed ? s : nil
    }

    /// 光标所在的那一段编号列表重新编号。默认从第一项现有的编号开始。
    func renumbered(from start: Int? = nil) -> TextState {
        let o = outline
        guard let i = o.index(at: sel.location), o.pieces[i].isList else { return self }
        var a = i, b = i
        while a > 0, o.pieces[a - 1].isList { a -= 1 }
        while b < o.pieces.count - 1, o.pieces[b + 1].isList { b += 1 }
        var next: [Int: Int] = [:], s = self, shift = 0
        if let start { next[o.pieces[a].level] = start }
        for p in o.pieces[a...b] {
            next = next.filter { $0.key <= p.level }
            guard p.block.kind == .ordered else { next[p.level] = nil; continue }
            let old = p.block.target, n = next[p.level] ?? Int(old) ?? 1
            next[p.level] = n + 1
            guard String(n) != old else { continue }
            let lead = p.block.text.prefix { $0 == " " || $0 == "\t" }.utf16.count
            s.replace(NSRange(location: p.range.location + lead + shift, length: old.utf16.count), String(n))
            shift += String(n).utf16.count - old.utf16.count
        }
        return s
    }

    // MARK: 段落样式

    /// 选区碰到的各行。
    private func lines(_ o: Outline) -> [NSRange] {
        var out: [NSRange] = [], at = sel.location
        repeat { let l = o.line(at); out.append(l); at = l.upperBound + 1 } while at < sel.upperBound
        return out
    }

    func style() -> Style {
        let o = outline
        guard sel.location > o.titleEnd, let p = o.piece(at: sel.location) else { return sel.location <= o.titleEnd ? .title : .body }
        switch p.block.kind {
        case .heading: return p.block.level == 1 ? .title : p.block.level == 2 ? .heading : .subheading
        case .code: return .mono
        case .bullet: return .bullet
        case .toggle: return .dash
        case .ordered: return .number
        case .check: return .check
        case .quote, .callout: return .quote
        default: return .body
        }
    }

    /// 换成这种样式;已经是了就变回正文。
    func toggled(_ st: Style) -> TextState { styled(style() == st ? .body : st) }

    func styled(_ st: Style) -> TextState {
        let o = outline
        var s = self
        if sel.location <= o.titleEnd {
            // 标题行永远是标题。选区延伸进正文时,只改正文部分。
            guard sel.upperBound > o.titleEnd + 1 else { return self }
            s.sel = NSRange(location: o.titleEnd + 1, length: sel.upperBound - o.titleEnd - 1)
            return s.styled(st)
        }
        var touched = lines(o)
        // 代码块整块处理,连围栏一起换掉。
        if let c = touched.compactMap({ o.piece(at: $0.location) }).first(where: { $0.block.kind == .code }) {
            guard st != .mono else { return self }
            let body = c.block.content
            let first = o.line(c.range.location)
            let inner = max(0, sel.location - first.upperBound - 1), len = sel.length
            s.replace(c.range, body, caret: 0)
            let n = body.utf16.count, a = c.range.location + min(inner, n)
            s.sel = st == .body ? NSRange(location: a, length: min(len, c.range.location + n - a)) : NSRange(location: c.range.location, length: n)
            return st == .body ? s : s.styled(st)
        }
        if touched.contains(where: { o.piece(at: $0.location)?.isWidget == true }) {
            touched = touched.filter { o.piece(at: $0.location)?.isWidget != true }
            guard touched.count == 1 || touched.isEmpty else { return self }
        }
        if touched.count > 1 { touched = touched.filter { !o.blank($0) } }
        guard let first = touched.first, let last = touched.last else { return self }
        let caret = sel.length == 0

        var rows: [String] = [], tail = 0
        for l in touched {
            let line = o.string(l), x = o.prefix(l)
            var text = String(decoding: Array(line.utf16.dropFirst(o.contentStart(l) - l.location)), as: UTF16.self)
            // 引用可以套在别的样式外面,其余样式互相替换。
            if st == .quote, x?.isList == true { text = line }
            tail = max(0, l.upperBound - max(sel.upperBound, o.contentStart(l)))
            rows.append((st.isList && x?.isList == true ? String(repeating: " ", count: x!.lead) : "") + (st == .mono ? text : st.marker + text))
        }
        let joined = st == .mono ? "```\n" + rows.joined(separator: "\n") + "\n```" : rows.joined(separator: st.isList || st == .quote ? "\n" : "\n\n")
        let region = NSRange(location: first.location, length: last.upperBound - first.location)
        s.replace(region, joined, caret: 0)
        var end = first.location + joined.utf16.count - (st == .mono ? 4 : 0)
        s.sel = caret ? NSRange(location: max(first.location, end - tail), length: 0) : NSRange(location: first.location, length: end - first.location)
        if !st.isList {
            // 前后都要与相邻的块隔开,否则会被并进去。
            var n = s.outline
            let stop = first.location + joined.utf16.count
            if stop < n.text.length, !n.blank(n.line(stop + 1)) { let k = s.sel; s.replace(NSRange(location: stop, length: 0), "\n"); s.sel = k; n = s.outline }
            if first.location - 1 > n.titleEnd, !n.blank(n.line(first.location - 1)) { s.replace(NSRange(location: first.location, length: 0), "\n"); end += 1 }
        } else {
            var n = s.outline
            if let p = n.piece(at: first.location), p.range.location < first.location { s.replace(NSRange(location: first.location, length: 0), "\n"); n = s.outline }
        }
        if !caret, st.isList, let p = s.outline.piece(at: s.sel.location) { let x = Prefix(p.block.text)?.length ?? 0; s.sel = NSRange(location: s.sel.location + x, length: max(0, s.sel.length - x)) }
        return s.renumbered()
    }

    /// 缩进一级或退一级,子项跟着走。
    func indented(_ d: Int) -> TextState {
        let o = outline
        guard let a = o.index(at: sel.location), let b = Optional(o.index(at: sel.upperBound) ?? a), a <= b else { return self }
        var delta: [Int: Int] = [:]
        for i in a...b where o.pieces[i].isList && delta[i] == nil {
            let me = o.pieces[i]
            guard let mine = Prefix(me.block.text) else { continue }
            var j = i - 1, to: Int?
            while j >= 0, o.pieces[j].isList {
                let other = o.pieces[j], x = Prefix(other.block.text)
                if d > 0, other.level == me.level { to = (x?.column ?? 0) + (delta[j] ?? 0); break }
                if d > 0, other.level < me.level { break }
                if d < 0, other.level == me.level - 1 { to = x?.lead; break }
                j -= 1
            }
            guard let to else { continue }
            delta[i] = to - mine.lead
            var k = i + 1
            while k < o.pieces.count, o.pieces[k].isList, o.pieces[k].level > me.level { delta[k] = to - mine.lead; k += 1 }
        }
        guard !delta.isEmpty else { return self }
        var s = self
        for i in delta.keys.sorted(by: >) {
            let n = delta[i]!, r = o.pieces[i].range
            var starts: [Int] = [], at = r.location
            while at <= r.upperBound { let l = o.line(at); starts.append(at); at = l.upperBound + 1 }
            for x in starts.reversed() {
                if n > 0 { s.replace(NSRange(location: x, length: 0), String(repeating: " ", count: n)) } else {
                    let have = o.string(o.line(x)).prefix { $0 == " " || $0 == "\t" }.utf16.count
                    s.replace(NSRange(location: x, length: min(-n, have)), "")
                }
            }
        }
        // 缩进后成为子列表的第一项,编号从 1 开始。
        let n = s.outline
        if d > 0, a > 0, let p = n.pieces[safe: a], p.block.kind == .ordered, n.pieces[a - 1].level < p.level {
            s.replace((n.text.range(of: p.block.target, range: p.range)), "1")
        }
        return s.renumbered()
    }

    /// 与相邻的块交换位置,中间的空行不动。
    func moved(_ d: Int) -> TextState {
        let o = outline
        guard let i = o.index(at: sel.location) else { return self }
        let j = i + d
        guard o.pieces.indices.contains(j) else { return self }
        let a = o.pieces[min(i, j)].range, b = o.pieces[max(i, j)].range
        let gap = o.string(NSRange(location: a.upperBound, length: b.location - a.upperBound))
        // 列表项与段落换位后,原来紧挨着的两行可能并成一块。
        let sep = o.pieces[i].isList && o.pieces[j].isList || gap.count > 1 ? gap : "\n\n"
        var s = self
        s.replace(NSRange(location: a.location, length: b.upperBound - a.location), o.string(b) + sep + o.string(a), caret: 0)
        let offset = sel.location - o.pieces[i].range.location
        s.sel = NSRange(location: (d < 0 ? a.location : a.location + b.length + sep.utf16.count) + offset, length: 0)
        // 与第一项换位时,编号仍从原来的数开始。
        let top = min(i, j), first = o.pieces[top].block.kind == .ordered && (top == 0 || !o.pieces[top - 1].isList)
        return s.renumbered(from: first ? Int(o.pieces[top].block.target) : nil)
    }

    func toggledCheck(at loc: Int) -> TextState {
        let o = outline, l = o.line(loc)
        guard let x = o.prefix(l), x.kind == .check else { return self }
        var s = self
        let box = (o.string(l) as NSString).range(of: "[")
        s.replace(NSRange(location: l.location + box.location + 1, length: 1), x.checked ? " " : "x")
        return s
    }

    // MARK: 行内格式

    /// 选区所在的、带有这种格式的一段。
    private func enclosing(_ f: Inline, _ o: Outline) -> NSRange? {
        let l = o.line(sel.location)
        guard sel.location > o.titleEnd, o.piece(at: sel.location)?.block.kind != .code else { return nil }
        for x in inlineSpans(text: o.string(l)) where x.style == f.span {
            let r = NSRange(location: l.location + Int(x.start), length: Int(x.end - x.start))
            if sel.location >= r.location, sel.upperBound <= r.upperBound { return r }
        }
        return nil
    }
    func has(_ f: Inline) -> Bool { enclosing(f, outline) != nil }

    func wrapped(_ f: Inline) -> TextState {
        let o = outline, n = f.mark.utf16.count
        guard sel.location > o.titleEnd else { return self }
        var s = self
        if let r = enclosing(f, o) {
            s.replace(NSRange(location: r.upperBound, length: n), "")
            s.replace(NSRange(location: r.location - n, length: n), "")
            return s
        }
        if sel.length == 0 {
            s.replace(sel, f.mark + f.mark, caret: sel.location + n)
            return s
        }
        // 标记不能跨行,逐行加;两端的空白留在外面,否则 Markdown 不认。
        var first: Int?, last = 0
        for l in lines(o).reversed() {
            if let p = o.piece(at: l.location), p.isWidget || p.block.kind == .code { continue }
            var a = max(sel.location, o.contentStart(l)), b = min(sel.upperBound, l.upperBound)
            while a < b, let u = Unicode.Scalar(o.text.character(at: a)), u.properties.isWhitespace { a += 1 }
            while b > a, let u = Unicode.Scalar(o.text.character(at: b - 1)), u.properties.isWhitespace { b -= 1 }
            guard b > a else { continue }
            s.replace(NSRange(location: b, length: 0), f.mark)
            s.replace(NSRange(location: a, length: 0), f.mark)
            if first == nil { last = b } else { last += 2 * n }
            first = a
        }
        if let first { s.sel = NSRange(location: first + n, length: last - first) }
        return s
    }

    /// 把选中的文字换成链接。
    func linked(_ markdown: String) -> TextState {
        var s = self
        s.replace(sel, markdown, caret: sel.location + markdown.utf16.count)
        return s
    }

    // MARK: 插入整块

    /// 在光标所在的块之后插入;光标在空行上就用掉这一行。之后总有一行可以接着写。
    func inserting(_ blocks: [String]) -> TextState {
        guard !blocks.isEmpty else { return self }
        var s = self
        let o = outline, md = blocks.joined(separator: "\n\n")
        var at: Int, before = "\n\n"
        let l = o.line(min(sel.upperBound, o.text.length))
        if l.location <= o.titleEnd { at = o.titleEnd; before = "\n" } else if let p = o.piece(at: l.location) { at = p.range.upperBound } else {
            at = l.location
            let up = o.line(l.location - 1)
            before = l.location - 1 <= o.titleEnd || o.blank(up) ? "" : "\n"
        }
        // 后面已有的空行可以当分段符用。
        var rest = 0
        while at + rest < o.text.length, o.text.character(at: at + rest) == 10, rest < 2 { rest += 1 }
        let tail = at + rest >= o.text.length ? "\n\n" : "\n\n\n"
        s.replace(NSRange(location: at, length: rest), before + md + tail, caret: at + (before + md).utf16.count + 2)
        return s
    }
}

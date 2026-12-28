import Foundation

/// 行首的块级语法。
struct Prefix: Equatable {
    enum Kind { case bullet, dash, number, check, quote, heading }
    var kind: Kind
    /// 前导空白的长度。
    var lead: Int
    /// 含前导空白在内,到正文开始为止的 UTF-16 长度。
    var length: Int
    /// 子项要缩进到的列:记号之后,不含勾选框。
    var column: Int
    var level = 0
    var checked = false

    private static let pattern = try! NSRegularExpression(pattern: #"^(?:(#{1,6}) |(>) ?|([ \t]*)(?:([-*+])|(\d{1,9})[.)])[ \t](\[[ xX]\](?: |$))?)"#)

    init?(_ line: String) {
        let ns = line as NSString
        guard let m = Self.pattern.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        func has(_ i: Int) -> Bool { m.range(at: i).location != NSNotFound }
        length = m.range.length
        lead = has(3) ? m.range(at: 3).length : 0
        column = length
        if has(1) { kind = .heading; level = m.range(at: 1).length } else if has(2) { kind = .quote } else if has(5) { kind = .number } else if has(6), ns.substring(with: m.range(at: 4)) != "+" {
            kind = .check
            column = length - m.range(at: 6).length
            checked = ns.substring(with: m.range(at: 6)).lowercased().hasPrefix("[x")
        } else {
            kind = ns.substring(with: m.range(at: 4)) == "+" ? .dash : .bullet
            if has(6) { length -= m.range(at: 6).length; column = length }
        }
    }
    var isList: Bool { kind != .quote && kind != .heading }
}

/// 正文里的一块,带着它在整篇文字里的位置。
struct Piece {
    var range: NSRange
    var block: Block
    /// 列表的层级,按上下文里的缩进算出。
    var level = 0

    var isList: Bool { [.bullet, .ordered, .toggle, .check].contains(block.kind) }
    /// 不直接显示源码、而是换成一个控件的块。
    var isWidget: Bool { [.mermaid, .math, .table, .divider, .pageBreak, .image, .file, .pageCard].contains(block.kind) }
}

/// 整篇笔记的结构。`text` 的第一行是标题,其余原样就是正文的 Markdown。
struct Outline {
    let text: NSString
    let pieces: [Piece]

    init(_ s: String) {
        text = s as NSString
        let start = text.range(of: "\n").location
        guard start != NSNotFound else { pieces = []; return }
        var at = start + 1, out: [Piece] = []
        // 同一段列表里,每一层的(记号列, 正文列)。
        var stack: [(Int, Int)] = []
        for b in parseBlocks(body: text.substring(from: at)) {
            let r = text.range(of: b.text, options: .literal, range: NSRange(location: at, length: text.length - at))
            guard r.location != NSNotFound else { break }
            var p = Piece(range: r, block: b)
            if p.isList, let x = Prefix(b.text.components(separatedBy: "\n")[0]) {
                while let l = stack.last, x.lead < l.1, stack.count > 1 || x.lead <= l.0 { stack.removeLast() }
                // 缩进不够进入上一项,但又比它深:当作同级。
                if let l = stack.last, x.lead < l.1 { stack.removeLast() }
                p.level = stack.count
                stack.append((x.lead, x.column))
            } else { stack = [] }
            out.append(p)
            at = r.upperBound
        }
        pieces = out
    }

    var titleEnd: Int { let r = text.range(of: "\n"); return r.location == NSNotFound ? text.length : r.location }

    /// 所在行,不含换行符。
    func line(_ loc: Int) -> NSRange {
        var a = min(loc, text.length), b = a
        while a > 0, text.character(at: a - 1) != 10 { a -= 1 }
        while b < text.length, text.character(at: b) != 10 { b += 1 }
        return NSRange(location: a, length: b - a)
    }
    func string(_ r: NSRange) -> String { text.substring(with: r) }
    func blank(_ line: NSRange) -> Bool { string(line).allSatisfy(\.isWhitespace) }

    /// 二分查找:块按位置排列且互不重叠。
    func index(at loc: Int) -> Int? {
        var a = 0, b = pieces.count - 1
        while a <= b {
            let m = (a + b) / 2, r = pieces[m].range
            if loc < r.location { b = m - 1 } else if loc > r.upperBound { a = m + 1 } else { return m }
        }
        return nil
    }
    func piece(at loc: Int) -> Piece? { index(at: loc).map { pieces[$0] } }

    /// 这一行的块级语法。标题行、代码和控件里没有。
    func prefix(_ line: NSRange) -> Prefix? {
        guard line.location > titleEnd, let p = piece(at: line.location), !p.isWidget, p.block.kind != .code, p.block.kind != .html else { return nil }
        // 段落和列表项的后续行即使长得像记号,也只是文字。
        if p.range.location != line.location, p.block.kind != .quote, p.block.kind != .callout { return nil }
        return Prefix(string(line))
    }
    /// 列表项的后续行开头的缩进。
    func continuation(_ line: NSRange) -> Int {
        guard let p = piece(at: line.location), p.isList, p.range.location < line.location else { return 0 }
        return string(line).prefix { $0 == " " || $0 == "\t" }.utf16.count
    }
    func contentStart(_ line: NSRange) -> Int { line.location + (prefix(line)?.length ?? continuation(line)) }

    /// 两块之间的空行:第一行只是 Markdown 的分段符,收成一道小间隔;再多出来的才是用户真正空出的行。
    func isSeparator(_ line: NSRange) -> Bool {
        guard line.location > titleEnd + 1, blank(line), piece(at: line.location) == nil else { return false }
        let up = self.line(line.location - 1)
        return !blank(up) && !string(up).hasSuffix("  ")
    }

    /// 光标不能停留的位置(左闭右开):隐藏的记号、分段符、控件和围栏行。
    func forbidden(folded: [NSRange] = []) -> [NSRange] {
        var out: [NSRange] = folded
        func add(_ a: Int, _ b: Int) { if b > a { out.append(NSRange(location: a, length: b - a)) } }
        var at = titleEnd + 1
        while at <= text.length {
            let l = line(at)
            if let p = piece(at: at), p.isWidget {
                add(p.range.location, p.range.upperBound + 1)
                at = p.range.upperBound + 1
                continue
            }
            if isSeparator(l) || isFence(l) { add(l.location, l.upperBound + 1) } else { add(l.location, contentStart(l)) }
            at = l.upperBound + 1
        }
        return out.sorted { $0.location < $1.location }
    }

    func isFence(_ line: NSRange) -> Bool {
        guard let p = piece(at: line.location), p.block.kind == .code else { return false }
        return line.location == p.range.location || line.upperBound == p.range.upperBound && codeClosed(p)
    }
    func codeClosed(_ p: Piece) -> Bool {
        let first = line(p.range.location), last = line(p.range.upperBound)
        guard last.location > first.location else { return false }
        let open = string(first).trimmingCharacters(in: .whitespaces), close = string(last).trimmingCharacters(in: .whitespaces)
        guard let c = open.first else { return false }
        return close.count >= open.prefix { $0 == c }.count && close.allSatisfy { $0 == c }
    }

    /// 标题下属的内容:到下一个同级或更高的标题为止。
    func section(_ i: Int) -> NSRange? {
        guard pieces[i].block.kind == .heading else { return nil }
        let level = pieces[i].block.level
        let end = pieces[(i + 1)...].first { $0.block.kind == .heading && $0.block.level <= level }?.range.location ?? text.length + 1
        let a = pieces[i].range.upperBound + 1
        return end > a ? NSRange(location: a, length: end - a) : nil
    }
}

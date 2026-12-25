import SwiftUI

/// 编辑器里的一个块。`raw` 永远是一段原样的 Markdown,`content` 是去掉块级语法后供编辑的文字。
struct EBlock: Identifiable, Equatable {
    let id: UUID
    var raw: String
    var gap: UInt32?
    var info: Block
    var content: String

    init(raw: String, gap: UInt32? = nil, id: UUID = UUID()) { self.init(classifyBlock(text: raw), gap: gap, id: id) }

    init(_ b: Block, gap: UInt32?, id: UUID = UUID()) {
        self.id = id
        raw = b.text
        self.gap = gap
        info = b
        content = Self.content(of: b)
    }

    var prefix: String { String(decoding: Array(raw.utf16.prefix(Int(info.prefix))), as: UTF16.self) }
    var isList: Bool { [.bullet, .ordered, .toggle, .check].contains(info.kind) }
    var isText: Bool { isList || [.paragraph, .heading, .quote, .callout, .html].contains(info.kind) }
    var foldable: Bool { info.kind == .toggle || info.kind == .heading }

    private static func content(of b: Block) -> String {
        switch b.kind {
        case .heading: return String(b.text.dropFirst(Int(b.prefix)))
        case .bullet, .ordered, .toggle, .check:
            let lines = b.content.components(separatedBy: "\n")
            return ([lines[0]] + lines.dropFirst().map { String($0.drop { $0 == " " || $0 == "\t" }) }).joined(separator: "\n")
        case .quote, .callout, .code, .mermaid, .math: return b.content
        default: return b.text
        }
    }

    /// 把编辑后的文字放回原来的块级语法里。
    func composed(_ s: String) -> String {
        switch info.kind {
        case .heading: return prefix + s.replacingOccurrences(of: "\n", with: " ")
        case .bullet, .ordered, .toggle, .check:
            let marker = info.kind == .check ? prefix.count - 4 : prefix.count
            return prefix + s.replacingOccurrences(of: "\n", with: "\n" + String(repeating: " ", count: marker))
        case .quote: return "> " + s.replacingOccurrences(of: "\n", with: "\n> ")
        case .callout: return "> [!\(info.target.uppercased())]\n> " + s.replacingOccurrences(of: "\n", with: "\n> ")
        case .code, .mermaid:
            var fence = "```"
            while s.contains(fence) { fence += "`" }
            return "\(fence)\(info.target)\n\(s)\n\(fence)"
        case .math: return "$$\n\(s)\n$$"
        default: return s
        }
    }

    mutating func set(raw new: String) {
        raw = new
        info = classifyBlock(text: new)
        content = Self.content(of: info)
    }
}

struct CaretRequest: Equatable {
    var block: UUID
    var offset: Int
    let token = UUID()
}

struct SlashState: Equatable {
    enum Mode { case insert, page }
    var block: UUID
    var mode: Mode
    var start: Int
    var query: String
    var index = 0
}

@MainActor @Observable
final class EditorModel {
    let docID: String
    let app: AppModel
    var blocks: [EBlock] = []
    var focused: UUID?
    var caret: CaretRequest?
    var selection: Set<UUID> = []
    var anchor: UUID?
    var folded: Set<UUID> = []
    var slash: SlashState?
    var editingSource: UUID?
    var find = ""
    /// 查找栏是否打开;Mac 的菜单命令也要能打开它。
    var finding = false
    /// 编辑器起步时的正文,保存时用来合并期间同步进来的改动。
    private var base = ""
    private var dirty = false
    private var saveTask: Task<Void, Never>?
    private var undoStack: [[EBlock]] = []
    private var redoStack: [[EBlock]] = []
    private var lastEdit: (UUID?, Date) = (nil, .distantPast)

    init(_ id: String, _ app: AppModel) {
        docID = id
        self.app = app
        load((try? app.core.body(id: id)) ?? "")
    }

    var markdown: String { joinBlocks(blocks: blocks.map { BlockText(text: $0.raw, gap: $0.gap) }) }
    func index(_ id: UUID?) -> Int? { id.flatMap { i in blocks.firstIndex { $0.id == i } } }

    private func load(_ body: String) {
        base = body
        // 内容没变的块保留原来的身份,光标和折叠状态就不会丢。
        var old = Dictionary(grouping: blocks, by: \.raw)
        blocks = parseBlocks(body: body).map { b in
            var id = UUID()
            if var same = old[b.text], !same.isEmpty { id = same.removeFirst().id; old[b.text] = same }
            return EBlock(b, gap: b.gap, id: id)
        }
        if blocks.isEmpty { blocks = [EBlock(raw: "")] }
        if index(focused) == nil { focused = nil }
        selection = selection.filter { index($0) != nil }
    }

    // MARK: 保存与外来改动

    func touch() {
        dirty = true
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { self?.save() }
        }
    }

    func save() {
        saveTask?.cancel()
        guard dirty else { return }
        let text = markdown
        guard let result = app.attempt({ try app.core.saveBody(id: docID, base: base, body: text) }) else { return }
        dirty = false
        if result == text { base = text } else { load(result) }
    }

    /// 资料库有变化时调用。本机刚写入的内容与 base 相同,不会触发重载。
    func absorb() {
        guard let now = try? app.core.body(id: docID), now != base else { return }
        if dirty { save() } else { load(now) }
    }

    // MARK: 撤销

    private func checkpoint(_ block: UUID? = nil) {
        let now = Date()
        // 连续输入同一个块算作一步。
        if let block, lastEdit.0 == block, now.timeIntervalSince(lastEdit.1) < 1.2 { lastEdit.1 = now; return }
        lastEdit = (block, now)
        undoStack.append(blocks)
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack = []
    }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    func undo() {
        guard let b = undoStack.popLast() else { return }
        redoStack.append(blocks); blocks = b; settle()
    }
    func redo() {
        guard let b = redoStack.popLast() else { return }
        undoStack.append(blocks); blocks = b; settle()
    }
    private func settle() {
        slash = nil
        lastEdit = (nil, .distantPast)
        if index(focused) == nil { focused = nil }
        touch()
    }

    /// 结构性修改:可撤销、重新编号、保存。
    func mutate(_ f: () -> Void) {
        checkpoint()
        f()
        if blocks.isEmpty { blocks = [EBlock(raw: "")] }
        renumber()
        touch()
    }

    private func renumber() {
        var next: [UInt32: Int] = [:]
        for i in blocks.indices {
            let b = blocks[i]
            guard b.isList else { next = [:]; continue }
            next = next.filter { $0.key <= b.info.level }
            guard b.info.kind == .ordered else { next[b.info.level] = nil; continue }
            let n = next[b.info.level] ?? Int(b.info.target) ?? 1
            if String(n) != b.info.target, let r = b.raw.range(of: b.info.target) { blocks[i].set(raw: b.raw.replacingCharacters(in: r, with: String(n))) }
            next[b.info.level] = n + 1
        }
    }

    func focus(_ id: UUID, at offset: Int = .max) {
        selection = []
        focused = id
        caret = CaretRequest(block: id, offset: offset)
    }

    // MARK: 输入

    func type(_ id: UUID, _ text: String, caret pos: Int) {
        guard let i = index(id), text != blocks[i].content else { return }
        checkpoint(id)
        let before = blocks[i].info
        let raw = blocks[i].composed(text)
        // 粘贴进来的多段 Markdown 会被拆成各自的块。
        if blocks[i].isText, text.contains("\n") {
            let parts = parseBlocks(body: raw)
            if parts.count > 1 {
                var new = parts.map { EBlock($0, gap: $0.gap) }
                new[0].gap = blocks[i].gap
                blocks.replaceSubrange(i...i, with: new)
                renumber(); touch()
                return focus(new.last!.id)
            }
        }
        blocks[i].set(raw: raw)
        // 普通段落的语法字符(如 `- `)变成块级语法后,光标要跟着左移。
        let after = blocks[i].info
        if before.kind == .paragraph, after.kind != .paragraph, blocks[i].isText {
            caret = CaretRequest(block: id, offset: max(0, pos - Int(after.prefix)))
        }
        updateSlash(id, text, pos)
        touch()
    }

    private func updateSlash(_ id: UUID, _ text: String, _ pos: Int) {
        let u = Array(text.utf16.prefix(pos))
        let head = String(decoding: u, as: UTF16.self)
        if let r = head.range(of: "[[", options: .backwards), !head[r.upperBound...].contains(where: { "]\n".contains($0) }) {
            slash = SlashState(block: id, mode: .page, start: head[..<r.lowerBound].utf16.count, query: String(head[r.upperBound...]))
        } else if let r = head.range(of: "/", options: .backwards),
                  r.lowerBound == head.startIndex || head[head.index(before: r.lowerBound)].isWhitespace,
                  !head[r.upperBound...].contains(where: \.isWhitespace) {
            slash = SlashState(block: id, mode: .insert, start: head[..<r.lowerBound].utf16.count, query: String(head[r.upperBound...]))
        } else { slash = nil }
    }

    func enter(_ id: UUID, at pos: Int) {
        guard let i = index(id) else { return }
        let b = blocks[i], ns = b.content as NSString, p = min(pos, ns.length)
        let left = ns.substring(to: p), right = ns.substring(from: p)
        if b.isList || b.info.kind == .quote || b.info.kind == .callout, b.content.isEmpty { return demote(id) }
        // 直接敲出围栏或公式符号后回车,进入对应的块。
        if b.info.kind == .paragraph, b.content.hasPrefix("```") || b.content == "$$" {
            return mutate {
                blocks[i].set(raw: b.content == "$$" ? "$$\n\n$$" : "\(b.content)\n\n```")
                focused = nil
                editingSource = id
            }
        }
        mutate {
            var next = right
            switch b.info.kind {
            case .bullet, .toggle, .ordered: next = b.prefix + right
            case .check: next = b.prefix.replacingOccurrences(of: "[x]", with: "[ ]").replacingOccurrences(of: "[X]", with: "[ ]") + right
            default: break
            }
            blocks[i].set(raw: b.composed(left))
            let new = EBlock(raw: next, gap: b.isList ? 0 : nil)
            blocks.insert(new, at: i + 1)
            if folded.contains(id) { folded.remove(id) }
            focus(new.id, at: 0)
        }
    }

    /// 退格到行首:先去掉块级语法,再与上一块合并。
    func backspace(_ id: UUID) {
        guard let i = index(id) else { return }
        if blocks[i].info.kind != .paragraph { return demote(id) }
        guard i > 0 else { return }
        let prev = blocks[i - 1]
        mutate {
            if prev.isText {
                let at = prev.content.utf16.count
                let text = blocks[i].content
                blocks.remove(at: i)
                blocks[i - 1].set(raw: prev.composed(prev.content + text))
                focus(prev.id, at: at)
            } else if blocks[i].content.isEmpty {
                blocks.remove(at: i)
                focused = nil
                selection = [prev.id]
            }
        }
    }

    private func demote(_ id: UUID) {
        guard let i = index(id) else { return }
        if blocks[i].isList, blocks[i].info.level > 0 { return indent([id], -1) }
        mutate {
            blocks[i].set(raw: blocks[i].content)
            blocks[i].gap = nil
            focus(id, at: 0)
        }
    }

    func indent(_ ids: Set<UUID>, _ d: Int) {
        mutate {
            for i in blocks.indices where ids.contains(blocks[i].id) && blocks[i].isList {
                let raw = blocks[i].raw
                if d > 0 {
                    // 最多比上一项深一级,否则会被 Markdown 当成代码。
                    guard i > 0, blocks[i - 1].isList, blocks[i].info.level <= blocks[i - 1].info.level else { continue }
                    blocks[i].set(raw: raw.components(separatedBy: "\n").map { "  " + $0 }.joined(separator: "\n"))
                } else {
                    let lead = raw.prefix { $0 == " " || $0 == "\t" }.count
                    let n = raw.hasPrefix("\t") ? 1 : min(2, lead)
                    blocks[i].set(raw: raw.components(separatedBy: "\n").map { l in String(l.dropFirst(min(n, l.prefix { $0 == " " || $0 == "\t" }.count))) }.joined(separator: "\n"))
                }
            }
        }
    }

    /// 上下移动光标,返回是否成功。
    @discardableResult
    func moveFocus(from id: UUID, _ d: Int) -> Bool {
        let v = visible
        guard let i = v.firstIndex(where: { $0.id == id }) else { return false }
        var j = i + d
        while v.indices.contains(j) {
            if v[j].isText { focus(v[j].id, at: d < 0 ? .max : 0); return true }
            j += d
        }
        return false
    }

    // MARK: 块操作

    func toggleCheck(_ id: UUID) {
        guard let i = index(id) else { return }
        let b = blocks[i]
        guard let r = b.raw.range(of: b.info.checked ? "[x]" : "[ ]", options: .caseInsensitive) else { return }
        mutate { blocks[i].set(raw: b.raw.replacingCharacters(in: r, with: b.info.checked ? "[ ]" : "[x]")) }
    }

    func setRaw(_ id: UUID, _ raw: String, structural: Bool = true) {
        guard let i = index(id), blocks[i].raw != raw else { return }
        if structural { checkpoint() } else { checkpoint(id) }
        blocks[i].set(raw: raw)
        touch()
    }

    /// 把块变成另一种文字块,保留文字。
    func convert(_ ids: Set<UUID>, to prefix: String) {
        mutate {
            for i in blocks.indices where ids.contains(blocks[i].id) && blocks[i].isText {
                let text = blocks[i].content
                var probe = EBlock(raw: prefix + (prefix.hasPrefix("> [!") ? "x" : ""))
                if prefix.isEmpty { probe = EBlock(raw: "x") }
                blocks[i].set(raw: probe.composed(text))
                blocks[i].gap = nil
            }
        }
        // 已经在这一块里输入时不动光标。
        if ids.count == 1, let id = ids.first, focused != id, index(id).map({ blocks[$0].isText }) == true { focus(id) }
    }

    /// 格式面板作用的块:选中的块,没有选中时是光标所在的块。
    var targets: Set<UUID> { selection.isEmpty ? Set([focused].compactMap { $0 }) : selection }

    /// 目标块是否全部已经是这种格式。
    func has(_ prefix: String) -> Bool {
        let part = blocks.filter { targets.contains($0.id) && $0.isText }
        return !part.isEmpty && part.allSatisfy { b in
            switch prefix {
            case "": b.info.kind == .paragraph
            case "- ": b.info.kind == .bullet
            case "1. ": b.info.kind == .ordered
            case "+ ": b.info.kind == .toggle
            case "- [ ] ": b.info.kind == .check
            case "> ": b.info.kind == .quote
            case _ where prefix.hasPrefix("#"): b.info.kind == .heading && Int(b.info.level) == prefix.count - 1
            default: b.info.kind == .callout && prefix.hasPrefix("> [!\(b.info.target.uppercased())]")
            }
        }
    }

    /// 换成这种格式;已经是了就变回正文。
    func toggle(_ prefix: String) { convert(targets, to: has(prefix) ? "" : prefix) }

    /// 在指定块之后插入;如果那是一个空段落就直接替换它。
    @discardableResult
    func insert(_ raws: [String], after id: UUID?) -> [UUID] {
        var ids: [UUID] = []
        mutate {
            var i = index(id) ?? blocks.count - 1
            let new = raws.map { EBlock(raw: $0) }
            ids = new.map(\.id)
            if blocks.indices.contains(i), blocks[i].raw.trimmingCharacters(in: .whitespaces).isEmpty { blocks.remove(at: i); i -= 1 }
            blocks.insert(contentsOf: new, at: i + 1)
            guard let last = new.last else { return }
            if last.isText { focus(last.id) } else {
                let end = i + new.count
                // 特殊块后面总留一个能继续写字的地方。
                if end == blocks.count - 1 { blocks.append(EBlock(raw: "")) }
                focused = nil
            }
        }
        return ids
    }

    func appendParagraph() {
        if let l = blocks.last, l.info.kind == .paragraph, l.content.isEmpty { return focus(l.id) }
        insert([""], after: blocks.last?.id)
    }

    func delete(_ ids: Set<UUID>) {
        mutate { blocks.removeAll { ids.contains($0.id) }; selection = []; if focused.map(ids.contains) == true { focused = nil } }
    }

    func duplicate(_ ids: Set<UUID>) {
        mutate {
            guard let last = blocks.lastIndex(where: { ids.contains($0.id) }) else { return }
            let copies = blocks.filter { ids.contains($0.id) }.map { EBlock(raw: $0.raw, gap: $0.gap) }
            blocks.insert(contentsOf: copies, at: last + 1)
            selection = Set(copies.map(\.id))
        }
    }

    func move(_ ids: Set<UUID>, by d: Int) {
        guard let first = blocks.firstIndex(where: { ids.contains($0.id) }), let last = blocks.lastIndex(where: { ids.contains($0.id) }),
              d < 0 ? first > 0 : last < blocks.count - 1 else { return }
        mutate {
            let part = blocks.filter { ids.contains($0.id) }.map { var b = $0; b.gap = nil; return b }
            blocks.removeAll { ids.contains($0.id) }
            blocks.insert(contentsOf: part, at: d < 0 ? first - 1 : min(first + 1, blocks.count))
        }
    }

    func text(of ids: Set<UUID>) -> String {
        joinBlocks(blocks: blocks.filter { ids.contains($0.id) }.map { BlockText(text: $0.raw, gap: $0.gap) })
    }

    /// 把选中的块移进一篇新笔记,原处留下链接。
    func extract(_ ids: Set<UUID>, card: Bool) {
        let part = blocks.filter { ids.contains($0.id) }
        guard let first = part.first else { return }
        let named = first.info.kind == .heading || part.count > 1 && first.info.kind == .paragraph && first.content.count < 40
        let name = named ? plainText(markdown: first.raw) : ""
        let body = joinBlocks(blocks: (named ? Array(part.dropFirst()) : part).map { BlockText(text: $0.raw, gap: $0.gap) })
        guard let title = app.change({ try app.core.createPage(title: name, folder: app.byID[docID]?.meta.folder) }),
              let id = app.core.resolve(title: title) else { return }
        app.change { try app.core.saveBody(id: id, base: "", body: body) }
        mutate {
            let i = blocks.firstIndex { ids.contains($0.id) } ?? 0
            blocks.removeAll { ids.contains($0.id) }
            blocks.insert(EBlock(raw: (card ? "!" : "") + "[[\(title)]]"), at: min(i, blocks.count))
            selection = []
            focused = nil
        }
    }

    func select(_ id: UUID, extend: Bool) {
        focused = nil
        slash = nil
        if extend, let a = index(anchor), let b = index(id) {
            selection = Set(blocks[min(a, b)...max(a, b)].map(\.id))
        } else {
            selection = selection == [id] ? [] : [id]
            anchor = id
        }
    }

    // MARK: 折叠

    var visible: [EBlock] {
        guard !folded.isEmpty else { return blocks }
        var out: [EBlock] = [], list: UInt32?, head: UInt32?
        for b in blocks {
            if let l = list { if b.isList && b.info.level > l { continue }; list = nil }
            if let h = head { if !(b.info.kind == .heading && b.info.level <= h) { continue }; head = nil }
            out.append(b)
            if folded.contains(b.id) {
                if b.info.kind == .toggle { list = b.info.level }
                if b.info.kind == .heading { head = b.info.level }
            }
        }
        return out
    }

    func reveal(_ id: UUID) { if !visible.contains(where: { $0.id == id }) { folded = [] } }

    func matches(_ q: String) -> [UUID] {
        q.isEmpty ? [] : blocks.filter { $0.raw.localizedCaseInsensitiveContains(q) }.map(\.id)
    }
    func replaceAll(_ q: String, _ with: String) {
        guard !q.isEmpty else { return }
        mutate { for i in blocks.indices { blocks[i].set(raw: blocks[i].raw.replacingOccurrences(of: q, with: with, options: .caseInsensitive)) } }
    }

    // MARK: 行内格式

    /// 给选中文字加上或去掉一对标记。返回新文字与新选区。
    static func wrap(_ s: String, _ r: NSRange, _ mark: String) -> (String, NSRange) {
        let ns = s as NSString, n = mark.utf16.count
        let before = NSRange(location: r.location - n, length: n), after = NSRange(location: r.upperBound, length: n)
        if r.location >= n, after.upperBound <= ns.length, ns.substring(with: before) == mark, ns.substring(with: after) == mark {
            let t = ns.replacingCharacters(in: after, with: "") as NSString
            return (t.replacingCharacters(in: before, with: ""), NSRange(location: r.location - n, length: r.length))
        }
        return (ns.replacingCharacters(in: r, with: mark + ns.substring(with: r) + mark), NSRange(location: r.location + n, length: r.length))
    }
}

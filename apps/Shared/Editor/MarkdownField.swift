import SwiftUI

/// 一个块的文字外观。
struct FieldStyle: Equatable {
    var size: CGFloat = 16
    var weight: Double = 0
    var line: CGFloat = 6
    var code = false
    var faded = false
    var language = ""
}

enum FieldKey { case enter(Int), backspace, up, down, tab(Bool), escape, menuOpen, undo, redo }

#if os(macOS)
typealias PFont = NSFont
typealias PColor = NSColor
#else
typealias PFont = UIFont
typealias PColor = UIColor
#endif

/// 实时渲染 Markdown。语法字符在聚焦时变淡,失焦时收起。
@MainActor enum Typeset {
    static func font(_ s: FieldStyle, bold: Bool = false, italic: Bool = false, mono: Bool = false, scale: CGFloat = 1) -> PFont {
        let w = PFont.Weight(rawValue: CGFloat(bold ? max(s.weight, 0.4) : s.weight))
        var f = PFont.systemFont(ofSize: s.size * scale, weight: w)
        #if os(macOS)
        let design: NSFontDescriptor.SystemDesign = mono || s.code ? .monospaced : .default
        if let d = f.fontDescriptor.withDesign(design) { f = NSFont(descriptor: d, size: s.size * scale) ?? f }
        if italic { f = NSFont(descriptor: f.fontDescriptor.withSymbolicTraits(f.fontDescriptor.symbolicTraits.union(.italic)), size: s.size * scale) ?? f }
        #else
        let design: UIFontDescriptor.SystemDesign = mono || s.code ? .monospaced : .default
        if let d = f.fontDescriptor.withDesign(design) { f = UIFont(descriptor: d, size: s.size * scale) }
        if italic, let d = f.fontDescriptor.withSymbolicTraits(f.fontDescriptor.symbolicTraits.union(.traitItalic)) { f = UIFont(descriptor: d, size: s.size * scale) }
        #endif
        return f
    }

    static func base(_ s: FieldStyle) -> [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = s.line
        return [.font: font(s), .foregroundColor: (s.faded ? Flux.soft : Flux.ink).platform, .paragraphStyle: p]
    }

    static func apply(_ storage: NSTextStorage, _ s: FieldStyle, focused: Bool, find: String) {
        let text = storage.string, full = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.setAttributes(base(s), range: full)
        if s.code { code(storage, s) } else { inline(storage, s, text, focused) }
        if !find.isEmpty {
            var from = 0
            let ns = text as NSString
            while from < ns.length {
                let r = ns.range(of: find, options: .caseInsensitive, range: NSRange(location: from, length: ns.length - from))
                guard r.location != NSNotFound, r.length > 0 else { break }
                storage.addAttribute(.backgroundColor, value: Glow.amber.color.opacity(0.55).platform, range: r)
                from = r.upperBound
            }
        }
        storage.endEditing()
    }

    private static func inline(_ st: NSTextStorage, _ s: FieldStyle, _ text: String, _ focused: Bool) {
        var bold = IndexSet(), italic = IndexSet()
        let spans = inlineSpans(text: text)
        for x in spans {
            let r = Int(x.start)..<Int(x.end)
            if x.style == .bold { bold.insert(integersIn: r) }
            if x.style == .italic { italic.insert(integersIn: r) }
        }
        for r in bold.union(italic).rangeView {
            // 粗斜体可能部分重叠,逐段判断。
            var i = r.lowerBound
            while i < r.upperBound {
                var j = i + 1
                while j < r.upperBound, bold.contains(j) == bold.contains(i), italic.contains(j) == italic.contains(i) { j += 1 }
                st.addAttribute(.font, value: font(s, bold: bold.contains(i), italic: italic.contains(i)), range: NSRange(location: i, length: j - i))
                i = j
            }
        }
        for x in spans {
            let r = NSRange(location: Int(x.start), length: Int(x.end - x.start))
            guard r.upperBound <= st.length else { continue }
            switch x.style {
            case .strike: st.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: Flux.faint.platform], range: r)
            case .highlight: st.addAttribute(.backgroundColor, value: Glow.amber.color.opacity(0.36).platform, range: r)
            case .code: st.addAttributes([.font: font(s, mono: true, scale: 0.92), .foregroundColor: Glow.coral.deep.platform, .backgroundColor: Flux.line.opacity(0.55).platform], range: r)
            case .math: st.addAttributes([.font: font(s, italic: true, mono: true, scale: 0.95), .foregroundColor: Glow.violet.deep.platform], range: r)
            case .link, .wikiLink, .image:
                st.addAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: Flux.faint.platform], range: r)
                st.addAttribute(.notedTarget, value: (x.style == .wikiLink ? "[[" : "") + (x.target ?? ""), range: r)
            case .tag: st.addAttributes([.foregroundColor: Glow.of(x.target ?? "").deep.platform, .notedTarget: "#" + (x.target ?? "")], range: r)
            case .bold, .italic: break
            case .marker:
                if focused { st.addAttribute(.foregroundColor, value: Flux.faint.opacity(0.7).platform, range: r) } else {
                    st.addAttributes([.font: PFont.systemFont(ofSize: 0.1), .foregroundColor: PColor.clear, .backgroundColor: PColor.clear], range: r)
                }
            }
        }
    }

    private static let comment = try! NSRegularExpression(pattern: #"("(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`(?:\\.|[^`\\])*`)|(//[^\n]*|/\*[\s\S]*?\*/)|(^[ \t]*#[^\n]*|(?<=\s)#[^\n]*|--[^\n]*)|\b(\d[\w.]*)\b|\b([A-Za-z_]\w*)\b"#, options: .anchorsMatchLines)
    private static let hashLanguages: Set = ["python", "py", "ruby", "rb", "bash", "sh", "shell", "zsh", "yaml", "yml", "toml", "r", "perl", "make", "dockerfile"]
    private static let words: Set = Set("as async await break case catch class const continue def default defer do elif else enum export extends extension extern false finally fn for from func function guard if impl import in interface is lambda let loop match mod module mut new nil none None null override package pass private protocol pub public raise return self Self static struct super switch this throw throws trait true True False try type typeof use var void where while with yield select insert update delete create table and or not SELECT FROM WHERE INSERT UPDATE DELETE CREATE TABLE JOIN AND OR NOT NULL int float double bool string char long".split(separator: " ").map(String.init))

    private static func code(_ st: NSTextStorage, _ s: FieldStyle) {
        let ns = st.string as NSString
        guard ns.length < 60_000 else { return }
        let lang = s.language.lowercased(), hash = hashLanguages.contains(lang), dashes = lang == "sql" || lang == "lua" || lang == "haskell"
        comment.enumerateMatches(in: st.string, range: NSRange(location: 0, length: ns.length)) { m, _, _ in
            guard let m else { return }
            var c: Color?
            if m.range(at: 1).location != NSNotFound { c = Glow.mint.deep }
            else if m.range(at: 2).location != NSNotFound { c = hash ? nil : Flux.faint }
            else if m.range(at: 3).location != NSNotFound { c = (ns.substring(with: m.range).hasPrefix("--") ? dashes : hash) ? Flux.faint : nil }
            else if m.range(at: 4).location != NSNotFound { c = Glow.amber.deep }
            else if words.contains(ns.substring(with: m.range)) { c = Glow.violet.deep }
            if let c { st.addAttribute(.foregroundColor, value: c.platform, range: m.range) }
        }
    }
}

extension NSAttributedString.Key { static let notedTarget = NSAttributedString.Key("notedTarget") }

/// 当前获得焦点的输入框,供格式面板和菜单给选中文字加格式。
@MainActor final class FieldHub {
    static let shared = FieldHub()
    weak var active: FieldView?
    func wrap(_ mark: String) { active?.wrapSelection(mark) }
    func link() { active?.linkSelection() }
    func insert(_ s: String) { active?.insertAtCaret(s) }
}

struct MarkdownField {
    var text: String
    var style: FieldStyle
    var focused: Bool
    var caret: CaretRequest?
    var find = ""
    var label = "文字"
    /// 返回 true 表示按键已被处理。
    var onKey: (FieldKey) -> Bool
    var onChange: (String, Int) -> Void
    var onFocus: (Bool) -> Void
    var onOpen: (String) -> Void
    var onFiles: ([(String, Data)]) -> Void = { _ in }
}

#if os(macOS)
final class FieldView: NSTextView {
    var field: MarkdownField!
    var lastCaret: UUID?
    var styled: (String, FieldStyle, Bool, String)?
    private var focusedNow = false

    static func make() -> FieldView {
        let v = FieldView(usingTextLayoutManager: false)
        v.isRichText = false
        v.allowsUndo = false
        v.drawsBackground = false
        v.textContainerInset = .zero
        v.textContainer?.lineFragmentPadding = 0
        v.textContainer?.widthTracksTextView = true
        v.isVerticallyResizable = false
        v.isAutomaticQuoteSubstitutionEnabled = false
        v.isAutomaticDashSubstitutionEnabled = false
        v.isAutomaticTextReplacementEnabled = false
        v.insertionPointColor = Flux.ink.platform
        v.selectedTextAttributes = [.backgroundColor: Flux.ink.opacity(0.14).platform]
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return v
    }

    func restyle(force: Bool = false) {
        guard !hasMarkedText(), let st = textStorage else { return }
        let key = (string, field.style, focusedNow, field.find)
        if !force, let s = styled, s.0 == key.0, s.1 == key.1, s.2 == key.2, s.3 == key.3 { return }
        styled = key
        Typeset.apply(st, field.style, focused: focusedNow, find: field.find)
        typingAttributes = Typeset.base(field.style)
        invalidateIntrinsicContentSize()
    }

    func height(_ width: CGFloat) -> CGFloat {
        guard let c = textContainer, let l = layoutManager else { return 20 }
        c.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        l.ensureLayout(for: c)
        let line = Typeset.font(field.style)
        return ceil(max(l.usedRect(for: c).height, line.ascender - line.descender + line.leading))
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { focusedNow = true; FieldHub.shared.active = self; restyle(); field.onFocus(true) }
        return ok
    }
    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { focusedNow = false; restyle(); field.onFocus(false) }
        return ok
    }

    override func didChangeText() {
        super.didChangeText()
        invalidateIntrinsicContentSize()
        guard !hasMarkedText() else { return }
        restyle()
        field.onChange(string, selectedRange().location)
    }

    override func doCommand(by sel: Selector) {
        let r = selectedRange(), n = (string as NSString).length
        let handled: Bool
        switch sel {
        case #selector(insertNewline(_:)):
            if field.style.code { handled = false } else {
                if r.length > 0 { insertText("", replacementRange: r) }
                handled = field.onKey(.enter(selectedRange().location))
            }
        case #selector(deleteBackward(_:)): handled = r.location == 0 && r.length == 0 && field.onKey(.backspace)
        case #selector(moveUp(_:)): handled = field.onKeyIfEdge(self, up: true)
        case #selector(moveDown(_:)): handled = field.onKeyIfEdge(self, up: false)
        case #selector(moveLeft(_:)): handled = r.location == 0 && r.length == 0 && field.onKey(.up)
        case #selector(moveRight(_:)): handled = r.location == n && field.onKey(.down)
        case #selector(insertTab(_:)): handled = field.onKey(.tab(false))
        case #selector(insertBacktab(_:)): handled = field.onKey(.tab(true))
        case #selector(cancelOperation(_:)): handled = field.onKey(.escape)
        default: handled = false
        }
        if !handled {
            if sel == #selector(insertTab(_:)) { return insertText("  ", replacementRange: r) }
            super.doCommand(by: sel)
        }
    }

    var onFirstLine: Bool { caretLine { $0.minY <= 1 } }
    var onLastLine: Bool { caretLine { r in r.maxY >= (layoutManager?.usedRect(for: textContainer!).maxY ?? 0) - 1 } }
    private func caretLine(_ f: (NSRect) -> Bool) -> Bool {
        guard let l = layoutManager, l.numberOfGlyphs > 0 else { return true }
        let n = (string as NSString).length, loc = selectedRange().location
        if loc == n, l.extraLineFragmentTextContainer != nil { return f(l.extraLineFragmentRect) }
        return f(l.lineFragmentRect(forGlyphAt: l.glyphIndexForCharacter(at: min(loc, n - 1)), effectiveRange: nil))
    }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if let l = layoutManager, let c = textContainer, l.numberOfGlyphs > 0, !focusedNow || e.modifierFlags.contains(.command) {
            let g = l.glyphIndex(for: p, in: c)
            if l.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: c).contains(p),
               let t = textStorage?.attribute(.notedTarget, at: l.characterIndexForGlyph(at: g), effectiveRange: nil) as? String {
                return field.onOpen(t)
            }
        }
        super.mouseDown(with: e)
    }

    override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        var files: [(String, Data)] = []
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            files = urls.compactMap { u in (try? Data(contentsOf: u)).map { (u.lastPathComponent, $0) } }
        }
        if files.isEmpty, pb.string(forType: .string) == nil {
            if let d = pb.data(forType: .png) { files = [("图片.png", d)] }
            else if let d = pb.data(forType: .tiff), let png = NSBitmapImageRep(data: d)?.representation(using: .png, properties: [:]) { files = [("图片.png", png)] }
        }
        if files.isEmpty { pasteAsPlainText(sender) } else { field.onFiles(files) }
    }

    func wrapSelection(_ mark: String) {
        let (s, r) = EditorModel.wrap(string, selectedRange(), mark)
        replaceAll(s, r)
    }
    func linkSelection() {
        let r = selectedRange(), t = (string as NSString).substring(with: r)
        let url = NSPasteboard.general.string(forType: .string).flatMap { $0.hasPrefix("http") && !$0.contains(where: \.isWhitespace) ? $0 : nil } ?? ""
        replaceAll((string as NSString).replacingCharacters(in: r, with: "[\(t)](\(url))"), NSRange(location: r.location + t.utf16.count + 3, length: url.utf16.count))
    }
    func insertAtCaret(_ s: String) { insertText(s, replacementRange: selectedRange()) }
    private func replaceAll(_ s: String, _ r: NSRange) {
        insertText(s, replacementRange: NSRange(location: 0, length: (string as NSString).length))
        setSelectedRange(r)
    }
}

extension MarkdownField {
    @MainActor func onKeyIfEdge(_ v: FieldView, up: Bool) -> Bool {
        // 菜单打开时,任何位置的上下键都交给菜单。
        if onKey(.menuOpen) { return onKey(up ? .up : .down) }
        return (up ? v.onFirstLine : v.onLastLine) && onKey(up ? .up : .down)
    }
}

extension MarkdownField: NSViewRepresentable {
    func makeNSView(context: Context) -> FieldView {
        let v = FieldView.make()
        v.field = self
        v.appearance = NSAppearance(named: .aqua)  // 纸永远是白的
        v.string = text
        v.setAccessibilityLabel(label)
        v.restyle(force: true)
        return v
    }
    func updateNSView(_ v: FieldView, context: Context) {
        v.field = self
        if v.string != text, !v.hasMarkedText() {
            let r = v.selectedRange()
            v.string = text
            v.setSelectedRange(NSRange(location: min(r.location, text.utf16.count), length: 0))
        }
        v.restyle()
        if let c = caret, c.token != v.lastCaret, focused {
            v.lastCaret = c.token
            DispatchQueue.main.async {
                v.window?.makeFirstResponder(v)
                v.setSelectedRange(NSRange(location: min(c.offset, v.string.utf16.count), length: 0))
                v.scrollRangeToVisible(v.selectedRange())
            }
        }
    }
    func sizeThatFits(_ p: ProposedViewSize, nsView: FieldView, context: Context) -> CGSize? {
        guard let w = p.width, w > 0, w.isFinite else { return nil }
        return CGSize(width: w, height: nsView.height(w))
    }
}
#else
final class FieldView: UITextView, UITextViewDelegate, UIGestureRecognizerDelegate {
    var field: MarkdownField!
    var lastCaret: UUID?
    var styled: (String, FieldStyle, Bool, String)?

    static func make() -> FieldView {
        let v = FieldView(usingTextLayoutManager: false)
        v.isScrollEnabled = false
        v.backgroundColor = .clear
        v.textContainerInset = .zero
        v.textContainer.lineFragmentPadding = 0
        v.smartQuotesType = .no
        v.smartDashesType = .no
        v.tintColor = Flux.ink.platform
        v.delegate = v
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let tap = UITapGestureRecognizer(target: v, action: #selector(tapped))
        tap.delegate = v
        v.addGestureRecognizer(tap)
        return v
    }

    func restyle(force: Bool = false) {
        guard markedTextRange == nil else { return }
        let key = (text ?? "", field.style, isFirstResponder, field.find)
        if !force, let s = styled, s.0 == key.0, s.1 == key.1, s.2 == key.2, s.3 == key.3 { return }
        styled = key
        let r = selectedRange
        Typeset.apply(textStorage, field.style, focused: isFirstResponder, find: field.find)
        typingAttributes = Typeset.base(field.style)
        if selectedRange != r { selectedRange = r }
        invalidateIntrinsicContentSize()
    }

    func textViewDidBeginEditing(_ v: UITextView) { FieldHub.shared.active = self; restyle(); field.onFocus(true) }
    func textViewDidEndEditing(_ v: UITextView) { restyle(); field.onFocus(false) }
    func textViewDidChange(_ v: UITextView) {
        invalidateIntrinsicContentSize()
        guard markedTextRange == nil else { return }
        restyle()
        field.onChange(text, selectedRange.location)
    }
    func textView(_ v: UITextView, shouldChangeTextIn r: NSRange, replacementText s: String) -> Bool {
        guard markedTextRange == nil else { return true }
        if s == "\n", !field.style.code {
            if r.length > 0 { textStorage.replaceCharacters(in: r, with: ""); selectedRange = NSRange(location: r.location, length: 0); field.onChange(text, r.location) }
            return !field.onKey(.enter(r.location))
        }
        if s == "\t" { return !field.onKey(.tab(false)) }
        return true
    }
    override func deleteBackward() {
        if selectedRange == NSRange(location: 0, length: 0), markedTextRange == nil, field.onKey(.backspace) { return }
        super.deleteBackward()
    }
    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(backtab)), UIKeyCommand(input: "b", modifierFlags: .command, action: #selector(boldKey)),
         UIKeyCommand(input: "i", modifierFlags: .command, action: #selector(italicKey)), UIKeyCommand(input: "z", modifierFlags: .command, action: #selector(undoKey)),
         UIKeyCommand(input: "z", modifierFlags: [.command, .shift], action: #selector(redoKey))]
    }
    @objc private func backtab() { _ = field.onKey(.tab(true)) }
    @objc private func boldKey() { wrapSelection("**") }
    @objc private func italicKey() { wrapSelection("*") }
    @objc private func undoKey() { _ = field.onKey(.undo) }
    @objc private func redoKey() { _ = field.onKey(.redo) }

    private func target(at p: CGPoint) -> String? {
        guard textStorage.length > 0 else { return nil }
        let g = layoutManager.glyphIndex(for: p, in: textContainer)
        guard layoutManager.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: textContainer).insetBy(dx: -4, dy: -4).contains(p) else { return nil }
        return textStorage.attribute(.notedTarget, at: layoutManager.characterIndexForGlyph(at: g), effectiveRange: nil) as? String
    }
    /// 未在编辑时,点链接是打开它;正在编辑时,点链接是移动光标。
    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        let link = !isFirstResponder && target(at: g.location(in: self)) != nil
        if let t = g as? UITapGestureRecognizer, t.delegate === self { return link }
        return !(link && g is UITapGestureRecognizer) && super.gestureRecognizerShouldBegin(g)
    }
    @objc private func tapped(_ g: UITapGestureRecognizer) { if let t = target(at: g.location(in: self)) { field.onOpen(t) } }

    override func canPerformAction(_ a: Selector, withSender s: Any?) -> Bool {
        a == #selector(paste(_:)) && UIPasteboard.general.hasImages ? true : super.canPerformAction(a, withSender: s)
    }
    override func paste(_ sender: Any?) {
        if !UIPasteboard.general.hasStrings, let d = UIPasteboard.general.image?.pngData() { field.onFiles([("图片.png", d)]) } else { super.paste(sender) }
    }

    func wrapSelection(_ mark: String) {
        let (s, r) = EditorModel.wrap(text, selectedRange, mark)
        replaceAll(s, r)
    }
    func linkSelection() {
        let r = selectedRange, t = (text as NSString).substring(with: r)
        replaceAll((text as NSString).replacingCharacters(in: r, with: "[\(t)]()"), NSRange(location: r.location + t.utf16.count + 3, length: 0))
    }
    func insertAtCaret(_ s: String) { insertText(s) }
    private func replaceAll(_ s: String, _ r: NSRange) {
        text = s
        selectedRange = r
        styled = nil
        restyle()
        field.onChange(s, r.location)
    }
}

extension MarkdownField: UIViewRepresentable {
    func makeUIView(context: Context) -> FieldView {
        let v = FieldView.make()
        v.field = self
        v.overrideUserInterfaceStyle = .light  // 纸永远是白的
        v.text = text
        v.accessibilityLabel = label
        v.restyle(force: true)
        return v
    }
    func updateUIView(_ v: FieldView, context: Context) {
        v.field = self
        if v.text != text, v.markedTextRange == nil {
            let r = v.selectedRange
            v.text = text
            v.selectedRange = NSRange(location: min(r.location, text.utf16.count), length: 0)
        }
        v.restyle()
        if let c = caret, c.token != v.lastCaret, focused {
            v.lastCaret = c.token
            DispatchQueue.main.async {
                v.becomeFirstResponder()
                v.selectedRange = NSRange(location: min(c.offset, v.text.utf16.count), length: 0)
            }
        }
    }
    func sizeThatFits(_ p: ProposedViewSize, uiView: FieldView, context: Context) -> CGSize? {
        guard let w = p.width, w > 0, w.isFinite else { return nil }
        return CGSize(width: w, height: ceil(uiView.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude)).height))
    }
}
#endif

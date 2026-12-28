import SwiftUI

/// Mac 上的编辑区。
final class NoteView: NSTextView {
    private(set) var engine: NoteEngine!
    private weak var editor: EditorModel?
    private var wasBlank = false
    private var applying = false
    private var passing = false
    private let date = NSTextField(labelWithString: "")

    static func make(_ e: EditorModel) -> NoteView {
        let st = NSTextStorage(), lm = NoteLayout(), c = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        st.addLayoutManager(lm)
        lm.addTextContainer(c)
        c.widthTracksTextView = true
        c.lineFragmentPadding = 0
        let v = NoteView(frame: .zero, textContainer: c)
        v.keep = st
        v.engine = NoteEngine(e, v)
        v.editor = e
        v.isRichText = false
        v.allowsUndo = true
        v.usesFindBar = true
        v.isIncrementalSearchingEnabled = true
        v.isVerticallyResizable = true
        v.autoresizingMask = .width
        v.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        v.textContainerInset = NSSize(width: 24, height: 34)
        v.backgroundColor = Look.paper
        v.insertionPointColor = Look.accent
        v.isAutomaticQuoteSubstitutionEnabled = false
        v.isAutomaticDashSubstitutionEnabled = false
        v.isAutomaticTextReplacementEnabled = false
        v.setAccessibilityLabel("笔记内容")
        v.date.font = .systemFont(ofSize: 11)
        v.date.textColor = .secondaryLabelColor
        v.date.alignment = .center
        v.addSubview(v.date)
        v.string = e.text
        v.engine.refresh(force: true)
        v.undoManager?.removeAllActions()
        return v
    }
    private var keep: NSTextStorage?

    // MARK: 供共用部分使用

    var storage: NSTextStorage? { textStorage }
    var notes: NoteLayout? { layoutManager as? NoteLayout }
    var container: NSTextContainer { textContainer! }
    var containerOrigin: CGPoint { textContainerOrigin }
    var contentWidth: CGFloat { max(60, container.size.width) }
    var selection: NSRange { selectedRange() }
    var plain: String { string }
    var isEditingText: Bool { window?.firstResponder === self && isEditable }
    func setTyping(_ a: [NSAttributedString.Key: Any]) { typingAttributes = a }
    func redraw() { needsDisplay = true; needsLayout = true }
    func revealCaret() { scrollRangeToVisible(selectedRange()) }
    func select(_ r: NSRange) { setSelectedRange(r); scrollRangeToVisible(r) }
    func host<V: View>(_ v: V) -> NSView {
        let h = NSHostingView(rootView: AnyView(v.environment(editor!.app)))
        h.sizingOptions = []
        addSubview(h)
        return h
    }
    func substitute(_ r: NSRange, _ s: String) {
        breakUndoCoalescing()
        applying = true
        defer { applying = false }
        guard shouldChangeText(in: r, replacementString: s) else { return }
        textStorage?.replaceCharacters(in: r, with: s)
        didChangeText()
    }
    func setDate(_ s: String) { date.stringValue = s; needsLayout = true }
    func settleCaret() { let r = selection; if r.length == 0 { setSelectedRange(NSRange(location: engine.settle(r.location, from: r.location), length: 0)) } }

    /// 新笔记从标题开始写。
    func focusNow() { window?.makeFirstResponder(self); setSelectedRange(NSRange(location: 0, length: 0)) }
    func find() {
        let i = NSMenuItem()
        i.tag = NSTextFinder.Action.showFindInterface.rawValue
        window?.makeFirstResponder(self)
        performTextFinderAction(i)
    }

    override func layout() {
        super.layout()
        date.frame = NSRect(x: 0, y: 10, width: bounds.width, height: 16)
        engine.placeSlots()
    }
    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        needsLayout = true
    }

    // MARK: 改动

    /// 听写和辅助功能换行时不经过回车键,也要按同样的规则走。
    override func insertText(_ s: Any, replacementRange r: NSRange) {
        if r.location == NSNotFound, !hasMarkedText(), (s as? String ?? (s as? NSAttributedString)?.string) == "\n" { return doCommand(by: #selector(insertNewline(_:))) }
        super.insertText(s, replacementRange: r)
    }

    override func shouldChangeText(in r: NSRange, replacementString s: String?) -> Bool {
        guard super.shouldChangeText(in: r, replacementString: s) else { return false }
        if let s {
            if !hasMarkedText() { wasBlank = engine.outline.blank(engine.outline.line(r.location)) }
            engine.willChange(r, by: s.utf16.count - r.length)
        }
        return true
    }

    override func didChangeText() {
        super.didChangeText()
        guard !hasMarkedText(), let engine else { return }
        let history = undoManager?.isUndoing == true || undoManager?.isRedoing == true
        engine.refresh()
        if !applying, !history, let t = state.tidied(wasBlank: wasBlank) { return apply(t) }
        editor?.changed(string)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        // 文字刚变、结构还没跟上时,交给 didChangeText 之后处理。
        guard let engine, !hasMarkedText(), !applying, !passing, engine.outline.text.length == textStorage?.length else { return super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting) }
        var new = ranges
        if ranges.count == 1, let r = ranges.first?.rangeValue, r.length == 0 {
            new = [NSValue(range: NSRange(location: engine.settle(r.location, from: selectedRange().location), length: 0))]
        }
        super.setSelectedRanges(new, affinity: affinity, stillSelecting: stillSelecting)
        if !stillSelecting { selectionMoved() }
    }
    private func selectionMoved() {
        if isEditable { engine.refresh() }
        engine.markSelection()
        editor?.moved(state)
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { DispatchQueue.main.async { [weak self] in self?.selectionMoved(); self?.editor?.editing = true } }
        return ok
    }
    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { DispatchQueue.main.async { [weak self] in self?.engine.refresh(); self?.editor?.editing = false; self?.editor?.commit() } }
        return ok
    }

    override func doCommand(by sel: Selector) {
        guard isEditable, !hasMarkedText() else { return super.doCommand(by: sel) }
        let s = state, o = engine.outline, shift = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
        let start = o.contentStart(o.line(s.sel.location))
        var done: TextState?
        switch sel {
        case #selector(insertNewline(_:)): done = shift ? s.softBreak() : s.enter()
        case #selector(insertLineBreak(_:)), #selector(insertNewlineIgnoringFieldEditor(_:)): done = s.softBreak()
        case #selector(deleteBackward(_:)), #selector(deleteWordBackward(_:)): done = s.backspace()
        case #selector(deleteToBeginningOfLine(_:)):
            done = s.backspace()
            if done == nil, s.sel.length == 0, s.sel.location > start { var t = s; t.replace(NSRange(location: start, length: s.sel.location - start), "", caret: start); done = t }
        case #selector(deleteForward(_:)): done = s.forwardDelete()
        case #selector(insertTab(_:)), #selector(insertBacktab(_:)):
            if o.piece(at: s.sel.location)?.isList == true { return apply(s.indented(sel == #selector(insertTab(_:)) ? 1 : -1)) }
            if sel == #selector(insertBacktab(_:)) { return }
        case #selector(moveUp(_:)), #selector(moveDown(_:)):
            // 一直走到能停的那一行再落脚,中间的分段符和控件不打断水平位置。
            passing = true
            var last = -1
            repeat { last = selection.location; super.doCommand(by: sel) } while !engine.allows(selection.location) && selection.location != last
            passing = false
            return setSelectedRange(NSRange(location: engine.settle(selection.location, from: s.sel.location), length: 0))
        case #selector(moveToBeginningOfLine(_:)), #selector(moveToLeftEndOfLine(_:)), #selector(moveToBeginningOfParagraph(_:)):
            if s.sel.length == 0, s.sel.location == start { return }
        case #selector(cancelOperation(_:)): return
        default: break
        }
        if let done { apply(done) } else { super.doCommand(by: sel) }
    }

    // MARK: 鼠标

    override func mouseDown(with e: NSEvent) {
        let v = convert(e.locationInWindow, from: nil), p = CGPoint(x: v.x - textContainerOrigin.x, y: v.y - textContainerOrigin.y)
        if e.clickCount == 1, !e.modifierFlags.contains(.shift) {
            switch engine.hit(p) {
            case .check(let l) where isEditable: return apply(state.toggledCheck(at: l))
            case .fold(let l): return engine.toggleFold(l)
            case .link(let t): return editor!.open(t)
            case .widget(let i) where isEditable:
                window?.makeFirstResponder(self)
                return setSelectedRange(engine.outline.pieces[i].range)
            default: break
            }
            // 点在最后一个控件下面的空白处,另起一段。
            if isEditable, let last = engine.outline.pieces.last, last.isWidget, p.y > (layoutManager?.usedRect(for: container).maxY ?? 0), last.range.upperBound >= engine.outline.text.length - 1 {
                window?.makeFirstResponder(self)
                return apply(state.newParagraph(after: last.range.upperBound))
            }
        }
        super.mouseDown(with: e)
    }

    // MARK: 粘贴与拖放

    private func files(_ pb: NSPasteboard) -> [(String, Data)] {
        var out: [(String, Data)] = []
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            out = urls.compactMap { u in (try? Data(contentsOf: u)).map { (u.lastPathComponent, $0) } }
        }
        if out.isEmpty, pb.string(forType: .string) == nil {
            if let d = pb.data(forType: .png) { out = [("图片.png", d)] } else if let d = pb.data(forType: .tiff), let png = NSBitmapImageRep(data: d)?.representation(using: .png, properties: [:]) { out = [("图片.png", png)] }
        }
        return out
    }
    override func paste(_ sender: Any?) {
        let f = files(.general)
        if f.isEmpty { pasteAsPlainText(sender) } else { editor?.attach(f) }
    }
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { super.acceptableDragTypes + [.fileURL, .png, .tiff] }
    override func performDragOperation(_ info: any NSDraggingInfo) -> Bool {
        let f = files(info.draggingPasteboard)
        guard isEditable, !f.isEmpty else { return super.performDragOperation(info) }
        setSelectedRange(NSRange(location: characterIndexForInsertion(at: convert(info.draggingLocation, from: nil)), length: 0))
        editor?.attach(f)
        return true
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); redraw() }
}

struct NoteEditor: NSViewRepresentable {
    var editor: EditorModel
    var readOnly: Bool
    var date: String
    func makeNSView(context: Context) -> NSScrollView {
        let s = NSScrollView(), v = NoteView.make(editor)
        s.hasVerticalScroller = true
        s.autohidesScrollers = true
        s.backgroundColor = Look.paper
        s.documentView = v
        editor.view = v
        return s
    }
    func updateNSView(_ s: NSScrollView, context: Context) {
        guard let v = s.documentView as? NoteView else { return }
        v.minSize = NSSize(width: 0, height: s.contentSize.height)
        if v.isEditable == readOnly { v.isEditable = !readOnly }
        v.setDate(date)
    }
}

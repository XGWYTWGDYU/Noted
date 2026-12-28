import SwiftUI

/// iPhone 与 iPad 上的编辑区。
final class NoteView: UITextView, UITextViewDelegate, UIGestureRecognizerDelegate {
    private(set) var engine: NoteEngine!
    private weak var editor: EditorModel?
    private var keep: NSTextStorage?
    private var wasBlank = false
    private var applying = false
    private var settling = false
    private let date = UILabel()
    /// 正文末尾的留白。光标在最后一行时系统会连它一起滚出来,太大就会滚过头。
    private static let tail: CGFloat = 24
    /// 替换掉键盘的格式面板。
    private var panel: UIView?
    private var bar: UIView?

    static func make(_ e: EditorModel) -> NoteView {
        let st = NSTextStorage(), lm = NoteLayout(), c = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        st.addLayoutManager(lm)
        lm.addTextContainer(c)
        c.widthTracksTextView = true
        c.lineFragmentPadding = 0
        let v = NoteView(frame: .zero, textContainer: c)
        v.keep = st
        v.engine = NoteEngine(e, v)
        v.editor = e
        v.delegate = v
        v.backgroundColor = Look.paper
        v.tintColor = Look.accent
        v.alwaysBounceVertical = true
        v.keyboardDismissMode = .interactive
        v.smartQuotesType = .no
        v.smartDashesType = .no
        v.isFindInteractionEnabled = true
        v.textContainerInset = UIEdgeInsets(top: 12, left: 24, bottom: tail, right: 24)
        v.accessibilityLabel = "笔记内容"
        v.date.font = .preferredFont(forTextStyle: .footnote)
        v.date.textColor = .secondaryLabel
        v.date.textAlignment = .center
        v.addSubview(v.date)
        let tap = UITapGestureRecognizer(target: v, action: #selector(tapped))
        tap.delegate = v
        v.addGestureRecognizer(tap)
        v.ownTap = tap
        for n in [UITextView.textDidBeginEditingNotification, UITextField.textDidBeginEditingNotification] {
            NotificationCenter.default.addObserver(v, selector: #selector(innerBegan), name: n, object: nil)
        }
        v.text = e.text
        v.engine.refresh(force: true)
        v.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (v: NoteView, _) in v.engine.refresh(force: true) }
        return v
    }

    // MARK: 供共用部分使用

    var storage: NSTextStorage? { textStorage }
    var notes: NoteLayout? { layoutManager as? NoteLayout }
    var container: NSTextContainer { textContainer }
    var containerOrigin: CGPoint { CGPoint(x: textContainerInset.left, y: textContainerInset.top) }
    var contentWidth: CGFloat { max(60, bounds.width - textContainerInset.left - textContainerInset.right) }
    var selection: NSRange { selectedRange }
    var plain: String { text ?? "" }
    var isEditingText: Bool { isFirstResponder }
    func setTyping(_ a: [NSAttributedString.Key: Any]) { typingAttributes = a }
    func redraw() { setNeedsDisplay(); setNeedsLayout() }
    /// 等新内容排好再滚,图片和表格的高度要下一轮才知道。
    func revealCaret() { DispatchQueue.main.async { [self] in scrollRangeToVisible(selectedRange) } }
    func select(_ r: NSRange) { selectedRange = r; if isFirstResponder { scrollRangeToVisible(r) } }
    func host<V: View>(_ v: V) -> UIView {
        let app = editor!.app
        let h = UIHostingConfiguration { v.environment(app) }.margins(.all, 0).makeContentView()
        h.backgroundColor = .clear
        addSubview(h)
        return h
    }
    /// 直接改文本存储并自己登记撤销。系统的 `replace(_:withText:)` 会套用智能标点,把 `---` 变成破折号。
    func substitute(_ r: NSRange, _ s: String) {
        guard r.upperBound <= textStorage.length else { return }
        let old = (plain as NSString).substring(with: r), before = selectedRange, new = NSRange(location: r.location, length: s.utf16.count)
        undoManager?.registerUndo(withTarget: self) { v in v.substitute(new, old); v.select(before) }
        applying = true
        engine.willChange(r, by: s.utf16.count - r.length)
        inputDelegate?.textWillChange(self)
        textStorage.replaceCharacters(in: r, with: s)
        inputDelegate?.textDidChange(self)
        func shift(_ p: Int) -> Int { p >= r.upperBound ? p + s.utf16.count - r.length : min(p, new.upperBound) }
        let a = shift(before.location), b = shift(before.upperBound)
        selectedRange = NSRange(location: a, length: max(0, b - a))
        applying = false
        engine.refresh()
        editor?.changed(plain)
    }
    func setDate(_ s: String) { if date.text != s { date.text = s } }
    func settleCaret() {
        guard selectedRange.length == 0, markedTextRange == nil else { return }
        let p = engine.settle(selectedRange.location, from: selectedRange.location)
        if p != selectedRange.location { selectedRange = NSRange(location: p, length: 0) }
    }

    /// 新笔记从标题开始写。
    func focusNow() { becomeFirstResponder(); selectedRange = NSRange(location: 0, length: 0) }
    func find() { findInteraction?.presentFindNavigator(showingReplace: false) }

    /// 让导航栏知道底下滚动的是谁,文字滑到状态栏下面时才会渐隐。
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        var r: UIResponder? = next
        while let x = r, !(x is UINavigationController) { (x as? UIViewController)?.setContentScrollView(self); r = x.next }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 和备忘录一样藏在标题上方,往下拉才看见。
        date.frame = CGRect(x: 0, y: -22, width: bounds.width, height: 20)
        date.alpha = min(1, max(0, (-contentOffset.y - adjustedContentInset.top) / 30))
        engine.placeSlots()
        if shownHeight != bounds.height { shownHeight = bounds.height; revealCell() }
    }

    private var shownHeight: CGFloat = 0
    /// 表格的单元格是另外的输入框,系统不会替我们把它滚到键盘上面。
    private func revealCell() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, editor?.inCell == true else { return }
            func active(_ v: UIView) -> UIView? { v.isFirstResponder ? v : v.subviews.lazy.compactMap(active).first }
            guard let cell = engine.slots.lazy.compactMap({ active($0.host) }).first else { return }
            scrollRectToVisible(cell.convert(cell.bounds, to: self).insetBy(dx: 0, dy: -28), animated: true)
        }
    }
    @objc private func innerBegan(_ n: Notification) {
        if let v = n.object as? UIView, v !== self, v.isDescendant(of: self) { revealCell() }
    }

    // MARK: 改动

    func textView(_ v: UITextView, shouldChangeTextIn r: NSRange, replacementText s: String) -> Bool {
        if markedTextRange == nil {
            wasBlank = engine.outline.blank(engine.outline.line(r.location))
            if s == "\n" {
                let now = TextState(plain, r)
                if let next = now.enter() { apply(next); return false }
            }
            if s == "\t" { if engine.outline.piece(at: r.location)?.isList == true { apply(state.indented(1)); return false }; return true }
        }
        engine.willChange(r, by: s.utf16.count - r.length)
        return true
    }
    func textViewDidChange(_ v: UITextView) {
        guard !applying, markedTextRange == nil else { return }
        engine.refresh()
        if undoManager?.isUndoing != true, undoManager?.isRedoing != true, let t = state.tidied(wasBlank: wasBlank) { return apply(t) }
        editor?.changed(plain)
    }
    private var before = 0
    func textViewDidChangeSelection(_ v: UITextView) {
        guard !applying, !settling, markedTextRange == nil, let engine else { return }
        if engine.outline.text.length != textStorage.length { return }  // 文字刚变,等 didChange
        if selectedRange.length == 0 {
            let p = engine.settle(selectedRange.location, from: before)
            if p != selectedRange.location { settling = true; selectedRange = NSRange(location: p, length: 0); settling = false }
        }
        before = selectedRange.location
        engine.refresh()
        engine.markSelection()
        editor?.moved(state)
    }
    func textViewDidBeginEditing(_ v: UITextView) {
        // 刚打开时光标由系统放在文末,没有经过校正。
        settleCaret()
        editor?.editing = true; engine.refresh(); editor?.moved(state)
    }
    func textViewDidEndEditing(_ v: UITextView) { showPanel(false); editor?.editing = false; engine.refresh(); editor?.commit() }

    override func deleteBackward() {
        if markedTextRange == nil, let s = state.backspace() { return apply(s) }
        super.deleteBackward()
    }
    override var keyCommands: [UIKeyCommand]? {
        let keys: [(String, UIKeyModifierFlags, Selector)] = [("\t", .shift, #selector(outdentKey)), ("b", .command, #selector(boldKey)), ("i", .command, #selector(italicKey)), ("\r", .shift, #selector(softKey))]
        return keys.map { k in
            let c = UIKeyCommand(input: k.0, modifierFlags: k.1, action: k.2)
            c.wantsPriorityOverSystemBehavior = true
            return c
        }
    }
    @objc private func outdentKey() { apply(state.indented(-1)) }
    @objc private func boldKey() { apply(state.wrapped(.bold)) }
    @objc private func italicKey() { apply(state.wrapped(.italic)) }
    @objc private func softKey() { apply(state.softBreak()) }

    override func canPerformAction(_ a: Selector, withSender s: Any?) -> Bool {
        a == #selector(paste(_:)) && isEditable && UIPasteboard.general.hasImages ? true : super.canPerformAction(a, withSender: s)
    }
    override func paste(_ sender: Any?) {
        if !UIPasteboard.general.hasStrings, let d = UIPasteboard.general.image?.pngData() { editor?.attach([("图片.png", d)]) } else { super.paste(sender) }
    }

    // MARK: 点按

    private func hit(_ g: UIGestureRecognizer) -> NoteEngine.Hit? {
        let p = g.location(in: self)
        return engine.hit(CGPoint(x: p.x - textContainerInset.left, y: p.y - textContainerInset.top))
    }
    /// 圆圈、折叠箭头和链接由自己处理,其余交给系统。正在编辑时点链接只是移动光标。
    private func mine(_ g: UIGestureRecognizer) -> Bool {
        switch hit(g) {
        case .check: isEditable
        case .fold: true
        case .link: !isFirstResponder
        case .widget: true
        case nil: false
        }
    }
    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if let t = g as? UITapGestureRecognizer {
            let own = mine(g)
            if t === ownTap { return own }
            if own { return false }
        }
        return super.gestureRecognizerShouldBegin(g)
    }
    private var ownTap: UITapGestureRecognizer?
    @objc private func tapped(_ g: UITapGestureRecognizer) {
        switch hit(g) {
        case .check(let l): UIImpactFeedbackGenerator(style: .light).impactOccurred(); apply(state.toggledCheck(at: l))
        case .fold(let l): engine.toggleFold(l)
        case .link(let t): editor?.open(t)
        default: break
        }
    }
    override func touchesEnded(_ t: Set<UITouch>, with e: UIEvent?) {
        super.touchesEnded(t, with: e)
        // 最后一块是图片或表格时,点它下面的空白处另起一段。
        guard isEditable, let y = t.first?.location(in: self).y, let last = engine.outline.pieces.last, last.isWidget, last.range.upperBound >= textStorage.length - 1,
              y > containerOrigin.y + layoutManager.usedRect(for: textContainer).maxY else { return }
        apply(state.newParagraph(after: last.range.upperBound))
    }

    /// 最近一次点在正文上(而不是控件上)的时间。
    private var touched: TimeInterval = 0
    override func hitTest(_ p: CGPoint, with e: UIEvent?) -> UIView? {
        let v = super.hitTest(p, with: e)
        if let v, !engine.slots.contains(where: { v.isDescendant(of: $0.host) }) { touched = ProcessInfo.processInfo.systemUptime }
        return v
    }
    /// 单元格之间换焦点时,系统会顺手把键盘交给外层的正文,接着打的字就串了行。编辑单元格期间,只有手指点到正文才接。
    override var canBecomeFirstResponder: Bool {
        if editor?.inCell == true, ProcessInfo.processInfo.systemUptime - touched > 1 { return false }
        return super.canBecomeFirstResponder
    }

    // MARK: 键盘上方的工具条与格式面板

    override var inputAccessoryView: UIView? {
        get {
            // 只在窄屏出现;宽屏的工具都在顶栏。
            guard traitCollection.horizontalSizeClass == .compact, isEditable, let editor else { return nil }
            if panel != nil { return nil }
            if bar == nil {
                let h = UIHostingController(rootView: KeyboardBar(editor: editor).environment(editor.app))
                h.view.backgroundColor = .clear
                h.view.frame = CGRect(x: 0, y: 0, width: 320, height: 58)
                h.view.autoresizingMask = .flexibleWidth
                h.safeAreaRegions = []
                bar = h.view
                barOwner = h
            }
            return bar
        }
        set {}
    }
    private var barOwner: UIViewController?
    private var panelOwner: UIViewController?
    override var inputView: UIView? { get { panel } set {} }

    func showPanel(_ on: Bool) {
        guard on != (panel != nil), let editor else { return }
        if on {
            let h = UIHostingController(rootView: FormatPanel(editor: editor, close: { [weak self] in self?.showPanel(false) }))
            h.view.backgroundColor = .clear
            let box = UIInputView(frame: CGRect(x: 0, y: 0, width: 320, height: 292), inputViewStyle: .keyboard)
            box.allowsSelfSizing = false
            h.view.frame = box.bounds
            h.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            box.addSubview(h.view)
            panel = box
            panelOwner = h
        } else { panel = nil; panelOwner = nil }
        if isFirstResponder { reloadInputViews() }
    }
}

struct NoteEditor: UIViewRepresentable {
    var editor: EditorModel
    var readOnly: Bool
    var date: String
    func makeUIView(context: Context) -> NoteView {
        let v = NoteView.make(editor)
        editor.view = v
        return v
    }
    func updateUIView(_ v: NoteView, context: Context) {
        if v.isEditable == readOnly { v.isEditable = !readOnly }
        v.setDate(date)
    }
}

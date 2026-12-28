import XCTest

/// 编辑规则:都是纯函数。`|` 标出光标,两个 `|` 标出选区;第一行是标题。
@MainActor
final class EditingTests: XCTestCase {
    private func state(_ s: String) -> TextState {
        let p = s.components(separatedBy: "|")
        let a = p[0].utf16.count
        return TextState(p.joined(), NSRange(location: a, length: p.count > 2 ? p[1].utf16.count : 0))
    }
    private func show(_ s: TextState?) -> String {
        guard let s else { return "nil" }
        let t = NSMutableString(string: s.text)
        if s.sel.length > 0 { t.insert("|", at: s.sel.upperBound) }
        t.insert("|", at: s.sel.location)
        return t as String
    }
    private func check(_ from: String, _ to: String, line: UInt = #line, _ f: (TextState) -> TextState?) {
        XCTAssertEqual(show(f(state(from))), to, line: line)
    }

    func testEnter() {
        check("标题|", "标题\n|") { $0.enter() }
        check("t\n你好|世界", "t\n你好\n\n|世界") { $0.enter() }
        check("t\n甲|\n\n乙", "t\n甲\n\n|\n乙") { $0.enter() }
        check("t\n- 甲|", "t\n- 甲\n- |") { $0.enter() }
        check("t\n+ 甲|", "t\n+ 甲\n+ |") { $0.enter() }
        check("t\n- [x] 甲|", "t\n- [x] 甲\n- [ ] |") { $0.enter() }
        check("t\n1. a|\n2. b", "t\n1. a\n2. |\n3. b") { $0.enter() }
        check("t\n> 甲|", "t\n> 甲\n> |") { $0.enter() }
        check("t\n## 甲|", "t\n## 甲\n\n|") { $0.enter() }
        check("t\n```\nx|\n```", "t\n```\nx\n|\n```") { $0.enter() }
    }
    func testEnterOnEmptyItemLeavesTheList() {
        check("t\n- 甲\n- |", "t\n- 甲\n\n|") { $0.enter() }
        check("t\n- 甲\n  - |", "t\n- 甲\n- |") { $0.enter() }
    }
    func testSoftBreak() {
        check("t\n甲|乙", "t\n甲  \n|乙") { $0.softBreak() }
        check("t\n- 甲|", "t\n- 甲  \n  |") { $0.softBreak() }
    }
    func testBackspace() {
        check("t\n你好\n\n|世界", "t\n你好|世界") { $0.backspace() }
        check("t\n## |标题", "t\n|标题") { $0.backspace() }
        check("t\n- 甲\n- |乙", "t\n- 甲\n\n|乙") { $0.backspace() }
        check("t\n你|好", "nil") { $0.backspace() }
        check("t\n---\n\n|甲", "t\n|---|\n\n甲") { $0.backspace() }
    }
    func testForwardDelete() {
        check("t\n甲|\n\n乙", "t\n甲|乙") { $0.forwardDelete() }
        check("t\n- 甲|\n- 乙", "t\n- 甲|乙") { $0.forwardDelete() }
    }
    func testTypingNextToAParagraphStaysSeparate() {
        check("t\n甲\n\n新|\n乙", "t\n甲\n\n新|\n\n乙") { $0.tidied(wasBlank: true) }
        check("t\n```|", "t\n```\n|\n```") { $0.tidied(wasBlank: false) }
    }
    func testStyles() {
        for s in Style.allCases where s != .body && s != .mono {
            check("t\n文|字", "t\n\(s.marker)文|字") { $0.styled(s) }
            check("t\n\(s.marker)文|字", "t\n文|字") { $0.toggled(s) }
        }
        check("t\n文|字", "t\n```\n文|字\n```") { $0.styled(.mono) }
        check("t\n```\n文|字\n```", "t\n文|字") { $0.toggled(.mono) }
        check("t\n|甲\n\n乙|", "t\n- |甲\n- 乙|") { $0.styled(.bullet) }
        check("t\n- |甲\n- 乙|", "t\n1. |甲\n2. 乙|") { $0.styled(.number) }
        XCTAssertEqual(state("标|题\n正文").styled(.heading).text, "标题\n正文")
    }
    func testIndent() {
        check("t\n- 甲\n- 乙|", "t\n- 甲\n  - 乙|") { $0.indented(1) }
        check("t\n- 甲\n  - 乙|", "t\n- 甲\n  - 乙|") { $0.indented(1) }
        check("t\n- 甲\n  - 乙|\n    - 丙", "t\n- 甲\n- 乙|\n  - 丙") { $0.indented(-1) }
        check("t\n1. 甲\n2. 乙|\n3. 丙", "t\n1. 甲\n   1. 乙|\n2. 丙") { $0.indented(1) }
    }
    func testMoveAndCheck() {
        check("t\n甲\n\n乙|", "t\n乙|\n\n甲") { $0.moved(-1) }
        check("t\n1. 甲|\n2. 乙", "t\n1. 乙\n2. 甲|") { $0.moved(1) }
        XCTAssertEqual(state("t\n- [ ] 甲|").toggledCheck(at: 3).text, "t\n- [x] 甲")
        XCTAssertEqual(state("t\n- [x] 甲|").toggledCheck(at: 3).text, "t\n- [ ] 甲")
    }
    func testInline() {
        check("t\n你好|世界|", "t\n你好**|世界|**") { $0.wrapped(.bold) }
        check("t\n你好**|世界|**", "t\n你好|世界|") { $0.wrapped(.bold) }
        check("t\n|- 甲\n- 乙|", "t\n- **|甲**\n- **乙|**") { $0.wrapped(.bold) }
        XCTAssertTrue(state("t\n==甲|乙==").has(.highlight))
    }
    func testInsertingBlocks() {
        XCTAssertEqual(state("t|").inserting(["---"]).text, "t\n---\n\n")
        XCTAssertEqual(state("t\n甲|\n\n乙").inserting(["---"]).text, "t\n甲\n\n---\n\n\n乙")
        XCTAssertEqual(state("t\n甲\n\n|").inserting(["---"]).text, "t\n甲\n\n---\n\n")
    }

    /// 随机操作之后,光标都要停在能停的地方,标题行也不会被吃掉。
    func testRandomEditsKeepTheCaretInPlace() {
        var g = Seeded(7)
        let starts = ["t\n- 甲\n  - 乙\n    续\n\n段\n\n---\n\n> 引\n> 用\n\n```\nx\n```\n\n1. 一\n2. 二", "t\n![](assets/a.png)\n\n甲  \n乙\n\n\n\n| a |\n| --- |\n| b |\n\n# 标", "", "t"]
        for start in starts {
            for _ in 0..<200 {
                var s = TextState(start, at: 0)
                for _ in 0..<12 {
                    let o = s.outline, bad = o.forbidden()
                    let free = (0...o.text.length).filter { p in !bad.contains { NSLocationInRange(p, $0) } }
                    s.sel = NSRange(location: free.randomElement(using: &g) ?? 0, length: 0)
                    let before = s
                    let blank = o.blank(o.line(s.sel.location))
                    switch Int.random(in: 0..<9, using: &g) {
                    case 0: s = s.enter() ?? s
                    case 1: s = s.backspace() ?? s
                    case 2: s = s.forwardDelete() ?? s
                    case 3: s = s.styled(Style.allCases.randomElement(using: &g)!)
                    case 4: s = s.indented(Bool.random(using: &g) ? 1 : -1)
                    case 5: s = s.moved(Bool.random(using: &g) ? 1 : -1)
                    case 6: s = s.softBreak() ?? s
                    case 7: s = s.inserting(["---"])
                    default: s.replace(s.sel, "字", caret: s.sel.location + 1); s = s.tidied(wasBlank: blank) ?? s
                    }
                    let n = s.outline
                    XCTAssertLessThanOrEqual(s.sel.upperBound, n.text.length, show(before))
                    if s.sel.length == 0, n.forbidden().contains(where: { NSLocationInRange(s.sel.location, $0) }) { XCTFail("光标停在隐藏处:\n\(show(before))\n→\n\(show(s))"); return }
                }
            }
        }
    }
}

private struct Seeded: RandomNumberGenerator {
    var x: UInt64
    init(_ s: UInt64) { x = s }
    mutating func next() -> UInt64 { x &+= 0x9E3779B97F4A7C15; var z = x; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) }
}

/// 真实的文字视图与资料库一起跑。
@MainActor
final class EditorTests: XCTestCase {
    private var app: AppModel!
    private var home: URL!
    private var window: NSWindow!

    override func setUp() async throws {
        home = FileManager.default.temporaryDirectory.appending(path: "noted-test-\(UUID().uuidString)")
        setenv("NOTED_HOME", home.path, 1)
        app = try AppModel()
        app.core.syncStop()
    }
    override func tearDown() async throws {
        window = nil
        app = nil
        try? FileManager.default.removeItem(at: home)
    }

    private func editor(_ body: String, title: String = "t") throws -> (EditorModel, NoteView) {
        let e = EditorModel(try { let id = try app.core.createDoc(title: title, body: body, folder: nil); app.reload(); return id }(), app)
        let v = NoteView.make(e)
        v.frame = NSRect(x: 0, y: 0, width: 600, height: 500)
        window = NSWindow(contentRect: v.frame, styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(v)
        window.makeFirstResponder(v)
        e.view = v
        return (e, v)
    }
    private func type(_ v: NoteView, _ s: String) {
        for c in s { if c == "\n" { v.doCommand(by: #selector(NSResponder.insertNewline(_:))) } else { v.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0)) } }
    }

    func testOpeningAndSavingChangesNothing() throws {
        let body = "# 一\n正文\n\n\n- a\n  续行\n    - 深层\n\n> [!TIP]\n> x\n\n```js\nlet a\n```\n\n| a |\n| --- |\n| b |"
        let (e, v) = try editor(body)
        XCTAssertEqual(v.string, "t\n" + body)
        e.commit()
        XCTAssertEqual(try app.core.body(id: e.docID), body)
    }

    func testTypingANoteFromScratch() throws {
        let (e, v) = try editor("", title: "")
        v.setSelectedRange(NSRange(location: 0, length: 0))
        type(v, "购物\n今天要买:\n- 牛奶\n鸡蛋\n\n完")
        XCTAssertEqual(v.string, "购物\n今天要买:\n\n- 牛奶\n- 鸡蛋\n\n完")
        e.commit()
        XCTAssertEqual(app.byID[e.docID]?.meta.title, "购物")
        XCTAssertEqual(try app.core.body(id: e.docID), "今天要买:\n\n- 牛奶\n- 鸡蛋\n\n完")
    }

    func testUndoRestoresTextExactly() throws {
        let (e, v) = try editor("你好世界")
        v.setSelectedRange(NSRange(location: 4, length: 0))
        e.toggle(.bullet)
        XCTAssertEqual(v.string, "t\n- 你好世界")
        v.undoManager?.undo()
        XCTAssertEqual(v.string, "t\n你好世界")
        v.undoManager?.redo()
        XCTAssertEqual(v.string, "t\n- 你好世界")
    }

    func testCaretNeverEntersHiddenSyntax() throws {
        let (_, v) = try editor("- 甲\n\n乙")
        v.setSelectedRange(NSRange(location: 2, length: 0))
        XCTAssertEqual(v.selectedRange().location, 4)
        v.setSelectedRange(NSRange(location: 5, length: 0))
        v.doCommand(by: #selector(NSResponder.moveRight(_:)))
        XCTAssertEqual(v.selectedRange().location, 7)
        v.doCommand(by: #selector(NSResponder.moveLeft(_:)))
        XCTAssertEqual(v.selectedRange().location, 5)
    }

    func testIncomingChangesMergeWithUnsavedTyping() throws {
        let (e, v) = try editor("一\n\n二")
        v.setSelectedRange(NSRange(location: 3, length: 0))
        type(v, "改")
        _ = try app.core.saveBody(id: e.docID, base: "一\n\n二", body: "一\n\n二同步")
        e.absorb()
        XCTAssertEqual(v.string, "t\n一改\n\n二同步")
        XCTAssertEqual(try app.core.body(id: e.docID), "一改\n\n二同步")
        XCTAssertEqual(v.selectedRange().location, 4)
    }

    func testRewritingAWidgetIsLiteralAndUndoable() throws {
        let table = "| a |\n| --- |\n| b |"
        let (e, v) = try editor("甲\n\n" + table + "\n\n乙")
        let box = try XCTUnwrap(v.engine.slots.first?.box)
        e.replace(box, "| a |\n| --- |\n| \"b\" -- c |")
        XCTAssertEqual(v.string, "t\n甲\n\n| a |\n| --- |\n| \"b\" -- c |\n\n乙")
        XCTAssertTrue(v.engine.slots.first?.box === box, "改动后仍是同一个控件")
        v.undoManager?.undo()
        XCTAssertEqual(v.string, "t\n甲\n\n" + table + "\n\n乙")
    }

    func testEmptyFreshNoteIsDiscarded() throws {
        let a = try XCTUnwrap(app.newDoc()), b = try XCTUnwrap(app.newDoc())
        app.change { try app.core.rename(id: b, title: "留下") }
        app.discardIfEmpty(a); app.discardIfEmpty(b)
        XCTAssertNil(app.byID[a])
        XCTAssertNotNil(app.byID[b])
    }

    func testGroupsAndContentFilters() throws {
        let a = try app.core.createDoc(title: "清单", body: "- [ ] x", folder: nil)
        let b = try app.core.createDoc(title: "表", body: "| a |\n| --- |\n| b |", folder: nil)
        app.reload()
        XCTAssertEqual(app.list(.kind(.checklist)).map(\.id), [a])
        XCTAssertEqual(app.list(.kind(.table)).map(\.id), [b])
        app.edit(a) { $0.favorite = true }
        let g = app.groups(app.list(.all), sort: .modified, ascending: false, byDate: true)
        XCTAssertEqual(g.map(\.id), ["置顶", "今天"])
        XCTAssertEqual(g[0].docs.map(\.id), [a])
    }

    func testThumbnailIsDrawn() throws {
        let id = try app.core.createDoc(title: "图", body: "- [x] 甲\n\n> 乙", folder: nil)
        app.reload()
        let img = try XCTUnwrap(Thumbnail.image(try XCTUnwrap(app.byID[id]), app, dark: false))
        XCTAssertEqual(img.width, 880)
    }

    func testSketchRoundTrip() throws {
        var s = Sketch()
        s.strokes = [.init(points: [CGPoint(x: 1, y: 2.5), CGPoint(x: 30, y: 40)], color: "#0A84C9", width: 5)]
        let url = home.appending(path: "w.svg")
        try s.svg.write(to: url, atomically: true, encoding: .utf8)
        let back = Sketch(url: url)
        XCTAssertEqual(back.strokes.map(\.points), s.strokes.map(\.points))
        XCTAssertEqual(back.strokes[0].color, "#0A84C9")
    }
}

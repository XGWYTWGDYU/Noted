import XCTest

@MainActor
final class EditorTests: XCTestCase {
    private var app: AppModel!
    private var home: URL!

    override func setUp() async throws {
        home = FileManager.default.temporaryDirectory.appending(path: "noted-test-\(UUID().uuidString)")
        setenv("NOTED_HOME", home.path, 1)
        app = try AppModel()
        app.core.syncStop()
    }
    override func tearDown() async throws {
        app = nil
        try? FileManager.default.removeItem(at: home)
    }

    private func editor(_ body: String) throws -> EditorModel { EditorModel(try app.core.createDoc(title: "t", body: body, folder: nil), app) }
    private func type(_ e: EditorModel, _ i: Int, _ s: String) { e.type(e.blocks[i].id, s, caret: s.utf16.count) }

    func testOpeningAndSavingChangesNothing() throws {
        let body = "# 一\n正文\n\n\n- a\n  续行\n    - 深层\n\n> [!TIP]\n> x\n\n```js\nlet a\n```\n\n| a |\n| --- |\n| b |"
        let e = try editor(body)
        XCTAssertEqual(e.markdown, body)
        e.touch(); e.save()
        XCTAssertEqual(try app.core.body(id: e.docID), body)
    }

    func testMarkdownShortcutsAndLists() throws {
        let e = try editor("")
        type(e, 0, "- ")
        XCTAssertEqual(e.blocks[0].info.kind, .bullet)
        XCTAssertEqual(e.caret?.offset, 0)
        type(e, 0, "甲")
        e.enter(e.blocks[0].id, at: 1)
        type(e, 1, "乙")
        e.indent([e.blocks[1].id], 1)
        XCTAssertEqual(e.markdown, "- 甲\n  - 乙")
        e.indent([e.blocks[1].id], 1)
        XCTAssertEqual(e.markdown, "- 甲\n  - 乙", "不能比上一项深两级")
        e.enter(e.blocks[1].id, at: 1)
        XCTAssertEqual(e.blocks[2].info.level, 1)
        e.enter(e.blocks[2].id, at: 0)
        XCTAssertEqual(e.blocks[2].info.level, 0)
        e.enter(e.blocks[2].id, at: 0)
        XCTAssertEqual(e.blocks[2].info.kind, .paragraph)
        type(e, 2, "尾")
        XCTAssertEqual(e.markdown, "- 甲\n  - 乙\n\n尾")
    }

    func testOrderedListsRenumber() throws {
        let e = try editor("1. a\n2. b\n3. c")
        e.enter(e.blocks[0].id, at: 1)
        type(e, 1, "新")
        XCTAssertEqual(e.markdown, "1. a\n2. 新\n3. b\n4. c")
        e.delete([e.blocks[0].id])
        XCTAssertEqual(e.markdown, "2. 新\n3. b\n4. c")
    }

    func testSplitMergeAndUndo() throws {
        let e = try editor("你好世界")
        e.enter(e.blocks[0].id, at: 2)
        XCTAssertEqual(e.markdown, "你好\n\n世界")
        e.backspace(e.blocks[1].id)
        XCTAssertEqual(e.markdown, "你好世界")
        XCTAssertEqual(e.caret?.offset, 2)
        e.undo(); XCTAssertEqual(e.markdown, "你好\n\n世界")
        e.undo(); XCTAssertEqual(e.markdown, "你好世界")
        e.redo(); XCTAssertEqual(e.markdown, "你好\n\n世界")
    }

    func testHeadingBackspaceKeepsText() throws {
        let e = try editor("## 标题")
        e.backspace(e.blocks[0].id)
        XCTAssertEqual(e.markdown, "标题")
    }

    func testPastingMarkdownSplitsIntoBlocks() throws {
        let e = try editor("")
        type(e, 0, "段落\n\n- a\n- b\n\n```\nx\n```")
        XCTAssertEqual(e.blocks.map(\.info.kind), [.paragraph, .bullet, .bullet, .code])
    }

    func testMultilineListItemsAndQuotes() throws {
        let e = try editor("- a\n\n> q")
        type(e, 0, "a\nb"); type(e, 1, "q\nr")
        XCTAssertEqual(e.markdown, "- a\n  b\n\n> q\n> r")
    }

    func testConvert() throws {
        let e = try editor("文字")
        for (p, md) in [("# ", "# 文字"), ("> [!TIP]\n> ", "> [!TIP]\n> 文字"), ("1. ", "1. 文字"), ("> ", "> 文字"), ("", "文字")] {
            e.convert([e.blocks[0].id], to: p)
            XCTAssertEqual(e.markdown, md)
        }
    }

    func testSlashAndPageMenus() throws {
        let e = try editor("")
        type(e, 0, "/biaoti")
        XCTAssertEqual(e.slash?.query, "biaoti")
        type(e, 0, "看 [[读")
        XCTAssertEqual(e.slash?.mode, .page)
        type(e, 0, "1/2")
        XCTAssertNil(e.slash)
        type(e, 0, "https://a.b/c")
        XCTAssertNil(e.slash)
    }

    func testCodeWithFencesInside() throws {
        let e = try editor("```md\nx\n```")
        e.setRaw(e.blocks[0].id, e.blocks[0].composed("```\ny\n```"))
        XCTAssertEqual(parseBlocks(body: e.markdown).count, 1)
        XCTAssertEqual(e.blocks[0].content, "```\ny\n```")
    }

    func testMoveFoldAndExtract() throws {
        let e = try editor("+ a\n  - b\n\n尾\n\n# 标题\n\n内容")
        e.folded = [e.blocks[0].id]
        XCTAssertEqual(e.visible.count, 4)
        e.move([e.blocks[2].id], by: -1)
        XCTAssertEqual(e.blocks.map(\.content), ["a", "尾", "b", "标题", "内容"])
        e.undo()
        e.extract([e.blocks[3].id, e.blocks[4].id], card: true)
        XCTAssertEqual(e.blocks.last?.raw, "![[标题]]")
        XCTAssertEqual(try app.core.body(id: XCTUnwrap(app.core.resolve(title: "标题"))), "内容")
    }

    func testIncomingChangesMergeWithUnsavedTyping() throws {
        let e = try editor("一\n\n二")
        type(e, 0, "一改")
        _ = try app.core.saveBody(id: e.docID, base: "一\n\n二", body: "一\n\n二同步")
        e.absorb()
        XCTAssertEqual(e.markdown, "一改\n\n二同步")
        XCTAssertEqual(try app.core.body(id: e.docID), "一改\n\n二同步")
    }

    func testFormatToggle() {
        let on = EditorModel.wrap("你好世界", NSRange(location: 2, length: 2), "**")
        XCTAssertEqual(on.0, "你好**世界**")
        XCTAssertEqual(EditorModel.wrap(on.0, on.1, "**").0, "你好世界")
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

import SwiftUI

/// 正在编辑的一篇笔记:负责载入、保存、吸收外来改动,并把工具栏的命令交给文字视图。
@MainActor @Observable
final class EditorModel {
    enum Sheet: Identifiable {
        case link(String), source(Block, NSRange?), board(NSRange?, String?), history
        var id: String { switch self { case .link: "link"; case .source: "source"; case .board: "board"; case .history: "history" } }
    }

    let docID: String
    let app: AppModel
    @ObservationIgnored weak var view: NoteView?
    /// 第一行是标题,其余是正文的 Markdown。
    @ObservationIgnored private(set) var text = ""
    var editing = false
    /// 光标在表格的单元格里。
    var inCell = false
    private(set) var style: Style = .title
    private(set) var inline: Set<Inline> = []
    var sheet: Sheet?
    var picker: AttachSource?
    /// 由编辑页接手的导航与预览。
    @ObservationIgnored var openDoc: (String) -> Void = { _ in }
    @ObservationIgnored var openTag: (String) -> Void = { _ in }
    var preview: URL?

    /// 编辑器起步时的正文,保存时用来合并期间同步进来的改动。
    @ObservationIgnored private var base = ""
    /// 资料库里的标题。核心会去掉不能用的字符,所以要与输入框里的分开记。
    @ObservationIgnored private var savedTitle = ""
    @ObservationIgnored private var typedTitle = ""
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var titleTask: Task<Void, Never>?

    init(_ id: String, _ app: AppModel) {
        docID = id
        self.app = app
        base = (try? app.core.body(id: id)) ?? ""
        savedTitle = app.byID[id]?.meta.title ?? ""
        typedTitle = savedTitle
        text = savedTitle + (base.isEmpty ? "" : "\n" + base)
    }

    var title: String { String(text.prefix { $0 != "\n" }) }
    var body: String { text.firstIndex(of: "\n").map { String(text[text.index(after: $0)...]) } ?? "" }

    // MARK: 保存与外来改动

    func changed(_ new: String) {
        if let view { moved(view.state) }
        guard new != text else { return }
        text = new
        if body != base { dirty = true }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { self?.save() }
        }
        guard title != typedTitle else { return }
        // 标题就是文件名,停下来一会儿再改名,不要每个字都改一次。
        titleTask?.cancel()
        titleTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            if !Task.isCancelled { self?.saveTitle() }
        }
    }

    private func saveTitle() {
        titleTask?.cancel()
        let t = title
        guard t != typedTitle else { return }
        typedTitle = t
        app.change { try app.core.rename(id: docID, title: t) }
        savedTitle = app.byID[docID]?.meta.title ?? savedTitle
    }

    func save() {
        saveTask?.cancel()
        guard dirty else { return }
        let now = body
        guard let result = app.attempt({ try app.core.saveBody(id: docID, base: base, body: now) }) else { return }
        dirty = false
        base = result
        if result != now { rewrite(title, result) }
    }

    /// 离开编辑时调用。
    func commit() { save(); saveTitle() }

    /// 资料库有变化时调用。本机刚写入的内容与 base 相同,不会触发重载。
    func absorb() {
        guard let now = try? app.core.body(id: docID) else { return }
        let t = app.byID[docID]?.meta.title ?? savedTitle
        if now != base { if dirty { save() } else { base = now; rewrite(title, now) } }
        // 标题在别处改了,而这里没有正在改。
        if t != savedTitle { savedTitle = t; if title == typedTitle { typedTitle = t; rewrite(t, body) } }
    }

    private func rewrite(_ title: String, _ body: String) {
        let new = title + (body.isEmpty && !text.contains("\n") ? "" : "\n" + body)
        guard new != text else { return }
        if let view {
            text = new
            var s = view.state
            // 光标留在原来那段文字上。
            let old = s.text as NSString, n = new as NSString
            var a = 0
            while a < min(old.length, n.length), old.character(at: a) == n.character(at: a) { a += 1 }
            let p = s.sel.location <= a ? s.sel.location : max(a, s.sel.location + n.length - old.length)
            s = TextState(new, NSRange(location: min(p, n.length), length: 0))
            view.apply(s)
        } else { text = new }
    }

    // MARK: 命令

    func moved(_ s: TextState) {
        let st = s.style(), i = Set(Inline.allCases.filter(s.has))
        if st != style { style = st }
        if i != inline { inline = i }
    }

    private func perform(_ f: (TextState) -> TextState?) {
        guard let view, view.isEditable else { return }
        view.apply(f(view.state))
        moved(view.state)
    }
    func toggle(_ s: Style) { perform { $0.toggled(s) } }
    func set(_ s: Style) { perform { $0.styled(s) } }
    func toggle(_ i: Inline) { perform { $0.wrapped(i) } }
    func indent(_ d: Int) { perform { $0.indented(d) } }
    func move(_ d: Int) { perform { $0.moved(d) } }
    func insert(_ md: [String]) { if !md.isEmpty { perform { $0.inserting(md) }; view?.revealCaret() } }
    func insertTable() { insert(["|  |  |\n| --- | --- |\n|  |  |"]) }

    func askLink() {
        guard let view else { return }
        sheet = .link((view.plain as NSString).substring(with: view.selection))
    }
    func link(_ label: String, to target: String) {
        let clean = label.filter { !"[]\n".contains($0) }
        perform { $0.linked(target.hasPrefix("[[") ? target : clean.isEmpty || clean == target ? target : "[\(clean)](\(target))") }
        view?.revealCaret()
    }

    /// 改写某一段源码,用于表格、公式、白板;选区保持原位。
    func replace(_ r: NSRange, _ md: String) {
        guard let view, view.isEditable, r.upperBound <= (view.plain as NSString).length, (view.plain as NSString).substring(with: r) != md else { return }
        view.substitute(r, md)
    }
    func replace(_ box: WidgetBox, _ md: String) { if let r = view?.engine.range(of: box) { replace(r, md) } }
    func remove(_ box: WidgetBox) {
        guard let view, let r = view.engine.range(of: box) else { return }
        view.apply(TextState(view.plain, r).backspace())
    }

    func attach(_ files: [(String, Data)]) {
        insert(files.compactMap { f in app.attempt { try app.core.addAsset(name: f.0, bytes: f.1) }.map { assetMarkdown(f.0, $0) } })
    }
    func attach(_ urls: [URL]) {
        attach(urls.compactMap { u in
            let scoped = u.startAccessingSecurityScopedResource()
            defer { if scoped { u.stopAccessingSecurityScopedResource() } }
            return app.attempt { try Data(contentsOf: u) }.map { (u.lastPathComponent, $0) }
        })
    }

    func open(_ t: String) {
        if t.hasPrefix("[[") {
            let name = String(t.dropFirst(2))
            commit()
            if app.core.resolve(title: name) == nil { app.change { try app.core.createPage(title: name, folder: app.byID[docID]?.meta.folder) } }
            if let d = app.core.resolve(title: name) { openDoc(d) }
        } else if t.hasPrefix("#") { openTag(String(t.dropFirst())) } else if t.hasPrefix("assets/") {
            if let u = app.assetURL(t) { preview = u } else { app.show("文件还没有同步到这台设备") }
        } else if let u = URL(string: t), let s = u.scheme?.lowercased() {
            // 笔记可能来自别处,只放行普通网页与邮件链接。
            if s == "noted", u.host() == "doc" { openDoc(u.lastPathComponent) } else if ["http", "https", "mailto", "tel"].contains(s) { openExternally(u) } else { app.show("为安全起见,没有打开这个链接") }
        }
    }
}

func assetMarkdown(_ name: String, _ path: String) -> String {
    let ext = (path as NSString).pathExtension.lowercased()
    let label = name.filter { !"[]\n".contains($0) }
    return ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp"].contains(ext) ? "![](\(path))" : "[\(label)](\(path))"
}

@MainActor func openExternally(_ url: URL) {
    #if os(macOS)
    NSWorkspace.shared.open(url)
    #else
    UIApplication.shared.open(url)
    #endif
}

import SwiftUI

@main
struct NotedApp: App {
    var body: some Scene {
        WindowGroup { Launch { MacRoot() } }
            .defaultSize(width: 1100, height: 720)
            .commands { NotedCommands() }
    }
}

struct MacRoot: View {
    @Environment(AppModel.self) private var app
    @State private var router = Router(.all)
    var body: some View {
        @Bindable var router = router
        SplitRoot()
            .modifier(Dialogs())
            .sheet(isPresented: $router.settings) {
                SettingsView().frame(width: 520, height: 520).environment(app).environment(router)
            }
            .fileImporter(isPresented: $router.importing, allowedContentTypes: importTypes, allowsMultipleSelection: true) { r in
                var folder: String?
                if case .folder(let id) = router.filter { folder = id }
                if case .success(let u) = r { importFiles(u, app, folder: folder) }
            }
            .environment(router)
            .frame(minWidth: 760, minHeight: 440)
            .focusedSceneValue(\.router, router)
            .focusedSceneValue(\.library, app)
            .onOpenURL { router.open($0, app) }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in app.attempt { _ = try app.core.rescan() } }
            .task {
                // 别的编辑器可能在后台改了 .md 文件,不必等窗口激活才发现。
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(10))
                    let core = app.core
                    _ = await Task.detached(priority: .utility) { try? core.rescan() }.value
                }
            }
    }
}

struct RouterKey: FocusedValueKey { typealias Value = Router }
struct LibraryKey: FocusedValueKey { typealias Value = AppModel }
extension FocusedValues {
    var router: Router? { get { self[RouterKey.self] } set { self[RouterKey.self] = newValue } }
    var library: AppModel? { get { self[LibraryKey.self] } set { self[LibraryKey.self] = newValue } }
}

struct NotedCommands: Commands {
    @FocusedValue(\.router) private var router
    @FocusedValue(\.library) private var app
    @FocusedValue(\.editor) private var editor
    private var options = ViewOptions()
    @AppStorage("counts") private var counts = true
    @AppStorage("zoom") private var zoom = 1.0

    private var doc: DocSummary? { router?.note.flatMap { app?.byID[$0] } }
    private func act(_ f: (String, AppModel) -> Void) { if let d = doc, let app { editor?.commit(); f(d.id, app) } }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新建笔记") { if let app { router?.create(app) } }.keyboardShortcut("n").disabled(router == nil)
            Button("新建文件夹") { app?.newFolder(in: nil) }.keyboardShortcut("n", modifiers: [.command, .shift]).disabled(app == nil)
            Divider()
        }
        CommandGroup(replacing: .importExport) {
            Button("导入 Markdown…") { router?.importing = true }.disabled(router == nil)
            Menu("导出为") {
                Button("Markdown…") { act { Exporter.export($0, "md", $1) } }
                Button("TextBundle(含附件)…") { act { Exporter.export($0, "textbundle", $1) } }
                Button("网页…") { act { Exporter.export($0, "html", $1) } }
            }.disabled(doc == nil)
            Divider()
            Button(doc?.meta.favorite == true ? "取消置顶笔记" : "置顶笔记") { act { id, app in app.edit(id) { $0.favorite.toggle() } } }.disabled(doc == nil)
            Button("复制笔记") { act { id, app in if let n = app.change({ try app.core.duplicate(id: id, title: (app.byID[id]?.meta.title ?? "") + " 副本") }) { router?.open(n) } } }.keyboardShortcut("d").disabled(doc == nil)
        }
        CommandGroup(replacing: .printItem) { Button("打印…") { act { Exporter.printDoc($0, $1) } }.keyboardShortcut("p").disabled(doc == nil) }
        CommandGroup(replacing: .appSettings) { Button("设置…") { router?.settings = true }.keyboardShortcut(",").disabled(router == nil) }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("添加链接…") { editor?.askLink() }.keyboardShortcut("k").disabled(editor == nil)
            Button("附加文件…") { editor?.picker = .files }.keyboardShortcut("a", modifiers: [.command, .shift]).disabled(editor == nil)
            Button("插入分隔线") { editor?.insert(["---"]) }.disabled(editor == nil)
            Divider()
            Button("在笔记中查找…") { editor?.view?.find() }.keyboardShortcut("f").disabled(editor == nil)
            Button("搜索所有笔记…") { router?.searching = true }.keyboardShortcut("f", modifiers: [.command, .option]).disabled(router == nil)
        }
        CommandMenu("格式") {
            Group {
                style(.title, "t"); style(.heading, "h"); style(.subheading, "j"); style(.body, "b"); style(.mono, "m")
                Divider()
                style(.bullet, "7"); style(.dash, "8"); style(.number, "9"); style(.check, "l"); style(.quote, "'")
                Divider()
                Button("缩进") { editor?.indent(1) }.keyboardShortcut("]")
                Button("取消缩进") { editor?.indent(-1) }.keyboardShortcut("[")
                Button("上移") { editor?.move(-1) }.keyboardShortcut(.upArrow, modifiers: [.command, .control])
                Button("下移") { editor?.move(1) }.keyboardShortcut(.downArrow, modifiers: [.command, .control])
                Divider()
                Button("表格") { editor?.insertTable() }.keyboardShortcut("t", modifiers: [.command, .option])
            }.disabled(editor == nil)
            Menu("字体") {
                inline(.bold, "b", .command); inline(.italic, "i", .command); inline(.strike, "x", [.command, .shift]); inline(.highlight, "e", [.command, .shift]); inline(.code, "e", .command)
            }.disabled(editor == nil)
        }
        CommandGroup(replacing: .sidebar) {
            Picker("版式", selection: options.$gallery) {
                Text("以列表显示").tag(false).keyboardShortcut("1")
                Text("以画廊显示").tag(true).keyboardShortcut("2")
            }.pickerStyle(.inline).labelsHidden()
            Divider()
            SortItems()
            Divider()
            Toggle("显示笔记数量", isOn: $counts)
            Button("显示或隐藏边栏") { withAnimation { if let r = router { r.columns = r.columns == .all ? .doubleColumn : .all } } }.keyboardShortcut("s", modifiers: [.command, .control])
            Divider()
            Button("放大") { scale(zoom + 0.1) }.keyboardShortcut(".", modifiers: [.command, .shift])
            Button("缩小") { scale(zoom - 0.1) }.keyboardShortcut(",", modifiers: [.command, .shift])
            Button("实际大小") { scale(1) }.keyboardShortcut("0", modifiers: [.command, .shift])
            Divider()
        }
    }
    private func style(_ s: Style, _ k: KeyEquivalent) -> some View { Button(s.name) { editor?.toggle(s) }.keyboardShortcut(k, modifiers: [.command, .shift]) }
    private func inline(_ i: Inline, _ k: KeyEquivalent, _ m: EventModifiers) -> some View { Button(i.name) { editor?.toggle(i) }.keyboardShortcut(k, modifiers: m) }
    private func scale(_ z: Double) { zoom = min(3, max(0.7, (z * 10).rounded() / 10)); editor?.view?.engine.refresh(force: true) }
}

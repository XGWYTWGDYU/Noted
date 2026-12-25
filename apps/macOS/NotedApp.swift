import SwiftUI

@main
struct NotedApp: App {
    @State private var library = Result { try AppModel() }
    @AppStorage("theme") private var theme = "auto"
    var body: some Scene {
        WindowGroup {
            Group {
                switch library {
                case .success(let app): MacRoot().environment(app)
                case .failure(let e):
                    VStack(spacing: 16) {
                        EmptyHint("无法打开笔记库", detail: AppModel.describe(e))
                        Button("重试") { library = Result { try AppModel() } }.buttonStyle(GlowButtonStyle())
                    }.frame(minWidth: 500, maxWidth: .infinity, minHeight: 400, maxHeight: .infinity).background(Flux.canvas)
                }
            }.preferredColorScheme(theme == "light" ? .light : theme == "dark" ? .dark : nil)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1220, height: 800)
        .commands { NotedCommands() }
    }
}

struct MacRoot: View {
    @Environment(AppModel.self) private var app
    @State private var router = Router()
    @State private var window: NSWindow?
    var body: some View {
        Shell { WindowOrbs(window: window) }
            .environment(router)
            .frame(minWidth: 820, minHeight: 540)
            .ignoresSafeArea()
            .background(WindowReader { w in
                window = w
                w.isMovableByWindowBackground = true
                // 打开窗口时不要自动把光标放进搜索框。
                DispatchQueue.main.async { w.makeFirstResponder(nil) }
                for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { w.standardWindowButton(b)?.isHidden = true }
            })
            .focusedSceneValue(\.router, router)
            .focusedSceneValue(\.library, app)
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

/// 凹槽里的三颗发光圆钮。
struct WindowOrbs: View {
    var window: NSWindow?
    var body: some View {
        HStack(spacing: 9) {
            Orb(glow: .coral, symbol: "xmark", label: "关闭窗口") { window?.performClose(nil) ?? window?.close() }
            Orb(glow: .amber, symbol: "minus", label: "最小化") { window?.miniaturize(nil) }
            Orb(glow: .mint, symbol: "arrow.up.left.and.arrow.down.right", label: "全屏") { window?.toggleFullScreen(nil) }
        }.padding(.horizontal, 10).frame(height: 30).fluxGroove()
    }
}

struct WindowReader: NSViewRepresentable {
    var found: (NSWindow) -> Void
    final class Probe: NSView {
        var found: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() { if let w = window { DispatchQueue.main.async { self.found?(w) } } }
    }
    func makeNSView(context: Context) -> Probe { let p = Probe(); p.found = found; return p }
    func updateNSView(_ v: Probe, context: Context) {}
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
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新笔记") { if let id = app?.newDoc(in: router?.filter ?? .all) { router?.go(.doc(id)) } }.keyboardShortcut("n").disabled(router == nil)
            Button("快速记录") { router?.sheet = .quickNote }.keyboardShortcut("n", modifiers: [.command, .option]).disabled(router == nil)
            Button("新建标签页") { router?.newTab() }.keyboardShortcut("t").disabled(router == nil)
            Button("关闭标签页") { if let r = router, !r.close(r.current) { NSApp.keyWindow?.close() } }.keyboardShortcut("w")
        }
        CommandGroup(replacing: .undoRedo) {
            // 正在输入标题等普通文本框时,交还给系统的撤销。
            Button("撤销") { if let e = editor, usesEditor { e.undo() } else { NSApp.sendAction(Selector(("undo:")), to: nil, from: nil) } }.keyboardShortcut("z")
            Button("重做") { if let e = editor, usesEditor { e.redo() } else { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) } }.keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .appSettings) { Button("设置…") { router?.sheet = .settings }.keyboardShortcut(",") }
        CommandMenu("格式") {
            Button("粗体") { FieldHub.shared.wrap("**") }.keyboardShortcut("b")
            Button("斜体") { FieldHub.shared.wrap("*") }.keyboardShortcut("i")
            Button("删除线") { FieldHub.shared.wrap("~~") }.keyboardShortcut("x", modifiers: [.command, .shift])
            Button("高亮") { FieldHub.shared.wrap("==") }.keyboardShortcut("h", modifiers: [.command, .shift])
            Button("行内代码") { FieldHub.shared.wrap("`") }.keyboardShortcut("e")
            Button("链接") { FieldHub.shared.link() }.keyboardShortcut("k")
            Divider()
            ForEach([("正文", "", "0"), ("一级标题", "# ", "1"), ("二级标题", "## ", "2"), ("三级标题", "### ", "3"), ("四级标题", "#### ", "4"), ("列表", "- ", "7"), ("编号列表", "1. ", "8"), ("引用", "> ", "9")], id: \.0) { x in
                Button(x.0) { if let e = editor, let f = e.focused { e.convert([f], to: x.1) } }.keyboardShortcut(KeyEquivalent(Character(x.2)), modifiers: [.command, .option])
            }
            Divider()
            Button("上移") { if let e = editor { e.move(target(e), by: -1) } }.keyboardShortcut(.upArrow, modifiers: [.command, .option])
            Button("下移") { if let e = editor { e.move(target(e), by: 1) } }.keyboardShortcut(.downArrow, modifiers: [.command, .option])
        }
        CommandMenu("导航") {
            Button("快速开启…") { router?.sheet = .quickOpen }.keyboardShortcut("o")
            Button("查找与替换") { editor?.finding = true }.keyboardShortcut("f").disabled(editor == nil)
            Button("搜索所有笔记") { router?.go(.library(.all)); router?.seeking = true }.keyboardShortcut("f", modifiers: [.command, .shift])
            Divider()
            Button("后退") { router?.back() }.keyboardShortcut("[")
            Button("前进") { router?.forward() }.keyboardShortcut("]")
            Button("下一个标签页") { router?.step(1) }.keyboardShortcut(.tab, modifiers: .control)
            Button("上一个标签页") { router?.step(-1) }.keyboardShortcut(.tab, modifiers: [.control, .shift])
            Divider()
            Button("所有笔记") { router?.go(.library(.all)) }.keyboardShortcut("1")
            Divider()
            Button("切换侧栏") { withAnimation(.snappy) { router?.showsSidebar.toggle() } }.keyboardShortcut("s", modifiers: [.command, .control])
        }
    }
    private var usesEditor: Bool { NSApp.keyWindow?.firstResponder is FieldView || !(NSApp.keyWindow?.firstResponder is NSTextView) }
    private func target(_ e: EditorModel) -> Set<UUID> { e.selection.isEmpty ? Set(e.focused.map { [$0] } ?? []) : e.selection }
}

import SwiftUI

/// 打开资料库,打不开时说明原因。
struct Launch<V: View>: View {
    @State private var library = Result { try AppModel() }
    @AppStorage("theme") private var theme = "auto"
    @ViewBuilder var content: () -> V
    var body: some View {
        Group {
            switch library {
            case .success(let app): content().environment(app)
            case .failure(let e):
                ContentUnavailableView { Label("无法打开笔记库", systemImage: "exclamationmark.triangle") } description: { Text(AppModel.describe(e)) } actions: { Button("重试") { library = Result { try AppModel() } } }
            }
        }
        .preferredColorScheme(theme == "light" ? .light : theme == "dark" ? .dark : nil)
        .tint(Color(Look.control))
    }
}

/// Mac 与 iPad 的三栏:文件夹、笔记列表、正文。画廊时中间一栏并进右边。
struct SplitRoot: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    private var options = ViewOptions()
    var body: some View {
        @Bindable var router = router
        Group {
            if options.gallery, !router.seeking {
                NavigationSplitView { side } detail: {
                    if router.opened, let id = router.note {
                        EditorView(id: id).navigationTitle(app.byID[id]?.title ?? "").toolbar { ToolbarItem(placement: .navigation) { Button("返回画廊", systemImage: "chevron.left") { router.opened = false; router.selection = [] } } }
                    } else {
                        NoteList(filter: router.filter ?? .all).toolbar { ToolbarItem(placement: .primaryAction) { ComposeButton() } }
                    }
                }
            } else {
                NavigationSplitView(columnVisibility: $router.columns) { side } content: {
                    NoteList(filter: router.filter ?? .all)
                        #if os(macOS)
                        .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 420)
                        #else
                        .navigationSplitViewColumnWidth(320)
                        #endif
                } detail: { detail }
            }
        }
        .searchable(text: $router.query, isPresented: $router.searching, placement: .toolbar, prompt: "搜索")
        .searchSuggestions { if router.query.isEmpty { SearchTips { router.searching = false } } }
    }
    private var side: some View {
        FolderList()
            #if os(macOS)
            .navigationSplitViewColumnWidth(min: 170, ideal: 210, max: 320)
            #endif
    }
    @ViewBuilder private var detail: some View {
        if let id = router.note { EditorView(id: id) } else {
            Group {
                if router.selection.count > 1 { ContentUnavailableView("已选 \(router.selection.count) 篇笔记", systemImage: "note.text") } else { Color(Look.paper) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(Look.paper))
            .toolbar { ToolbarItem(placement: .primaryAction) { ComposeButton() } }
        }
    }
}

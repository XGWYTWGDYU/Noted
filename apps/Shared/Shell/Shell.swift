import SwiftUI

/// Mac 与 iPad 的外壳:导航与内容同在一张底上,没有分栏的板块,也没有分隔线,只靠留白区分。
struct Shell<Lead: View>: View {
    @ViewBuilder var lead: () -> Lead
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router

    var body: some View {
        HStack(spacing: 20) {
            if router.showsSidebar {
                Sidebar(lead: lead).frame(width: 212).transition(.move(edge: .leading).combined(with: .opacity))
            }
            VStack(spacing: 8) {
                tabs
                RouteView(route: router.route).id(router.current).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .modifier(Paper(on: isDoc, leading: router.showsSidebar ? 8 : 12))
        }
        .padding([.horizontal, .top], 12)
        .background { Backdrop().ignoresSafeArea() }
        .modifier(Overlays())
    }

    private var isDoc: Bool { if case .doc = router.route { true } else { false } }

    private var tabs: some View {
        HStack(spacing: 6) {
            if !router.showsSidebar { lead() }
            Button { withAnimation(.snappy) { router.showsSidebar.toggle() } } label: { Image(systemName: "sidebar.left") }.buttonStyle(ChipButtonStyle(size: 30)).accessibilityLabel("切换侧栏")
            Button { router.back() } label: { Image(systemName: "chevron.left") }.buttonStyle(ChipButtonStyle(size: 30)).disabled(!router.canBack).accessibilityLabel("后退")
            Button { router.forward() } label: { Image(systemName: "chevron.right") }.buttonStyle(ChipButtonStyle(size: 30)).disabled(!router.canForward).accessibilityLabel("前进")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(router.tabs) { t in
                        let on = t.id == router.current
                        HStack(spacing: 6) {
                            Button { router.current = t.id } label: { Text(name(t.route)).font(.system(size: 13, weight: on ? .semibold : .regular)).foregroundStyle(on ? Flux.ink : Flux.soft).lineLimit(1).frame(maxWidth: 170) }.buttonStyle(.plain)
                            if router.tabs.count > 1 { Button { router.close(t.id) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Flux.faint) }.buttonStyle(.plain).accessibilityLabel("关闭标签页") }
                        }
                        .padding(.horizontal, 14).frame(height: 30)
                        .background { if on { Color.clear.fluxCard(15, fill: Flux.raised) } }
                    }
                }.padding(.vertical, 6).padding(.horizontal, 4)
            }
            Button { router.newTab() } label: { Image(systemName: "plus") }.buttonStyle(ChipButtonStyle(size: 30)).accessibilityLabel("新建标签页")
        }.frame(height: 36)
    }

    private func name(_ r: Route) -> String {
        switch r {
        case .home: "所有笔记"
        case .library(let f): app.title(f)
        case .doc(let id): app.byID[id]?.title ?? "已删除"
        }
    }
}

/// 编辑区的纸:永远纯白,深色模式下也一样,所以里面的内容固定用浅色配色。
/// 白底一直铺到窗口边缘,没有圆角、描边和阴影,不是浮起来的一块。
private struct Paper: ViewModifier {
    var on: Bool
    var leading: CGFloat
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content
            .environment(\.colorScheme, on ? .light : scheme)
            .background { if on { Color.white.padding(.leading, -leading).padding([.top, .trailing], -12).ignoresSafeArea() } }
    }
}

struct RouteView: View {
    var route: Route
    var body: some View {
        switch route {
        case .home: LibraryView(filter: .all)
        case .library(let f): LibraryView(filter: f).id(f)
        case .doc(let id): EditorView(id: id)
        }
    }
}

/// 弹出层与提示,所有平台共用。
struct Overlays: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    func body(content: Content) -> some View {
        @Bindable var app = app
        @Bindable var router = router
        content
            .sheet(item: $router.sheet) { s in
                Group {
                    switch s {
                    case .quickOpen: QuickOpen()
                    case .quickNote: QuickNote()
                    case .settings: SettingsPanel()
                    }
                }.environment(app).environment(router)
            }
            .alert(app.folderDraft?.folder == nil ? "新建文件夹" : "重命名文件夹", isPresented: Binding(get: { app.folderDraft != nil }, set: { if !$0 { app.folderDraft = nil } }), presenting: app.folderDraft) { draft in
                TextField("文件夹名称", text: $app.folderName)
                Button("取消", role: .cancel) {}
                Button("保存") { app.saveFolder(draft) }.keyboardShortcut(.defaultAction)
            }
            .alert("删除「\(app.deletingFolder?.name ?? "")」?", isPresented: Binding(get: { app.deletingFolder != nil }, set: { if !$0 { app.deletingFolder = nil } }), presenting: app.deletingFolder) { f in
                Button("取消", role: .cancel) {}
                Button("删除文件夹", role: .destructive) {
                    if router.route == .library(.folder(f.id)) { router.go(.library(.all)) }
                    app.change { try app.core.removeFolder(id: f.id) }
                }
            } message: { _ in Text("里面的笔记会移到回收站。") }
            .alert("彻底删除这篇笔记?", isPresented: Binding(get: { app.purging != nil }, set: { if !$0 { app.purging = nil } }), presenting: app.purging) { id in
                Button("取消", role: .cancel) {}
                Button("彻底删除", role: .destructive) { app.change { try app.core.purge(id: id) }; router.forget(id) }
            } message: { _ in Text("所有已配对设备上的副本和历史版本也会删除,无法恢复。") }
            .overlay(alignment: .bottom) {
                if let t = app.toast {
                    Text(t).font(.system(size: 14, weight: .medium)).foregroundStyle(Flux.ink).padding(.horizontal, 20).padding(.vertical, 12)
                        .fluxCard(24, fill: Flux.raised, lifted: true).padding(.bottom, 90).padding(.horizontal, 24).transition(.move(edge: .bottom).combined(with: .opacity)).allowsHitTesting(false)
                }
            }
            .onOpenURL { router.open($0, app) }
            .tint(Flux.ink)  // 系统控件与输入光标也不用默认的蓝
    }
}

struct Sidebar<Lead: View>: View {
    @ViewBuilder var lead: () -> Lead
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack { lead(); Spacer(); Button { router.sheet = .settings } label: { Image(systemName: "gearshape") }.buttonStyle(ChipButtonStyle(size: 30)).accessibilityLabel("设置") }.frame(height: 36).padding(.bottom, 9)
            Button { if let id = app.newDoc(in: router.filter == .trash ? .all : router.filter) { router.go(.doc(id)) } } label: { NavLine(symbol: "plus", name: "新笔记") }.buttonStyle(RowButtonStyle())
            ScrollView(showsIndicators: false) { NavList() }
        }
    }
}

/// 导航条目,Mac 侧栏与 iPhone 首页共用。
struct NavList: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @AppStorage("closedFolders") private var closed = ""
    @State private var allTags = false
    @Environment(\.horizontalSizeClass) private var width
    /// 侧栏要标出当前位置;手机首页上的只是入口,不标。
    private func on(_ r: Route) -> Bool { width != .compact && router.route == r }
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            row(.library(.all), "square.stack", "所有笔记")
            row(.library(.trash), "trash", "回收站")
            let favorites = app.list(.favorites).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            if !favorites.isEmpty {
                SectionLabel("收藏").padding(.top, 14).padding(.leading, 10)
                ForEach(favorites) { d in
                    Button { router.go(.doc(d.id)) } label: { NavLine(symbol: "star", name: d.title) }.buttonStyle(RowButtonStyle(active: on(.doc(d.id)))).contextMenu { DocActions(id: d.id) }
                }
            }
            HStack { SectionLabel("文件夹"); Spacer(); Button { app.newFolder(in: nil) } label: { Image(systemName: "plus").font(.system(size: 11, weight: .bold)).foregroundStyle(Flux.faint).frame(width: 24, height: 24).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel("新建文件夹") }
                .padding(.top, 14).padding(.leading, 10)
            ForEach(tree(nil, 0), id: \.0.id) { f, depth in folderRow(f, depth) }
            let tags = app.tags
            if !tags.isEmpty {
                SectionLabel("标签").padding(.top, 14).padding(.leading, 10).padding(.bottom, 4)
                FlowLayout(spacing: 6) {
                    ForEach(allTags ? tags : Array(tags.prefix(12)), id: \.0) { t in
                        Button { router.go(.library(.tag(t.0))) } label: {
                            Text("#\(t.0)").font(.system(size: 12, weight: .medium)).foregroundStyle(Glow.of(t.0).deep).lineLimit(1).padding(.horizontal, 9).padding(.vertical, 5)
                                .background(Capsule().fill(Glow.of(t.0).color.opacity(on(.library(.tag(t.0))) ? 0.4 : 0.16)))
                        }.buttonStyle(.plain)
                    }
                    if tags.count > 12 { Button(allTags ? "收起" : "全部 \(tags.count)") { allTags.toggle() }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Flux.faint).padding(5) }
                }.padding(.horizontal, 8)
            }
        }
    }
    private func tree(_ parent: String?, _ depth: Int) -> [(Folder, Int)] {
        guard depth < 20 else { return [] }
        return app.folders.filter { $0.parent == parent }.flatMap { [($0, depth)] + (closed.contains($0.id) ? [] : tree($0.id, depth + 1)) }
    }
    private func folderRow(_ f: Folder, _ depth: Int) -> some View {
        let kids = app.folders.contains { $0.parent == f.id }
        return Button { router.go(.library(.folder(f.id))) } label: { NavLine(symbol: "folder", name: f.name) }
            .buttonStyle(RowButtonStyle(active: on(.library(.folder(f.id)))))
            .overlay(alignment: .trailing) {
                if kids {
                    Button { withAnimation(.snappy) { closed = closed.contains(f.id) ? closed.replacingOccurrences(of: f.id, with: "") : closed + f.id } } label: { Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Flux.faint).rotationEffect(.degrees(closed.contains(f.id) ? 0 : 90)).frame(width: 26, height: 26).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel("展开或收起")
                }
            }
            .padding(.leading, CGFloat(depth) * 14)
            .contextMenu { FolderMenu(folder: f) }
            .dropDestination(for: String.self) { items, _ in
                let ids = items.flatMap { $0.components(separatedBy: "\n") }.filter { $0.hasPrefix("doc:") }.map { String($0.dropFirst(4)) }
                app.edit(Set(ids)) { $0.folder = f.id }
                return !ids.isEmpty
            }
    }
    private func row(_ r: Route, _ symbol: String, _ name: String) -> some View {
        Button { router.go(r) } label: { NavLine(symbol: symbol, name: name, on: on(r)) }.buttonStyle(RowButtonStyle(active: on(r)))
    }
}

/// 侧栏里的一行:灰色图标加名称。
private struct NavLine: View {
    var symbol: String
    var name: String
    var on = false
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(on ? Flux.ink : Flux.soft).frame(width: 22)
            Text(name).font(.system(size: 14)).foregroundStyle(Flux.ink).lineLimit(1)
        }.padding(.horizontal, 9).padding(.vertical, 7)
    }
}

/// 资料库打不开时,说明原因而不是闪退。
struct Launch<Content: View>: View {
    @ViewBuilder var content: (AppModel) -> Content
    @State private var result = Result { try AppModel() }
    @AppStorage("theme") private var theme = "auto"
    var body: some View {
        Group {
            switch result {
            case .success(let app): content(app).environment(app)
            case .failure(let e):
                VStack(spacing: 16) {
                    EmptyHint("无法打开笔记库", detail: AppModel.describe(e))
                    Button("重试") { result = Result { try AppModel() } }.buttonStyle(GlowButtonStyle())
                }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Flux.canvas)
            }
        }.preferredColorScheme(theme == "light" ? .light : theme == "dark" ? .dark : nil)
    }
}

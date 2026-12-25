import SwiftUI

@main
struct NotedApp: App {
    var body: some Scene {
        WindowGroup { Launch { _ in PhoneRoot() } }
    }
}

struct PhoneRoot: View {
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.scenePhase) private var phase
    @State private var router = Router(UIDevice.current.userInterfaceIdiom == .phone ? .home : .library(.all))

    var body: some View {
        Group {
            if width == .regular { Shell { EmptyView() } } else { phone }
        }
        .environment(router)
        .onChange(of: phase) { _, p in
            // iOS 会在后台断开连接,回到前台时重新开始。
            if p == .active { app.startSync(); app.attempt { _ = try app.core.rescan() } } else if p == .background { app.core.syncStop() }
        }
    }

    /// 手机用系统导航:返回按钮、全屏右滑返回、转场和键盘的配合都交给系统。
    private var phone: some View {
        @Bindable var router = router
        return NavigationStack(path: $router.path) {
            HomeView().navigationDestination(for: Route.self) { r in
                RouteView(route: r).background { if case .doc = r { Color.white.ignoresSafeArea() } else { Backdrop().ignoresSafeArea() } }
            }
        }
        // 小卡片自己让开键盘,底下的页面不跟着动。
        .ignoresSafeArea(router.composing ? .keyboard : [], edges: .bottom)
        .accessibilityHidden(router.composing)
        .overlay {
            // 遮罩淡入,卡片滑入,各走各的转场;容器一直在,否则两者会被当成一个整体淡入。
            ZStack(alignment: .bottom) {
                if router.composing, !router.composeFull {
                    // 向下多铺一截,键盘收起时底边不会露出来。
                    Color.black.opacity(0.22).padding(.bottom, -600).ignoresSafeArea()
                        .onTapGesture { endCompose(router) }
                        .accessibilityHidden(true).transition(.opacity)
                }
                if router.composing { ComposeCard(filter: router.filter)
                        // 收起时要越过键盘原来的高度才算离开屏幕,只移动自身高度会停在半路。
                        .transition(.asymmetric(insertion: .move(edge: .bottom), removal: router.composeFull ? .opacity : .offset(y: 900))).zIndex(1) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .modifier(Overlays())
    }
}

/// 收起小卡片。先让键盘开始下落,两者一起动;否则键盘要等卡片移除后才突然消失。
@MainActor private func endCompose(_ router: Router) {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    withAnimation(.smooth(duration: 0.3)) { router.composing = false }
}

/// 首页与列表底部的新建按钮。
struct PhoneBar: ToolbarContent {
    var app: AppModel
    var router: Router
    var filter: Filter
    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .bottomBar) {
            Spacer()
            Button("新笔记", systemImage: "plus", action: create)
        }
    }
    private func create() {
        if UserDefaults.standard.string(forKey: "newNote") != "editor" { router.composeFull = false; return withAnimation(.smooth(duration: 0.3)) { router.composing = true } }
        if let id = app.newDoc(in: filter == .trash ? .all : filter) { router.go(.doc(id)) }
    }
}

/// 新建小卡片:贴在键盘上方,写完就存,也可以原地展开成全屏编辑器接着写。
struct ComposeCard: View {
    var filter: Filter
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.colorScheme) private var scheme
    /// 没写完就关掉时留着,下次打开接着写。
    @AppStorage("draft") private var text = ""
    @State private var folder: String?
    @State private var saved = false
    @FocusState private var focus: Bool

    /// 正在长成全屏:外框铺满、换成白纸,文字原地挪到编辑页里的位置。
    private var full: Bool { router.composeFull }
    private var blank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        card.padding(.horizontal, full ? 0 : 12).padding(.bottom, full ? 0 : 10)
            .environment(\.colorScheme, full ? .light : scheme)
            .onAppear { if case .folder(let f) = filter { folder = f }; focus = true }
            .onDisappear { if saved { text = "" } }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: full ? 20 : 12) {
            if full {
                // 与编辑页的标题占同一个位置。
                Text("标题").font(.system(size: 28, weight: .bold)).foregroundStyle(Flux.faint.opacity(0.5)).padding(.leading, 5).padding(.top, 66)
            } else {
                HStack {
                    FolderPick(folder: $folder)
                    Spacer()
                    Button(action: close) { Image(systemName: "xmark") }.buttonStyle(ChipButtonStyle()).accessibilityLabel("关闭")
                }
            }
            // 多行的 TextField 按回车会收起键盘,这里要能一直往下写。
            TextEditor(text: $text).font(.system(size: full ? 16 : 17)).lineSpacing(full ? 6 : 4).scrollContentBackground(.hidden).focused($focus)
                .frame(minHeight: 84, maxHeight: full ? .infinity : 210).fixedSize(horizontal: false, vertical: !full).padding(.horizontal, 1).padding(.top, full ? -8 : 0)
                .overlay(alignment: .topLeading) { if text.isEmpty, !full { Text("写点什么").font(.system(size: 17)).foregroundStyle(Flux.faint).padding(.leading, 6).padding(.top, 8).allowsHitTesting(false).accessibilityHidden(true) } }
                .accessibilityLabel("笔记内容")
            if !full {
                HStack {
                    Button(action: expand) { Image(systemName: "arrow.up.left.and.arrow.down.right") }.buttonStyle(ChipButtonStyle()).accessibilityLabel("展开为全屏编辑器")
                    Spacer()
                    Button("保存", action: save).buttonStyle(GlowButtonStyle(compact: true)).disabled(blank)
                }
            }
        }
        .foregroundStyle(Flux.ink).padding(.horizontal, full ? 18 : 14).padding(.vertical, full ? 0 : 14)
        // 底板只有这一块:展开时它自己从卡片长到整屏,而不是淡入另一张。
        .background {
            RoundedRectangle(cornerRadius: full ? 0 : 28, style: .continuous).fill(full ? Color.white : Flux.raised)
                .shadow(color: .black.opacity(full ? 0 : scheme == .dark ? 0.4 : 0.13), radius: 22, y: 12)
                .ignoresSafeArea(edges: full ? .all : [])
        }
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal).accessibilityAction(.escape, close)
    }

    private func close() {
        focus = false
        endCompose(router)
    }

    private func create() -> String? {
        guard !saved, let id = app.newDoc(text: text, folder: folder, in: filter) else { return nil }
        saved = true
        return id
    }

    private func save() {
        guard create() != nil else { return }
        close()
        app.show("已保存")
    }

    private func expand() {
        guard let id = create() else { return }
        withAnimation(.smooth(duration: 0.35)) { router.composeFull = true } completion: {
            // 卡片已经铺满,在它底下不带动画地换上编辑页,等编辑页接过键盘再淡出。
            router.focusEnd = id
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { router.go(.doc(id)) }
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                withAnimation(.easeOut(duration: 0.2)) { router.composing = false }
            }
        }
    }
}

struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @State private var query = ""
    private var seeking: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }
    var body: some View {
        ScrollView {
            if seeking { results } else { overview }
        }
        .scrollDismissesKeyboard(.interactively)
        .background { Backdrop().ignoresSafeArea() }
        .navigationTitle("Noted")
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { Button("设置", systemImage: "gearshape") { router.sheet = .settings } }
            PhoneBar(app: app, router: router, filter: .all)
        }
    }

    @ViewBuilder private var results: some View {
        let docs = app.core.search(query: query).compactMap { app.byID[$0.id] }
        if docs.isEmpty { EmptyHint("没有找到").frame(maxWidth: .infinity) } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 14) {
                ForEach(docs) { d in Button { router.go(.doc(d.id)) } label: { DocCard(doc: d) }.buttonStyle(CardPress()).contextMenu { DocActions(id: d.id) } }
            }.padding(16)
        }
    }

    private var overview: some View {
            VStack(alignment: .leading, spacing: 18) {
                let recent = Array(app.list(.all).prefix(8))
                if !recent.isEmpty {
                    SectionLabel("最近")
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) { ForEach(recent) { d in Button { router.go(.doc(d.id)) } label: { DocCard(doc: d).frame(width: 172) }.buttonStyle(CardPress()).contextMenu { DocActions(id: d.id) } } }.padding(.horizontal, 20).padding(.vertical, 8)
                    }.padding(.horizontal, -20).padding(.vertical, -8)
                }
                NavList().padding(.horizontal, -10)
            }.padding(.horizontal, 20).padding(.vertical, 12)
    }
}

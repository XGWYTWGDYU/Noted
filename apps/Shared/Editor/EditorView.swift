import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// 一篇笔记的页面。
struct EditorView: View {
    let id: String
    @Environment(AppModel.self) private var app
    var body: some View {
        if app.byID[id] != nil { EditorPage(id: id, app: app).id(id) } else {
            EmptyHint("这篇笔记不在了").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct EditorPage: View {
    enum Panel: String, CaseIterable {
        case format, info
        var name: String { switch self { case .format: "格式"; case .info: "统计" } }
        var symbol: String { switch self { case .format: "textformat"; case .info: "info.circle" } }
    }
    let id: String
    @State private var editor: EditorModel
    @State private var title = ""
    @State private var panel: Panel?
    @FocusState private var findFocus: Bool
    @State private var historyNext = false
    @State private var replacement = ""
    @State private var picking: (InsertAction, UUID)?
    @State private var pickImage = false
    @State private var pickFile = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var board: BoardTarget?
    @State private var history = false
    @State private var preview: URL?
    @State private var scrollTo: UUID?
    @FocusState private var titleFocused: Bool
    @FocusState private var pageFocused: Bool
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.scenePhase) private var phase

    struct BoardTarget: Identifiable { let id = UUID(); var block: EBlock?; var after: UUID }

    init(id: String, app: AppModel) {
        self.id = id
        _editor = State(initialValue: EditorModel(id, app))
        _title = State(initialValue: app.byID[id]?.meta.title ?? "")
    }

    private var doc: DocSummary? { app.byID[id] }
    private var meta: DocMeta { doc?.meta ?? DocMeta(title: "", folder: nil, icon: "", aura: "", tags: [], favorite: false) }
    private var compact: Bool { width == .compact }

    var body: some View {
        page
        // 统计看完就走,回到正文时自动收起;格式面板要边写边用,留着。
        .onChange(of: editor.focused) { _, f in if f != nil, panel == .info { withAnimation(.snappy) { panel = nil } } }
        // 查找栏和浮动面板同一时刻只出现一个。
        .onChange(of: panel) { _, p in if p != nil { closeFind() } }
        .onChange(of: editor.finding) { _, on in if on { closePanel() } }
        // 手机上没有悬停菜单,选中块时直接给出面板。
        .onChange(of: editor.selection.isEmpty) { _, none in
            if none { closePanel() } else if compact, canFormat { withAnimation(.snappy) { panel = .format } }
        }
        .sheet(item: $board) { t in
            BoardEditor(original: t.block?.info.target) { path in
                if let b = t.block { editor.setRaw(b.id, "![\(b.info.content)](\(path))") } else { editor.insert(["![](\(path))"], after: t.after) }
            }.environment(app)
        }
        .sheet(isPresented: $history) { HistoryView(id: id) { editor.save() }.environment(app) }
        // 手机上统计是一张系统面板,不和正文上的其它浮层叠在一起。
        .sheet(isPresented: Binding(get: { compact && panel == .info }, set: { if !$0, panel == .info { panel = nil } }), onDismiss: { if historyNext { historyNext = false; history = true } }) {
            ScrollView { panelContent(.info) }
                .safeAreaInset(edge: .top) { Text("统计").font(.system(size: 17, weight: .semibold)).foregroundStyle(Flux.ink).padding(.top, 18).padding(.bottom, 4).accessibilityAddTraits(.isHeader) }
                .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
                .presentationBackground(Flux.canvas).environment(app)
        }
        .fileImporter(isPresented: $pickFile, allowedContentTypes: pickImage ? [.image] : [.item], allowsMultipleSelection: true) { r in
            if case .success(let urls) = r { add(urls) }
        }
        .photosPicker(isPresented: $showPhotos, selection: $photos, matching: .images)
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            photos = []
            Task {
                var md: [String] = []
                for i in items {
                    guard let d = try? await i.loadTransferable(type: Data.self) else { app.show("有一张图片无法读取"); continue }
                    let ext = i.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                    if let p = app.attempt({ try app.core.addAsset(name: "图片.\(ext)", bytes: d) }) { md.append("![](\(p))") }
                }
                if !md.isEmpty { editor.insert(md, after: picking?.1) }
            }
        }
        #if os(iOS)
        .quickLookPreview($preview)
        #else
        .onChange(of: preview) { _, u in if let u { openExternally(u); preview = nil } }
        #endif
        .onChange(of: app.revision) {
            editor.absorb()
            if !titleFocused, let t = doc?.meta.title { title = t }
        }
        .onAppear {
            app.attempt { try app.core.markOpened(id: id) }
            if router.focusEnd == id {
                router.focusEnd = nil
                if let last = editor.blocks.last(where: \.isText) { editor.focus(last.id) }
            }
            // 新笔记直接从标题开始写。
            else if title.isEmpty, editor.blocks.count == 1, editor.blocks[0].raw.isEmpty { Task { await pushed(width); titleFocused = true } }
        }
        .onDisappear { commitTitle(); editor.save() }
        .onChange(of: phase) { _, p in if p != .active { commitTitle(); editor.save() } }
        .focusedSceneValue(\.editor, editor)
    }

    // MARK: 页面

    private var page: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header.allowsHitTesting(canFormat)
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(editor.visible) { b in
                            BlockRow(editor: editor, block: b, meta: meta, actions: actions).id(b.id)
                        }
                    }
                    .allowsHitTesting(canFormat)
                    Color.clear.frame(minHeight: 260).contentShape(Rectangle()).onTapGesture { if canFormat { editor.appendParagraph() } }
                    backlinks
                }
                .frame(maxWidth: 720, alignment: .leading)
                .padding(.horizontal, compact ? 24 : 76).padding(.top, compact ? 12 : 72).padding(.bottom, 90)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: scrollTo) { _, t in
                guard let t else { return }
                editor.reveal(t)
                withAnimation(.smooth) { proxy.scrollTo(t, anchor: .center) }
                scrollTo = nil
            }
        }
        .modifier(PageSurface(compact: compact))
        // 面板开着时,碰一下别处就收起。选中了块时不挡,还要能接着加选;那时点进正文会取消选中,面板随之收起。
        .overlay {
            if panel != nil, editor.selection.isEmpty {
                Color.clear.contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { _ in closePanel() })
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .top) { if !compact { topBar } }
        // 手机上查找栏把正文往下让,不盖住标题。
        .safeAreaInset(edge: .top, spacing: 0) { if compact, editor.finding { findBar.padding(.horizontal, 10).padding(.vertical, 6).background(Color.white).transition(.move(edge: .top).combined(with: .opacity)) } }
        .overlay(alignment: .topTrailing) {
            if let panel, !(compact && panel == .info) {
                floating(panel).frame(width: 288).padding(.top, compact ? 4 : 58).padding([.trailing, .bottom], compact ? 10 : 14)
                    .transition(.scale(scale: 0.96, anchor: .topTrailing).combined(with: .opacity))
            }
        }
        .environment(\.colorScheme, .light)  // 工具按钮也落在白纸上,一起用浅色
        #if os(iOS)
        .toolbar { if compact { phoneTools } }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.light, for: .navigationBar)
        // 导航栏铺实白底,滚上去的正文不会和按钮叠在一起。
        .toolbarBackground(Color.white, for: .navigationBar)
        .toolbarBackgroundVisibility(compact ? .visible : .automatic, for: .navigationBar)
        #endif
        .focusable(!editor.selection.isEmpty).focusEffectDisabled().focused($pageFocused)
        .onChange(of: editor.selection.isEmpty) { _, none in if !none { pageFocused = true } }
        .onKeyPress(keys: [.delete, .deleteForward, .escape, .return, .upArrow, .downArrow], action: selectionKey)
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            picking = (.file, editor.focused ?? editor.blocks.last!.id)
            add(files)
            return !files.isEmpty
        }
    }

    private func selectionKey(_ k: KeyPress) -> KeyPress.Result {
        guard !editor.selection.isEmpty else { return .ignored }
        switch k.key {
        case .escape: editor.selection = []
        case .return: if let f = editor.selection.first { editor.focus(f) }
        case .upArrow, .downArrow:
            let up = k.key == .upArrow
            if k.modifiers.contains(.option) { editor.move(editor.selection, by: up ? -1 : 1) } else {
                let v = editor.visible
                let edge = up ? v.firstIndex { editor.selection.contains($0.id) } : v.lastIndex { editor.selection.contains($0.id) }
                if let e = edge, let next = v[safe: e + (up ? -1 : 1)] {
                    if k.modifiers.contains(.shift) { editor.selection.insert(next.id) } else { editor.selection = [next.id]; editor.anchor = next.id }
                }
            }
        default: editor.delete(editor.selection)
        }
        return .handled
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("标题", text: $title, axis: .vertical)
                .textFieldStyle(.plain).font(Font(Typeset.font(FieldStyle(size: compact ? 28 : 34, weight: 0.56)) as CTFont))
                .foregroundStyle(Flux.ink).focused($titleFocused)
                .onChange(of: title) { _, t in
                    guard t.contains("\n") else { return }
                    title = t.replacingOccurrences(of: "\n", with: "")
                    enterBody()
                }
                .onSubmit(enterBody)
                .onChange(of: titleFocused) { _, on in if !on { commitTitle() } }
        }
        .padding(.bottom, 20)
    }

    private func enterBody() {
        titleFocused = false
        commitTitle()
        if let f = editor.blocks.first(where: \.isText) { editor.focus(f.id, at: 0) } else { editor.appendParagraph() }
    }

    private func commitTitle() {
        guard let d = doc, d.meta.title != title else { return }
        editor.save()
        app.change { try app.core.rename(id: id, title: title) }
        title = app.byID[id]?.meta.title ?? title
    }

    @ViewBuilder private var backlinks: some View {
        let links = app.core.backlinks(id: id).compactMap { app.byID[$0] }
        if !links.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SectionLabel("提到这里的笔记")
                ForEach(links) { d in
                    Button { router.go(.doc(d.id)) } label: { Label(d.title, systemImage: "arrow.turn.down.left").font(.system(size: 14)).foregroundStyle(Flux.ink).padding(10) }.buttonStyle(RowButtonStyle())
                }
            }.padding(.top, 24)
        }
    }

    // MARK: 顶栏

    private var topBar: some View {
        HStack(spacing: 8) {
            Spacer()
            if editor.finding { findBar } else {
                if doc?.trashed != nil { Button("恢复") { app.change { try app.core.untrash(id: id) } }.buttonStyle(GlowButtonStyle(compact: true)) }
                HStack(spacing: 2) {
                    #if os(iOS)
                    if canFormat { insertMenu { Image(systemName: "plus").font(.system(size: 14, weight: .medium)).foregroundStyle(Flux.soft).frame(width: 34, height: 30).contentShape(Rectangle()) }.menuStyle(.button).buttonStyle(.plain) }
                    #endif
                    ForEach(Panel.allCases.filter { $0 != .format || canFormat }, id: \.self) { p in
                        Button { withAnimation(.snappy) { panel = panel == p ? nil : p } } label: {
                            Image(systemName: p.symbol).environment(\.locale, Locale(identifier: "en")).font(.system(size: 14, weight: .medium)).foregroundStyle(panel == p ? Flux.ink : Flux.soft)
                                .frame(width: 34, height: 30).background { if panel == p { Capsule().fill(Flux.ink.opacity(0.08)) } }.contentShape(Rectangle())
                        }.buttonStyle(.plain).help(p.name).accessibilityLabel(p.name).accessibilityAddTraits(panel == p ? .isSelected : [])
                    }
                    moreMenu
                }.padding(.horizontal, 5).padding(.vertical, 3).fluxCard(18, fill: Flux.raised)
            }
        }
        .padding(14)
    }

    private var moreMenu: some View {
        Menu { moreItems } label: { Image(systemName: "ellipsis").font(.system(size: 14, weight: .medium)).foregroundStyle(Flux.soft).frame(width: 34, height: 30).contentShape(Rectangle()) }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).accessibilityLabel("更多")
    }

    @ViewBuilder private var moreItems: some View {
        #if os(iOS)
        if canFormat {
            ControlGroup {
                Button("撤销", systemImage: "arrow.uturn.backward") { editor.undo() }.disabled(!editor.canUndo)
                Button("重做", systemImage: "arrow.uturn.forward") { editor.redo() }.disabled(!editor.canRedo)
            }
        }
        if compact { Button("统计", systemImage: "info.circle") { dismissKeyboard(); withAnimation(.snappy) { panel = .info } } }
        #endif
        if canFormat {
            Button("查找与替换", systemImage: "magnifyingglass") { dismissKeyboard(); withAnimation { editor.finding = true } }
            Button("历史版本", systemImage: "clock.arrow.circlepath") { editor.save(); history = true }
            Divider()
        }
        DocActions(id: id, before: { commitTitle(); editor.save() })
    }

    private func dismissKeyboard() {
        #if os(iOS)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
    }

    #if os(iOS)
    private func insertMenu<L: View>(@ViewBuilder _ label: () -> L) -> some View {
        Menu {
            ForEach(InsertItem.all) { i in Button(i.name, systemImage: i.symbol) { run(i.action, editor.focused ?? editor.blocks.last!.id) } }
        } label: { label() }
        .menuIndicator(.hidden).accessibilityLabel("插入")
    }

    /// 手机上的工具都在系统导航栏里,键盘上方不再放任何东西。
    @ToolbarContentBuilder private var phoneTools: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if doc?.trashed != nil { Button("恢复") { app.change { try app.core.untrash(id: id) } } }
            if canFormat {
                insertMenu { Image(systemName: "plus") }
                Button { withAnimation(.snappy) { panel = panel == .format ? nil : .format } } label: { Image(systemName: "textformat").environment(\.locale, Locale(identifier: "en")) }
                    .accessibilityLabel("格式")
                    .disabled(panel != .format && editor.targets.isEmpty)
            }
            Menu { moreItems } label: { Label("更多", systemImage: "ellipsis") }
            if editor.focused != nil || titleFocused { Button("收起键盘", systemImage: "checkmark") { panel = nil; dismissKeyboard() } }
        }
    }
    #endif

    private var findBar: some View {
        let hits = editor.matches(editor.find)
        let query = TextField("查找", text: $editor.find).focused($findFocus).onSubmit { nextHit(hits) }
        let count = Text("\(hits.count) 处").font(.system(size: 12)).foregroundStyle(Flux.faint).fixedSize()
        let with = TextField("替换为", text: $replacement)
        let all = Button("全部替换") { editor.replaceAll(editor.find, replacement) }.buttonStyle(ChipButtonStyle(size: 26)).disabled(hits.isEmpty).fixedSize()
        let next = Button { nextHit(hits) } label: { Image(systemName: "chevron.down") }.buttonStyle(ChipButtonStyle(size: 26)).disabled(hits.isEmpty).accessibilityLabel("下一处")
        let close = Button(action: closeFind) { Image(systemName: "xmark") }.buttonStyle(ChipButtonStyle(size: 26)).keyboardShortcut(.cancelAction).accessibilityLabel("关闭查找")
        let glass = Image(systemName: "magnifyingglass").foregroundStyle(Flux.faint).frame(width: 18)
        return Group {
            if compact {
                VStack(spacing: 8) {
                    HStack(spacing: 8) { glass; query; count; next; close }
                    HStack(spacing: 8) { Image(systemName: "arrow.2.squarepath").foregroundStyle(Flux.faint).frame(width: 18); with; all }
                }
            } else {
                HStack(spacing: 8) { glass; query.frame(maxWidth: 150); count; next; with.frame(maxWidth: 110); all; close }
            }
        }
        .textFieldStyle(.plain).font(.system(size: 14)).padding(.leading, 12).padding(4).padding(.vertical, compact ? 4 : 0).fluxCard(20, fill: Flux.raised, lifted: true)
        .onAppear { findFocus = true }
    }
    private func closeFind() { if editor.finding { editor.find = ""; withAnimation { editor.finding = false } } }
    @State private var hit = 0
    private func nextHit(_ h: [UUID]) { if !h.isEmpty { scrollTo = h[hit % h.count]; hit += 1 } }

    // MARK: 动作

    private var actions: EditorActions {
        EditorActions(open: open, run: run, preview: { preview = $0 }, sketch: { board = BoardTarget(block: $0, after: $0.id) })
    }

    private func open(_ t: String) {
        if t.hasPrefix("[[") {
            let name = String(t.dropFirst(2))
            editor.save()
            if app.core.resolve(title: name) == nil { app.change { try app.core.createPage(title: name, folder: meta.folder) } }
            if let d = app.core.resolve(title: name) { router.go(.doc(d)) }
        } else if t.hasPrefix("#") { router.go(.library(.tag(String(t.dropFirst())))) }
        else if t.hasPrefix("assets/") { preview = app.assetURL(t) }
        else if let u = URL(string: t), let s = u.scheme?.lowercased() {
            // 笔记可能来自别处,只放行普通网页与邮件链接。
            if s == "noted" { router.open(u, app) } else if ["http", "https", "mailto", "tel"].contains(s) { openExternally(u) } else { app.show("为安全起见,没有打开这个链接") }
        }
    }

    private func run(_ a: InsertAction, _ at: UUID) {
        switch a {
        case .convert(let p):
            if let i = editor.index(at), editor.blocks[i].isText { editor.convert([at], to: p) } else { editor.insert([p], after: at) }
        case .raw(let s):
            if let new = editor.insert([s], after: at).last, s.hasPrefix("$$") { editor.editingSource = new }
        case .image:
            picking = (a, at)
            #if os(iOS)
            showPhotos = true
            #else
            pickImage = true; pickFile = true
            #endif
        case .file: picking = (a, at); pickImage = false; pickFile = true
        case .board: board = BoardTarget(block: nil, after: at)
        case .page(let card):
            if let t = app.change({ try app.core.createPage(title: "", folder: meta.folder) }), let new = app.core.resolve(title: t) {
                editor.insert([(card ? "!" : "") + "[[\(t)]]"], after: at)
                editor.save()
                if !card { router.go(.doc(new)) }
            }
        case .today: FieldHub.shared.insert(Date().formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_CN"))))
        }
    }

    private func add(_ urls: [URL]) {
        var md: [String] = []
        for u in urls {
            let scoped = u.startAccessingSecurityScopedResource()
            defer { if scoped { u.stopAccessingSecurityScopedResource() } }
            if let p = app.attempt({ try app.core.addAsset(name: u.lastPathComponent, bytes: Data(contentsOf: u)) }) { md.append(assetMarkdown(u.lastPathComponent, p)) }
        }
        if !md.isEmpty { editor.insert(md, after: picking?.1) }
    }

    // MARK: 浮动面板

    private var canFormat: Bool { doc?.trashed == nil }

    private func closePanel() { if panel != nil { withAnimation(.snappy) { panel = nil } } }

    @ViewBuilder private func panelContent(_ p: Panel) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            switch p {
            case .format: FormatPanel(editor: editor) { card, at in run(.page(card: card), at) }
            case .info: info
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 浮在纸面上的一张卡:内容放得下就按内容的高度,放不下才滚动。
    private func floating(_ p: Panel) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(p.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Flux.ink).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { withAnimation(.snappy) { panel = nil; if compact { editor.selection = [] } } } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Flux.soft).frame(width: 28, height: 28).contentShape(Circle())
                }.buttonStyle(.plain).accessibilityLabel("关闭\(p.name)面板")
            }.padding(.leading, 16).padding(.trailing, 8).padding(.top, 8)
            ViewThatFits(in: .vertical) { panelContent(p); ScrollView { panelContent(p) } }
        }
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .onTapGesture {}  // 点在面板空白处,不要落到下面的正文上
        .fluxCard(22, fill: Flux.raised, lifted: true)
    }

    @ViewBuilder private var info: some View {
        let s = textStats(markdown: editor.markdown)
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
            ForEach([("字数", s.words), ("字符", s.characters), ("段落", s.paragraphs), ("阅读分钟", s.minutes)], id: \.0) { x in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(x.1)").font(.system(size: 22, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(Flux.ink)
                    Text(x.0).font(.system(size: 12)).foregroundStyle(Flux.faint)
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading).fluxTint()
            }
        }
        SectionLabel("标签")
        TagRow(tags: meta.tags) { t in app.edit(id) { $0.tags = t } }
        if let d = doc {
            SectionLabel("属性")
            VStack(alignment: .leading, spacing: 8) {
                LabeledContent("创建", value: d.created.date.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("更新", value: d.modified.date.formatted(date: .abbreviated, time: .shortened))
                if let f = app.folder(d.meta.folder) { LabeledContent("文件夹", value: f.name) }
                if let p = app.core.filePath(id: id) { LabeledContent("文件", value: (p as NSString).lastPathComponent) }
            }.font(.system(size: 13)).foregroundStyle(Flux.soft)
        }
        Button { editor.save(); if compact { historyNext = true; panel = nil } else { history = true } } label: { Label("查看历史版本", systemImage: "clock.arrow.circlepath") }.buttonStyle(ChipButtonStyle())
    }
}

/// 宽屏时白底由外壳铺好,这里只让正文滚到顶端时渐隐;手机上自带整屏的白底。
private struct PageSurface: ViewModifier {
    var compact: Bool
    func body(content: Content) -> some View {
        if compact { content.background { Color.white.ignoresSafeArea() } } else {
            content.mask {
                VStack(spacing: 0) { LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 22); Color.black }
            }
        }
    }
}

struct EditorKey: FocusedValueKey { typealias Value = EditorModel }
extension FocusedValues { var editor: EditorModel? { get { self[EditorKey.self] } set { self[EditorKey.self] = newValue } } }

// MARK: - 小部件

struct TagRow: View {
    var tags: [String]
    var set: ([String]) -> Void
    @State private var draft = ""
    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(tags, id: \.self) { t in
                HStack(spacing: 5) {
                    Text("#" + t)
                    Button { set(tags.filter { $0 != t }) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }.buttonStyle(.plain).accessibilityLabel("移除标签 \(t)")
                }
                .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Glow.of(t).deep).padding(.horizontal, 10).padding(.vertical, 5)
                .background(Capsule().fill(Glow.of(t).color.opacity(0.18)))
            }
            TextField("添加标签", text: $draft).textFieldStyle(.plain).font(.system(size: 12.5)).frame(width: 90).padding(.vertical, 5).onSubmit(add)
        }
    }
    private func add() {
        let t = draft.trimmingCharacters(in: CharacterSet(charactersIn: "# ,,")).replacingOccurrences(of: " ", with: "-")
        draft = ""
        if !t.isEmpty, !tags.contains(t) { set(tags + [t]) }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat
    private func place(_ w: CGFloat, _ subs: Subviews) -> ([CGPoint], CGSize) {
        var p: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for s in subs {
            let z = s.sizeThatFits(.unspecified)
            if x > 0, x + z.width > w { x = 0; y += row + spacing; row = 0 }
            p.append(CGPoint(x: x, y: y))
            x += z.width + spacing; row = max(row, z.height); widest = max(widest, x - spacing)
        }
        return (p, CGSize(width: widest, height: y + row))
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { place(proposal.width ?? .infinity, subviews).1 }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (s, p) in zip(subviews, place(b.width, subviews).0) { s.place(at: CGPoint(x: b.minX + p.x, y: b.minY + p.y), proposal: .unspecified) }
    }
}

struct HistoryView: View {
    var id: String
    var before: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var versions: [Version] = []
    @State private var pick: Int64?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack { Text("历史版本").font(.system(size: 18, weight: .semibold)); Spacer(); Button("关闭") { dismiss() }.buttonStyle(ChipButtonStyle()) }
            if versions.isEmpty {
                EmptyHint("还没有历史版本").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack { ForEach(versions) { v in Button(v.at.date.formatted(date: .abbreviated, time: .shortened)) { pick = v.number }.buttonStyle(ChipButtonStyle(active: v.number == pick)) } }.padding(4)
                }
                if let v = versions.first(where: { $0.number == pick }) {
                    ScrollView { VStack(alignment: .leading, spacing: 10) { if !v.title.isEmpty { Text(v.title).font(.system(size: 20, weight: .bold)) }; Text(v.body).font(.system(size: 14, design: .monospaced)).lineSpacing(5).textSelection(.enabled) }.padding(18).frame(maxWidth: .infinity, alignment: .leading) }.fluxTint(radius: 20)
                    HStack { Spacer(); Button("恢复到这个版本") { before(); app.change { try app.core.restore(id: id, version: v.number) }; app.show("已恢复,原内容仍在历史里"); dismiss() }.buttonStyle(GlowButtonStyle()) }
                }
            }
        }
        .foregroundStyle(Flux.ink).padding(20).background(Flux.canvas)
        #if os(macOS)
        .frame(width: 680, height: 560)
        #endif
        .onAppear { versions = (app.attempt { try app.core.history(id: id) } ?? []).filter { !$0.title.isEmpty || !$0.body.isEmpty }; pick = versions.first?.number }
    }
}

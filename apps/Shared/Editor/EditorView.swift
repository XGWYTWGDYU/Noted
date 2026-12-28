import SwiftUI
import PhotosUI
import QuickLook
import UniformTypeIdentifiers

/// 附件菜单里各项要打开的系统界面。
enum AttachSource: Identifiable { case photos, files, camera, scan; var id: Self { self } }

struct AttachMenu<L: View>: View {
    var editor: EditorModel
    @ViewBuilder var label: () -> L
    var body: some View {
        Menu {
            #if os(iOS)
            if ScanView.available { Button("扫描文稿", systemImage: "document.viewfinder") { editor.picker = .scan } }
            if CameraView.available { Button("拍照", systemImage: "camera") { editor.picker = .camera } }
            #endif
            Button("选取照片", systemImage: "photo.on.rectangle") { editor.picker = .photos }
            Button("附加文件", systemImage: "doc") { editor.picker = .files }
            Divider()
            Button("链接", systemImage: "link") { editor.askLink() }
            Button("公式", systemImage: "function") { editor.sheet = .source(classifyBlock(text: "$$\n\n$$"), nil) }
            Button("图表", systemImage: "flowchart") { editor.sheet = .source(classifyBlock(text: "```mermaid\n\n```"), nil) }
            Button("分隔线", systemImage: "minus") { editor.insert(["---"]) }
        } label: { label() }
        .accessibilityLabel("附件")
    }
}

/// 一篇笔记的页面。
struct EditorView: View {
    let id: String
    @Environment(AppModel.self) private var app
    var body: some View {
        if app.byID[id] != nil { EditorPage(id: id, app: app).id(id) } else { ContentUnavailableView("这篇笔记不在了", systemImage: "note.text") }
    }
}

private struct EditorPage: View {
    let id: String
    @State private var editor: EditorModel
    @State private var photos: [PhotosPickerItem] = []
    @State private var formatting = false
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.scenePhase) private var phase
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var width
    private var compact: Bool { width == .compact }
    #endif

    init(id: String, app: AppModel) {
        self.id = id
        _editor = State(initialValue: EditorModel(id, app))
    }
    private var trashed: Bool { app.byID[id]?.trashed != nil }
    private var date: String { app.byID[id]?.modified.date.formatted(.dateTime.year().month().day().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(Locale(identifier: "zh_CN"))) ?? "" }

    var body: some View {
        @Bindable var editor = editor
        NoteEditor(editor: editor, readOnly: trashed, date: date)
            #if os(iOS)
            .ignoresSafeArea(.container, edges: [.bottom, .top])
            .navigationBarTitleDisplayMode(.inline)
            .quickLookPreview($editor.preview)
            #else
            .onChange(of: editor.preview) { _, u in if let u { openExternally(u); editor.preview = nil } }
            #endif
            .background(Color(Look.paper))
            .toolbar { tools }
            .sheet(item: $editor.sheet) { sheet($0).environment(app).tint(Color(Look.control)) }
            .fileImporter(isPresented: showing(.files), allowedContentTypes: [.item], allowsMultipleSelection: true) { r in if case .success(let u) = r { editor.attach(u) } }
            .photosPicker(isPresented: showing(.photos), selection: $photos, matching: .images)
            .onChange(of: photos) { _, items in load(items) }
            #if os(iOS)
            .fullScreenCover(isPresented: showing(.camera)) { CameraView { editor.attach([("照片.jpg", $0)]) }.ignoresSafeArea() }
            .fullScreenCover(isPresented: showing(.scan)) { ScanView { editor.attach($0.map { ("扫描.jpg", $0) }) }.ignoresSafeArea() }
            #endif
            .onChange(of: app.revision) { editor.absorb() }
            .onChange(of: phase) { _, p in if p != .active { editor.commit() } }
            .onAppear {
                app.attempt { try app.core.markOpened(id: id) }
                editor.openDoc = { [router] in router.open($0) }
                editor.openTag = { [router] in router.show(.tag($0)) }
                guard router.focusing == id else { return }
                router.focusing = nil
                Task { try? await Task.sleep(for: .milliseconds(350)); editor.view?.focusNow() }
            }
            .onDisappear { editor.commit(); app.discardIfEmpty(id) }
            .focusedSceneValue(\.editor, editor)
    }

    private func showing(_ p: AttachSource) -> Binding<Bool> { Binding(get: { editor.picker == p }, set: { if !$0, editor.picker == p { editor.picker = nil } }) }

    private func load(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        photos = []
        Task {
            var out: [(String, Data)] = []
            for i in items {
                guard let d = try? await i.loadTransferable(type: Data.self) else { app.show("有一张图片无法读取"); continue }
                out.append(("图片.\(i.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg")", d))
            }
            editor.attach(out)
        }
    }

    @ViewBuilder private func sheet(_ s: EditorModel.Sheet) -> some View {
        switch s {
        case .link(let t): LinkSheet(label: t) { editor.link($0, to: $1) }
        case .source(let b, let r): SourceSheet(block: b) { md in if let r { editor.replace(r, md) } else { editor.insert([md]) } }
        case .board(let r, let p): BoardEditor(original: p) { path in if let r { editor.replace(r, "![](\(path))") } else { editor.insert(["![](\(path))"]) } }
        case .history: HistoryView(id: id) { editor.commit() }
        }
    }

    // MARK: 工具栏

    private var share: some View {
        Menu { ExportItems(id: id) { editor.commit() } } label: { Label("共享", systemImage: "square.and.arrow.up") }.menuIndicator(.hidden)
    }
    private var more: some View {
        Menu {
            if trashed { DocMenu(ids: [id]) } else {
                ControlGroup {
                    let pin = app.byID[id]?.meta.favorite == true
                    Button(pin ? "取消置顶" : "置顶", systemImage: pin ? "pin.slash" : "pin") { app.edit(id) { $0.favorite.toggle() } }
                    Button("查找", systemImage: "magnifyingglass") { editor.view?.find() }
                }
                recent
                let links = app.core.backlinks(id: id).compactMap { app.byID[$0] }
                if !links.isEmpty { Menu("提到这篇的笔记", systemImage: "link") { ForEach(links) { d in Button(d.title) { router.open(d.id) } } } }
                Button("历史版本", systemImage: "clock.arrow.circlepath") { editor.commit(); editor.sheet = .history }
                let tags = app.byID[id]?.meta.tags ?? []
                // 写在正文里的 #标签 直接改正文;这里只管文件头里的。
                if !tags.isEmpty { Menu("移除标签", systemImage: "number") { ForEach(tags, id: \.self) { t in Button("#" + t) { app.edit(id) { $0.tags.removeAll { $0 == t } } } } } }
                DocMenu(ids: [id], before: { editor.commit() }, pins: false)
            }
            Section("\(app.byID[id]?.words ?? 0) 字") {}
        } label: { Label("更多", systemImage: "ellipsis") }.menuIndicator(.hidden)
    }
    private var recent: some View {
        Menu("最近笔记", systemImage: "clock") {
            ForEach(app.docs.filter { $0.trashed == nil && $0.opened > 0 && $0.id != id }.sorted { $0.opened > $1.opened }.prefix(10)) { d in Button(d.title) { router.open(d.id) } }
        }
    }
    private var restore: some View { Button("恢复") { app.change { try app.core.untrash(id: id) } } }

    #if os(macOS)
    @ToolbarContentBuilder private var tools: some ToolbarContent {
        ToolbarItem { ComposeButton() }
        if trashed { ToolbarItem { restore } } else {
            ToolbarItemGroup {
                Button { formatting.toggle() } label: { Label("格式", systemImage: "textformat").environment(\.locale, Locale(identifier: "en")) }.help("格式")
                    .popover(isPresented: $formatting, arrowEdge: .bottom) { FormatMenu(editor: editor) }
                Button("核对清单", systemImage: "checklist") { editor.toggle(.check) }.help("核对清单")
                Button("表格", systemImage: "tablecells") { editor.insertTable() }.help("表格")
                AttachMenu(editor: editor) { Label("附件", systemImage: "paperclip") }.menuIndicator(.hidden).help("附件")
                Button("涂鸦", systemImage: "pencil.tip.crop.circle") { editor.sheet = .board(nil, nil) }.help("涂鸦")
            }
        }
        ToolbarItemGroup { share; more }
    }
    #else
    @ToolbarContentBuilder private var tools: some ToolbarContent {
        if compact {
            ToolbarItemGroup(placement: .topBarTrailing) { if trashed { restore }; share; more }
            if editor.editing || editor.inCell {
                ToolbarItem(placement: .confirmationAction) { Button("完成", systemImage: "checkmark") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }.accessibilityLabel("完成") }
            }
            if !trashed, !editor.editing, !editor.inCell {
                ToolbarItemGroup(placement: .bottomBar) {
                    Button("核对清单", systemImage: "checklist") { editor.toggle(.check) }
                    AttachMenu(editor: editor) { Label("附件", systemImage: "paperclip") }
                    Button("涂鸦", systemImage: "pencil.tip.crop.circle") { editor.sheet = .board(nil, nil) }
                }
                if #available(iOS 26, *) { ToolbarSpacer(.flexible, placement: .bottomBar) } else { ToolbarItem(placement: .bottomBar) { Spacer() } }
                ToolbarItem(placement: .bottomBar) { ComposeButton() }
            }
        } else {
            ToolbarItemGroup(placement: .topBarLeading) {
                Button("全屏", systemImage: "arrow.up.left.and.arrow.down.right") { withAnimation { router.columns = router.columns == .detailOnly ? .all : .detailOnly } }
                ComposeButton()
            }
            if trashed { ToolbarItem(placement: .topBarTrailing) { restore } } else {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("格式") { formatting.toggle() }.disabled(!editor.editing && !formatting)
                        .popover(isPresented: $formatting) { FormatPanel(editor: editor) { formatting = false }.frame(width: 390, height: 262) }
                    Button("核对清单", systemImage: "checklist") { editor.toggle(.check) }
                    Button("表格", systemImage: "tablecells") { editor.insertTable() }
                    AttachMenu(editor: editor) { Label("附件", systemImage: "paperclip") }
                }
            }
            if #available(iOS 26, *) { ToolbarSpacer(.fixed, placement: .topBarTrailing) }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !trashed { Button("涂鸦", systemImage: "pencil.tip.crop.circle") { editor.sheet = .board(nil, nil) } }
                share; more
            }
        }
    }
    #endif
}

struct ComposeButton: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    var body: some View { Button("新建笔记", systemImage: "square.and.pencil") { router.create(app) }.help("新建笔记") }
}

struct EditorKey: FocusedValueKey { typealias Value = EditorModel }
extension FocusedValues { var editor: EditorModel? { get { self[EditorKey.self] } set { self[EditorKey.self] = newValue } } }

/// 添加链接:填网址,或者从笔记里选一篇。
struct LinkSheet: View {
    @State var label: String
    var done: (String, String) -> Void
    @State private var target = ""
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Bool
    private var hits: [DocSummary] {
        let q = target.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, !q.contains("://") else { return [] }
        return Array(app.docs.filter { $0.trashed == nil && !$0.meta.title.isEmpty && $0.meta.title.localizedCaseInsensitiveContains(q) }.prefix(6))
    }
    private var url: String? {
        let t = target.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, !t.contains(" ") else { return nil }
        if t.contains("://") || t.hasPrefix("mailto:") { return t }
        return t.contains(".") ? "https://" + t : nil
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("链接到") {
                    TextField("网址或笔记标题", text: $target).focused($focus).autocorrectionDisabled().onSubmit(commit)
                        #if os(iOS)
                        .textInputAutocapitalization(.never).keyboardType(.webSearch)
                        #endif
                    ForEach(hits) { d in Button { done(label, "[[\(d.meta.title)]]"); dismiss() } label: { Label(d.title, systemImage: "note.text") } }
                }
                if hits.isEmpty { Section("名称") { TextField("可选", text: $label) } }
            }
            .formStyle(.grouped)
            .navigationTitle("添加链接")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("完成", action: commit).disabled(url == nil) }
            }
        }
        #if os(macOS)
        .frame(width: 420, height: 320)
        #else
        .presentationDetents([.medium, .large])
        #endif
        .onAppear { focus = true }
    }
    private func commit() { if let url { done(label, url); dismiss() } }
}

struct HistoryView: View {
    var id: String
    var before: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var versions: [Version] = []
    @State private var pick: Int64?
    var body: some View {
        NavigationStack {
            Group {
                if versions.isEmpty { ContentUnavailableView("还没有历史版本", systemImage: "clock.arrow.circlepath") } else {
                    #if os(macOS)
                    HStack(spacing: 0) {
                        List(versions, selection: $pick) { v in Text(stamp(v)).tag(v.number) }.frame(width: 200)
                        Divider()
                        if let v = versions.first(where: { $0.number == pick }) { page(v) }
                    }
                    #else
                    List(versions) { v in NavigationLink(value: v.number) { VStack(alignment: .leading) { Text(stamp(v)); Text(v.title.isEmpty ? String(v.body.prefix(40)) : v.title).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) } } }
                        .navigationDestination(for: Int64.self) { n in
                            if let v = versions.first(where: { $0.number == n }) { page(v).toolbar { ToolbarItem(placement: .confirmationAction) { Button("恢复") { restore(v) } } } }
                        }
                    #endif
                }
            }
            .navigationTitle("历史版本")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                #if os(macOS)
                ToolbarItem(placement: .confirmationAction) { Button("恢复到这个版本") { if let v = versions.first(where: { $0.number == pick }) { restore(v) } }.disabled(pick == nil) }
                #endif
            }
        }
        #if os(macOS)
        .frame(width: 720, height: 520)
        #endif
        .onAppear { versions = (app.attempt { try app.core.history(id: id) } ?? []).filter { !$0.title.isEmpty || !$0.body.isEmpty }; pick = versions.first?.number }
    }
    private func stamp(_ v: Version) -> String { v.at.date.formatted(.dateTime.month().day().hour().minute(.twoDigits).locale(Locale(identifier: "zh_CN"))) }
    private func page(_ v: Version) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if !v.title.isEmpty { Text(v.title).font(.title2.bold()) }
                Text(v.body).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            }.padding().frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private func restore(_ v: Version) { before(); app.change { try app.core.restore(id: id, version: v.number) }; app.show("已恢复,原内容仍在历史里"); dismiss() }
}

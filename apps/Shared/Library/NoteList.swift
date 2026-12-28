import SwiftUI

/// 排序、分组与版式,所有窗口共用一份。
struct ViewOptions: DynamicProperty {
    @AppStorage("gallery") var gallery = false
    @AppStorage("sort") var sort = SortKey.modified
    @AppStorage("ascending") var ascending = false
    @AppStorage("byDate") var byDate = true
}

struct SortItems: View {
    var options = ViewOptions()
    var body: some View {
        Picker("排序方式", systemImage: "arrow.up.arrow.down", selection: options.$sort) { ForEach(SortKey.allCases, id: \.self) { Text($0.name).tag($0) } }.pickerStyle(.menu)
        Picker("顺序", systemImage: "arrow.up.and.down.text.horizontal", selection: options.$ascending) {
            Text(options.sort == .title ? "升序" : "从新到旧").tag(false)
            Text(options.sort == .title ? "降序" : "从旧到新").tag(true)
        }.pickerStyle(.menu)
        Toggle("按日期分组", systemImage: "calendar", isOn: options.$byDate).disabled(options.sort == .title)
    }
}

/// 一个文件夹里的笔记,列表或画廊。
struct NoteList: View {
    var filter: Filter
    var compact = false
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    private var options = ViewOptions()
    @State private var picking = false
    @State private var query = ""
    @State private var searching = false
    /// 最后显示的那一篇。它被删掉或移走后,接着显示原来位置上的下一篇。
    @State private var last: String?

    private var needle: Binding<String> { compact ? $query : Bindable(router).query }
    private var seeking: Bool { !needle.wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        content
            .navigationTitle(picking && !router.selection.isEmpty ? "已选 \(router.selection.count) 篇" : seeking ? "搜索结果" : app.title(filter))
            #if os(macOS)
            .navigationSubtitle(seeking ? "" : "\(app.list(filter).count) 篇笔记")
            .toolbar { ToolbarItem { menu } }
            .onDeleteCommand { delete() }
            #else
            .toolbar { tools }
            .modifier(CompactSearch(on: compact, query: $query, searching: $searching))
            .environment(\.editMode, .constant(picking ? .active : .inactive))
            #endif
            .dropDestination(for: URL.self) { u, _ in
                let files = u.filter(\.isFileURL)
                importFiles(files, app, folder: folderID)
                return !files.isEmpty
            }
            .onChange(of: filter) { picking = false; first() }
            .onAppear(perform: first)
            .onChange(of: router.selection) { if let n = router.note { last = n } }
            .onChange(of: order) { old, new in
                guard follows, router.selection.isEmpty, let last, let i = old.firstIndex(of: last), !new.contains(last) else { return }
                if let n = new[safe: min(i, new.count - 1)] { router.selection = [n] }
            }
    }
    private var order: [String] { app.groups(app.list(filter), sort: options.sort, ascending: options.ascending, byDate: options.byDate).flatMap { $0.docs.map(\.id) } }
    /// 三栏时右边总显示一篇笔记。
    private var follows: Bool { !compact && !picking && !options.gallery && !seeking }
    private func first() { if follows, router.selection.isEmpty, let d = order.first { router.selection = [d] } }
    private var folderID: String? { if case .folder(let id) = filter { id } else { nil } }

    @ViewBuilder private var content: some View {
        if compact, searching || seeking { SearchPage(query: $query) } else if seeking { SearchPage(query: needle) } else {
            let groups = app.groups(app.list(filter), sort: options.sort, ascending: options.ascending, byDate: options.byDate)
            if groups.isEmpty { empty } else if options.gallery, !picking { Gallery(groups: groups) } else { list(groups) }
        }
    }
    private var empty: some View {
        ContentUnavailableView(filter == .trash ? "没有最近删除的笔记" : "没有笔记", systemImage: filter == .trash ? "trash" : "note.text").frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func list(_ groups: [DocGroup]) -> some View {
        List(selection: Bindable(router).selection) {
            #if os(iOS)
            if compact, !picking { Text("\(app.list(filter).count) 篇笔记").font(.subheadline).foregroundStyle(.secondary).listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 0)) }
            #endif
            if filter == .trash { Text("恢复后的笔记会回到原来的文件夹。").font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear).listRowSeparator(.hidden).selectionDisabled() }
            ForEach(groups) { g in
                Section {
                    ForEach(g.docs) { d in NoteRow(doc: d, picking: picking, compact: compact, created: options.sort == .created, folder: folderID == nil).tag(d.id) }
                } header: { if !g.id.isEmpty { GroupTitle(g.id) } }
            }
        }
        #if os(macOS)
        .listStyle(.inset)
        .contextMenu(forSelectionType: String.self) { ids in if !ids.isEmpty { DocMenu(ids: ids) } }
        #else
        .modifier(RowStyle(compact: compact))
        #endif
        .animation(.default, value: groups.map { $0.docs.map(\.id) })
    }

    private func delete() {
        guard !router.selection.isEmpty else { return }
        if filter == .trash { app.purging = router.selection } else { router.trash(router.selection, app) }
    }

    private var menu: some View {
        Menu {
            Picker("版式", selection: options.$gallery) {
                Label("以列表显示", systemImage: "list.bullet").tag(false)
                Label("以画廊显示", systemImage: "square.grid.2x2").tag(true)
            }.pickerStyle(.inline).labelsHidden()
            #if os(iOS)
            if !app.list(filter).isEmpty { Button("选择笔记", systemImage: "checkmark.circle") { router.selection = []; withAnimation { picking = true } } }
            #endif
            Section { SortItems() }
            if let id = folderID, let f = app.folder(id) { Section { FolderMenu(folder: f) } }
            if filter == .trash, !app.list(.trash).isEmpty { Button("全部永久删除…", systemImage: "trash", role: .destructive) { app.purging = Set(app.list(.trash).map(\.id)) } }
        } label: { Label("显示选项", systemImage: "ellipsis") }
        .menuIndicator(.hidden)
    }

    #if os(iOS)
    @ToolbarContentBuilder private var tools: some ToolbarContent {
        if picking {
            let all = Set(app.list(filter).map(\.id))
            ToolbarItem(placement: .topBarLeading) { Button(router.selection == all ? "取消全选" : "全选") { router.selection = router.selection == all ? [] : all } }
            ToolbarItem(placement: .topBarTrailing) { Button("完成") { router.selection = []; withAnimation { picking = false } } }
            ToolbarItemGroup(placement: .bottomBar) {
                if filter == .trash {
                    Button("恢复") { let ids = router.selection; app.change { for id in ids { try app.core.untrash(id: id) } }; finish() }
                } else {
                    MoveMenu(ids: router.selection) { picking = false }
                }
                Spacer()
                Button("删除", role: .destructive) { delete(); if filter != .trash { finish() } }
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) { menu }
            if compact { BottomBar() }
        }
    }
    private func finish() { router.selection = []; withAnimation { picking = false } }
    #endif
}

/// 列表里的一行:标题,下面是时间与正文开头。
struct NoteRow: View {
    var doc: DocSummary
    var picking = false
    var compact = false
    var created = false
    var folder = false
    /// 搜索命中的片段。
    var snippet: String?
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router

    var body: some View {
        #if os(macOS)
        label.padding(.vertical, 4).draggable(doc.id)
        #else
        let on = !compact && !picking && router.selection.contains(doc.id)
        Group { if picking { label } else { Button { router.open(doc.id) } label: { label.contentShape(Rectangle()) }.buttonStyle(.plain) } }
            .foregroundStyle(on ? .white : .primary)
            .modifier(SelectedRow(on: on, compact: compact))
            .draggable(doc.id)
            .contextMenu { DocMenu(ids: [doc.id]) }
            .swipeActions(edge: .leading) {
                if doc.trashed != nil { Button("恢复", systemImage: "arrow.uturn.backward") { app.change { try app.core.untrash(id: doc.id) } }.tint(.blue) } else {
                    Button(doc.meta.favorite ? "取消置顶" : "置顶", systemImage: doc.meta.favorite ? "pin.slash.fill" : "pin.fill") { app.edit(doc.id) { $0.favorite.toggle() } }.tint(.orange)
                }
            }
            .swipeActions(edge: .trailing) {
                // 永久删除还要确认,所以不用会让这一行先消失的 destructive。
                Button("删除", systemImage: "trash.fill") { if doc.trashed != nil { app.purging = [doc.id] } else { router.trash([doc.id], app) } }.tint(.red)
                if doc.trashed == nil { Button("移动", systemImage: "folder.fill") { app.moving = [doc.id] }.tint(.indigo) }
            }
        #endif
    }

    private var label: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(doc.title).font(.headline).lineLimit(1)
                HStack(spacing: 7) {
                    Text((created ? doc.created : doc.modified).short).layoutPriority(1)
                    Text(snippet ?? doc.excerpt).opacity(0.65)
                }.font(.subheadline).lineLimit(1)
                if folder, let f = app.folder(doc.meta.folder) { Label(f.name, systemImage: "folder").font(.subheadline).labelStyle(TightLabel()).opacity(0.65).lineLimit(1) }
            }
            Spacer(minLength: 0)
            if let p = doc.image, let u = app.assetURL(p), u.pathExtension != "svg", let img = ImageCache.shared.image(u, max: 160) {
                Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fill).frame(width: 40, height: 40).clipShape(.rect(cornerRadius: 5))
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// 列表里的日期与分组标题。系统默认是灰色小字,这里要黑色粗体。
struct GroupTitle: View {
    var text: String
    init(_ t: String) { text = t }
    var body: some View {
        #if os(macOS)
        Text(text).font(.headline).foregroundStyle(Color.primary)
        #else
        Text(text).font(.title3.bold()).foregroundStyle(Color.primary).textCase(nil)
        #endif
    }
}

private struct TightLabel: LabelStyle {
    func makeBody(configuration c: Configuration) -> some View { HStack(spacing: 4) { c.icon.imageScale(.small); c.title } }
}

/// 搜索:没输入时给几条建议,输入后列出命中的笔记。
struct SearchPage: View {
    @Binding var query: String
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.dismissSearch) private var dismiss
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var width
    private var compact: Bool { width == .compact }
    #else
    private let compact = false
    #endif
    var body: some View {
        if query.trimmingCharacters(in: .whitespaces).isEmpty {
            List {
                Section { SearchTips { dismiss() } } header: { GroupTitle("建议") }
            }
        } else {
            let hits = app.core.search(query: query).filter { app.byID[$0.id] != nil }
            if hits.isEmpty { ContentUnavailableView.search(text: query).frame(maxWidth: .infinity, maxHeight: .infinity) } else {
                List(selection: Bindable(router).selection) {
                    Section { ForEach(hits, id: \.id) { h in if let d = app.byID[h.id] { NoteRow(doc: d, compact: compact, folder: true, snippet: h.snippet.isEmpty ? nil : h.snippet.replacingOccurrences(of: "\n", with: " ")).tag(d.id) } } } header: { GroupTitle("\(hits.count) 篇笔记") }
                }
                #if os(macOS)
                .listStyle(.inset)
                .contextMenu(forSelectionType: String.self) { ids in if !ids.isEmpty { DocMenu(ids: ids) } }
                #endif
            }
        }
    }
}

struct SearchTips: View {
    var picked: () -> Void = {}
    @Environment(Router.self) private var router
    var body: some View {
        ForEach(Filter.Kind.allCases, id: \.self) { k in tip(k.name, k.symbol, .kind(k)) }
        tip("含标签的笔记", "number", .tagged)
    }
    private func tip(_ name: String, _ symbol: String, _ f: Filter) -> some View {
        Button { picked(); router.show(f) } label: { Label { Text(name).foregroundStyle(.primary) } icon: { Image(systemName: symbol).foregroundStyle(Color(Look.control)) } }
    }
}

#if os(iOS)
private struct CompactSearch: ViewModifier {
    var on: Bool
    @Binding var query: String
    @Binding var searching: Bool
    func body(content: Content) -> some View {
        if on { content.searchable(text: $query, isPresented: $searching, prompt: "搜索").navigationBarTitleDisplayMode(.large) } else { content.navigationBarTitleDisplayMode(.inline) }
    }
}
private struct RowStyle: ViewModifier {
    var compact: Bool
    func body(content: Content) -> some View { if compact { content.listStyle(.insetGrouped).listSectionSpacing(.compact) } else { content.listStyle(.plain) } }
}
private struct SelectedRow: ViewModifier {
    var on: Bool, compact: Bool
    func body(content: Content) -> some View {
        if compact { content } else {
            content.padding(.horizontal, 6).listRowBackground(RoundedRectangle(cornerRadius: 12).fill(on ? Color(Look.accent) : .clear).padding(.horizontal, 8))
        }
    }
}
#endif

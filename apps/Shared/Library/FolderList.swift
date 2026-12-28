import SwiftUI

/// 文件夹。Mac 与 iPad 上是左侧栏,iPhone 上是第一页。
struct FolderList: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @AppStorage("counts") private var counts = true
    @State private var editing = false
    @State private var query = ""
    @State private var searching = false
    var compact = false

    var body: some View {
        #if os(iOS)
        if compact {
            Group {
                if searching || !query.isEmpty { SearchPage(query: $query) } else { list.listStyle(.insetGrouped) }
            }
            .searchable(text: $query, isPresented: $searching, prompt: "搜索")
            .navigationTitle("文件夹")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) { tools; edit }
                BottomBar()
            }
        } else {
            list.listStyle(.sidebar).toolbar { ToolbarItemGroup(placement: .topBarTrailing) { edit; tools } }
        }
        #else
        list.listStyle(.sidebar)
            .toolbar { ToolbarItem { Button("新建文件夹", systemImage: "folder.badge.plus") { app.newFolder(in: nil) }.help("新建文件夹") } }
        #endif
    }

    #if os(iOS)
    @ViewBuilder private var tools: some View {
        Button("新建文件夹", systemImage: "folder.badge.plus") { app.newFolder(in: nil) }
        Button("设置", systemImage: "gearshape") { router.settings = true }
    }
    @ViewBuilder private var edit: some View { if !app.folders.isEmpty { Button(editing ? "完成" : "编辑") { withAnimation { editing.toggle() } } } }
    #endif

    private var list: some View {
        List(selection: compact ? .constant(nil) : Binding(get: { router.filter }, set: { if let f = $0 { router.show(f) } })) {
            Section {
                row(.all)
                row(.unfiled)
                ForEach(app.children(nil)) { FolderNode(folder: $0, row: row) }
                if !app.list(.trash).isEmpty { row(.trash) }
            }
            let tags = app.tags
            if !tags.isEmpty {
                Section("标签") {
                    FlowLayout(spacing: 7) {
                        TagChip(name: "所有标签", on: router.filter == .tagged) { router.show(.tagged) }
                        ForEach(tags, id: \.0) { t in TagChip(name: "#" + t.0, on: router.filter == .tag(t.0)) { router.show(.tag(t.0)) } }
                    }
                    .padding(.vertical, 4)
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 0, leading: compact ? 0 : 8, bottom: 0, trailing: 0))
                    .selectionDisabled()
                }
            }
        }
    }

    private func row(_ f: Filter) -> AnyView {
        let symbol = switch f { case .trash: "trash"; default: "folder" }
        let label = HStack {
            Label { Text(app.title(f)).lineLimit(1) } icon: { Image(systemName: symbol).foregroundStyle(Color(Look.accent)) }
            Spacer(minLength: 6)
            if editing, case .folder(let id) = f, let folder = app.folder(id) {
                Menu { FolderMenu(folder: folder) } label: { Image(systemName: "ellipsis.circle").foregroundStyle(Color(Look.control)) }.accessibilityLabel("「\(folder.name)」的操作")
            } else if counts { Text("\(app.list(f).count)").foregroundStyle(.secondary).monospacedDigit() }
        }
        return AnyView(Group { if compact, !editing { NavigationLink(value: Router.Step.list(f)) { label } } else { label.tag(f) } }
            .contextMenu { if case .folder(let id) = f, let folder = app.folder(id) { FolderMenu(folder: folder) } }
            .dropDestination(for: String.self) { ids, _ in drop(Set(ids), f) })
    }

    private func drop(_ ids: Set<String>, _ f: Filter) -> Bool {
        let ids = ids.filter { app.byID[$0] != nil }
        guard !ids.isEmpty else { return false }
        switch f {
        case .folder(let id): app.edit(ids) { $0.folder = id }
        case .unfiled: app.edit(ids) { $0.folder = nil }
        case .trash: router.trash(ids, app)
        default: return false
        }
        return true
    }
}

extension AppModel {
    /// 直接下级。上级已经不在的文件夹放在最上层。
    func children(_ id: String?) -> [Folder] {
        folders.filter { f in id == nil ? folder(f.parent) == nil : f.parent == id }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

private struct FolderNode: View {
    var folder: Folder
    var row: (Filter) -> AnyView
    @Environment(AppModel.self) private var app
    @State private var open = true
    var body: some View {
        let kids = app.children(folder.id)
        if kids.isEmpty { row(.folder(folder.id)) } else {
            DisclosureGroup(isExpanded: $open) { ForEach(kids) { FolderNode(folder: $0, row: row) } } label: { row(.folder(folder.id)) }
        }
    }
}

struct TagChip: View {
    var name: String
    var on: Bool
    var act: () -> Void
    var body: some View {
        Button(action: act) {
            Text(name).font(.callout).lineLimit(1).foregroundStyle(Color(on ? Look.onControl : Look.text)).padding(.horizontal, 10).padding(.vertical, 5)
                .background(on ? AnyShapeStyle(Color(Look.control)) : AnyShapeStyle(.primary.opacity(0.09)), in: .rect(cornerRadius: 8)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}

#if os(iOS)
/// iPhone 底部:搜索框与新建。旧系统的搜索框在标题下面,这里只有新建。
struct BottomBar: ToolbarContent {
    var body: some ToolbarContent {
        if #available(iOS 26, *) {
            DefaultToolbarItem(kind: .search, placement: .bottomBar)
            ToolbarSpacer(.flexible, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) { ComposeButton() }
        } else {
            ToolbarItemGroup(placement: .bottomBar) { Spacer(); ComposeButton() }
        }
    }
}
#endif

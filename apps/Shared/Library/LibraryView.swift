import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    var filter: Filter
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.horizontalSizeClass) private var width
    @State private var emptying = false
    @State private var picked: Set<String> = []
    /// 按住 Shift 连选时的起点。
    @State private var anchor: String?
    /// 选到两篇时自动进入,之后单击就是增减选择;全部取消或点「完成」才退出。
    @State private var editing = false
    @State private var purging = false
    @FocusState private var typing: Bool

    /// 搜索框只在「所有笔记」里。
    private var seeking: Bool { filter == .all && !router.query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        // 搜索只是换一批笔记,版式和多选都与平时相同。
        let docs = seeking ? app.core.search(query: router.query).compactMap { app.byID[$0.id] } : app.list(filter)
        #if os(iOS)
        if width == .compact {
            list(docs).modifier(PhoneTitle(title: editing ? "已选 \(picked.count) 篇" : app.title(filter), editing: editing)).toolbar { phoneTools(docs) }
                .modifier(PhoneSearch(on: filter == .all))
        } else { list(docs) }
        #else
        list(docs)
        #endif
    }

    #if os(iOS)
    @ToolbarContentBuilder private func phoneTools(_ docs: [DocSummary]) -> some ToolbarContent {
        if editing {
            let all = picked.count == docs.count
            ToolbarItem(placement: .topBarLeading) { Button(all ? "取消全选" : "全选") { pick(all ? [] : Set(docs.map(\.id))) } }
            ToolbarItem(placement: .topBarTrailing) { Button("完成") { pick([]) } }
            ToolbarItemGroup(placement: .bottomBar) { batch }
        } else {
            if filter == .trash, !docs.isEmpty { ToolbarItem(placement: .topBarTrailing) { Button("清空", role: .destructive) { emptying = true } } }
            if filter != .trash { PhoneBar(app: app, router: router, filter: filter) }
        }
    }
    #endif

    private func list(_ docs: [DocSummary]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if width != .compact { bar(empty: docs.isEmpty).opacity(editing ? 0 : 1).allowsHitTesting(!editing).accessibilityHidden(editing) }
                if case .folder(let id) = filter {
                    let kids = app.folders.filter { $0.parent == id }
                    if !kids.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
                            ForEach(kids) { f in
                                Button { router.go(.library(.folder(f.id))) } label: { FolderChip(folder: f) }.buttonStyle(.plain).contextMenu { FolderMenu(folder: f) }
                            }
                        }
                    }
                }
                if !docs.isEmpty { cards(docs) }
            }
            .padding(width == .compact ? 16 : 24).padding(.bottom, width == .compact ? 0 : 60)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .overlay(alignment: .top) {
            if editing, width != .compact { editBar(docs).padding(.horizontal, 18).padding(.top, 12).transition(.move(edge: .top).combined(with: .opacity)) }
        }
        .sensoryFeedback(.selection, trigger: picked)
        // 笔记被同步删除或移走后,不留下看不见的选择。
        .onChange(of: docs.map(\.id)) { _, ids in
            let left = picked.intersection(ids)
            if left != picked { pick(left) }
        }
        .confirmationDialog("彻底删除选中的 \(picked.count) 篇笔记?", isPresented: $purging) {
            Button("彻底删除 \(picked.count) 篇", role: .destructive) { for id in picked { app.attempt { try app.core.purge(id: id) }; router.forget(id) }; app.reload(); pick([]) }
        } message: { Text("所有已配对设备上的副本和历史版本也会删除,无法恢复。") }
        .overlay { if docs.isEmpty, !hasSubfolders { EmptyHint(emptyText).allowsHitTesting(false) } }
        .dropDestination(for: URL.self) { u, _ in importFiles(u.filter(\.isFileURL), app, folder: folderID); return true }
        .confirmationDialog("彻底删除回收站里的全部笔记?", isPresented: $emptying) {
            Button("彻底删除 \(docs.count) 篇", role: .destructive) { for d in docs { app.attempt { try app.core.purge(id: d.id) }; router.forget(d.id) }; app.reload() }
        } message: { Text("所有已配对设备上的副本和历史版本也会删除,无法恢复。") }
    }

    private var hasSubfolders: Bool { folderID.map { id in app.folders.contains { $0.parent == id } } ?? false }
    private var emptyText: String {
        if seeking { return "没有找到" }
        return switch filter {
        case .trash: "回收站是空的"
        case .favorites: "还没有收藏"
        case .folder: "这里还没有笔记"
        default: "还没有笔记"
        }
    }
    private var folderID: String? { if case .folder(let i) = filter { i } else { nil } }

    private func bar(empty: Bool) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(app.title(filter)).font(.system(size: 26, weight: .bold)).foregroundStyle(Flux.ink).lineLimit(1)
            }
            Spacer()
            if filter == .all { searchField }
            if filter == .trash, !empty { Button("清空", systemImage: "trash", role: .destructive) { emptying = true }.buttonStyle(ChipButtonStyle()).help("彻底删除回收站里的全部笔记") }
            if !router.showsSidebar, filter != .trash {
                Button { if let id = app.newDoc(in: filter) { router.go(.doc(id)) } } label: { Label("新笔记", systemImage: "plus") }.buttonStyle(ChipButtonStyle())
            }
        }
    }

    private var searchField: some View {
        @Bindable var router = router
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundStyle(Flux.faint)
            TextField("搜索", text: $router.query).textFieldStyle(.plain).font(.system(size: 14)).focused($typing)
                .onExitCommandCompat { router.query = ""; typing = false }
            if !router.query.isEmpty {
                Button { router.query = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(Flux.faint) }.buttonStyle(.plain).accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 12).frame(width: 240, height: 34).fluxTint(radius: 17)
        .onChange(of: router.seeking, initial: true) { _, on in if on { typing = true; router.seeking = false } }
    }

    private func cards(_ docs: [DocSummary]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: width == .compact ? 150 : 200), spacing: 14)], spacing: 14) { ForEach(docs) { d in link(d, docs) } }
    }

    @ViewBuilder private func link(_ d: DocSummary, _ docs: [DocSummary]) -> some View {
        let on = picked.contains(d.id)
        let face = DocCard(doc: d).modifier(PickMark(on: on))
        #if os(macOS)
        let group = on && picked.count > 1
        Button { click(d.id, docs.map(\.id)) } label: { face }.buttonStyle(CardPress())
            .contextMenu { if group { batch } else { DocActions(id: d.id) } }
            // 拖动选中的任意一张,就是拖动全部选中的笔记。
            .draggable((group ? Array(picked) : [d.id]).map { "doc:" + $0 }.joined(separator: "\n"))
            .accessibilityAddTraits(on ? .isSelected : [])
        #else
        HoldCard(tap: { if picked.isEmpty { router.go(.doc(d.id)) } else { toggle(d.id) } }, hold: { toggle(d.id) }) { face }
            .accessibilityAddTraits(on ? .isSelected : [])
        #endif
    }

    // MARK: 多选

    private func pick(_ ids: Set<String>) {
        withAnimation(.snappy) {
            picked = ids
            if ids.count > (width == .compact ? 0 : 1) { editing = true } else if ids.isEmpty { editing = false; anchor = nil }
        }
    }

    private func toggle(_ id: String) {
        anchor = id
        pick(picked.symmetricDifference([id]))
    }

    #if os(macOS)
    private func click(_ id: String, _ order: [String]) {
        let keys = NSEvent.modifierFlags
        if keys.contains(.shift), let a = anchor.flatMap({ order.firstIndex(of: $0) }), let b = order.firstIndex(of: id) {
            let range = Set(order[min(a, b)...max(a, b)])
            pick(keys.contains(.command) ? picked.union(range) : range)
        } else if keys.contains(.shift) || keys.contains(.command) || editing {
            toggle(id)
        } else {
            pick([])
            router.go(.doc(id))
        }
    }
    #endif

    private func editBar(_ docs: [DocSummary]) -> some View {
        let all = picked.count == docs.count
        return HStack(spacing: 6) {
            Text("已选 \(picked.count) 篇").font(.system(size: 14, weight: .semibold).monospacedDigit()).foregroundStyle(Flux.ink).lineLimit(1).fixedSize().padding(.leading, 10)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Button(all ? "取消全选" : "全选", systemImage: all ? "circle.dashed" : "checkmark.circle") { pick(all ? [] : Set(docs.map(\.id))) }.help(all ? "取消全选" : "全选")
                batch
            }
            .labelStyle(.iconOnly).menuStyle(.button).buttonStyle(ChipButtonStyle()).menuIndicator(.hidden)
            Button("完成") { pick([]) }.buttonStyle(GlowButtonStyle(compact: true)).keyboardShortcut(.cancelAction).fixedSize()
        }
        .padding(7).fluxCard(24, fill: Flux.raised, lifted: true)
    }

    /// 对全部选中笔记的动作,编辑栏与 Mac 右键菜单共用。
    @ViewBuilder private var batch: some View {
        if filter == .trash {
            Button("恢复", systemImage: "arrow.uturn.backward") { app.change { for id in picked { try app.core.untrash(id: id) } }; pick([]) }.help("恢复")
            Button("彻底删除", systemImage: "trash.slash", role: .destructive) { purging = true }.help("彻底删除")
        } else {
            let starred = picked.allSatisfy { app.byID[$0]?.meta.favorite == true }
            Button(starred ? "取消收藏" : "收藏", systemImage: starred ? "star.slash" : "star") { app.edit(picked) { $0.favorite = !starred } }.help(starred ? "取消收藏" : "收藏")
            Menu("移动到", systemImage: "folder") {
                if picked.contains(where: { app.byID[$0]?.meta.folder != nil }) { Button("移出文件夹") { app.edit(picked) { $0.folder = nil }; pick([]) } }
                ForEach(app.folders) { f in Button(app.path(f)) { app.edit(picked) { $0.folder = f.id }; pick([]) } }
            }.fixedSize().help("移动到")
            Button("移到回收站", systemImage: "trash", role: .destructive) { app.change { for id in picked { try app.core.trash(id: id) } }; pick([]) }.help("移到回收站")
        }
    }
}

/// 选中的卡片:一圈墨色描边,左上角一个对勾。
private struct PickMark: ViewModifier {
    var on: Bool
    func body(content: Content) -> some View {
        content
            .overlay { if on { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Flux.ink, lineWidth: 2) } }
            .overlay(alignment: .topLeading) {
                if on {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(Flux.raised).frame(width: 22, height: 22)
                        .background(Circle().fill(Flux.ink)).overlay(Circle().strokeBorder(Flux.raised, lineWidth: 1.5)).offset(x: -6, y: -6)
                        .transition(.scale.combined(with: .opacity)).accessibilityHidden(true)
                }
            }
    }
}

#if os(iOS)
/// 手机上用系统的搜索框,常驻在标题下面。
private struct PhoneSearch: ViewModifier {
    var on: Bool
    @Environment(Router.self) private var router
    func body(content: Content) -> some View {
        @Bindable var router = router
        if on { content.searchable(text: $router.query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索") } else { content }
    }
}

private struct PhoneTitle: ViewModifier {
    var title: String
    var editing: Bool
    func body(content: Content) -> some View {
        content.navigationTitle(title).navigationBarTitleDisplayMode(.inline).navigationBarBackButtonHidden(editing)
    }
}

/// 点按打开,长按选中。用手势而不是按钮,长按松手时才不会又触发一次点按。
private struct HoldCard<V: View>: View {
    var tap: () -> Void
    var hold: () -> Void
    @ViewBuilder var content: () -> V
    @State private var down = false
    var body: some View {
        content()
            .scaleEffect(down ? 0.98 : 1).animation(.snappy(duration: 0.15), value: down)
            .contentShape(Rectangle())
            .onTapGesture(perform: tap)
            .onLongPressGesture(minimumDuration: 0.4, perform: hold, onPressingChanged: { down = $0 })
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, tap).accessibilityAction(named: "选择", hold)
    }
}
#endif

struct CardPress: ButtonStyle {
    func makeBody(configuration c: Configuration) -> some View { Face(c: c) }
    private struct Face: View {
        let c: Configuration
        @State private var hover = false
        var body: some View {
            c.label.scaleEffect(c.isPressed ? 0.98 : hover ? 1.012 : 1).onHover { hover = $0 }.animation(.snappy(duration: 0.2), value: hover).animation(.snappy(duration: 0.15), value: c.isPressed)
        }
    }
}

struct DocCard: View {
    var doc: DocSummary
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let art = doc.image {
                Color.clear.frame(height: 116).overlay { AssetImage(path: art, max: 700, fill: true) }.clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                // 没有标题的笔记直接露出正文。
                if !doc.meta.title.isEmpty {
                    Text(doc.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Flux.ink).lineLimit(2).multilineTextAlignment(.leading)
                } else if !doc.preview.isEmpty {
                    Text(doc.preview).font(.system(size: 14)).foregroundStyle(Flux.ink).lineSpacing(3).lineLimit(doc.image == nil ? 9 : 4).multilineTextAlignment(.leading)
                } else if doc.image == nil {
                    Text(doc.title).font(.system(size: 14)).foregroundStyle(Flux.faint)
                }
                Spacer(minLength: 0)
                if doc.meta.favorite { Image(systemName: "star.fill").font(.system(size: 10)).foregroundStyle(Glow.amber.deep).accessibilityLabel("已收藏") }
            }
            if !doc.meta.title.isEmpty, !doc.preview.isEmpty { Text(doc.preview).font(.system(size: 12.5)).foregroundStyle(Flux.soft).lineSpacing(3).lineLimit(doc.image == nil ? 8 : 4).multilineTextAlignment(.leading) }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Text(doc.modified.ago)
                if let t = doc.allTags.first { Text("#" + t).foregroundStyle(Glow.of(t).deep).lineLimit(1) }
            }.font(.system(size: 11)).foregroundStyle(Flux.faint)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .topLeading).frame(height: 236, alignment: .top)
        .fluxCard(22)
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

struct FolderChip: View {
    @Environment(AppModel.self) private var app
    var folder: Folder
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder").foregroundStyle(Flux.soft)
            Text(folder.name).font(.system(size: 14, weight: .medium)).foregroundStyle(Flux.ink).lineLimit(1)
            Spacer()
            Text("\(app.list(.folder(folder.id)).count)").font(.system(size: 12)).foregroundStyle(Flux.faint)
        }.padding(12).fluxCard(16)
    }
}

// MARK: - 菜单

struct DocActions: View {
    var id: String
    var before: () -> Void = {}
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    var body: some View {
        if let d = app.byID[id] {
            if d.trashed != nil {
                Button("恢复", systemImage: "arrow.uturn.backward") { app.change { try app.core.untrash(id: id) } }
                Button("彻底删除", systemImage: "trash.slash", role: .destructive) { app.purging = id }
            } else {
                Button(d.meta.favorite ? "取消收藏" : "收藏", systemImage: d.meta.favorite ? "star.slash" : "star") { app.edit(id) { $0.favorite.toggle() } }
                #if os(macOS)
                Button("在新标签页打开", systemImage: "plus.rectangle.on.rectangle") { router.newTab(.doc(id)) }
                #endif
                Menu("移动到", systemImage: "folder") {
                    if d.meta.folder != nil { Button("移出文件夹") { app.edit(id) { $0.folder = nil } } }
                    ForEach(app.folders) { f in Button(app.path(f)) { app.edit(id) { $0.folder = f.id } } }
                }
                Button("创建副本", systemImage: "plus.square.on.square") { before(); app.change { try app.core.duplicate(id: id, title: d.meta.title.isEmpty ? "" : d.title + " 副本") } }
                Divider()
                Menu("导出", systemImage: "square.and.arrow.up") {
                    Button("Markdown") { before(); Exporter.export(id, "md", app) }
                    Button("TextBundle") { before(); Exporter.export(id, "textbundle", app) }
                    Button("HTML") { before(); Exporter.export(id, "html", app) }
                    Button("打印或存为 PDF…") { before(); Exporter.printDoc(id, app) }
                }
                #if os(macOS)
                Button("在访达中显示", systemImage: "finder") { if let p = app.core.filePath(id: id) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) } }
                #endif
                Divider()
                Button("移到回收站", systemImage: "trash", role: .destructive) { before(); app.change { try app.core.trash(id: id) }; if router.route == .doc(id) { if router.canBack { router.back() } else { router.go(.library(.all)) } } }
            }
        }
    }
}

extension AppModel {
    func path(_ f: Folder) -> String {
        var parts = [f.name], p = folder(f.parent), hops = 0
        while let x = p, hops < 20 { parts.insert(x.name, at: 0); p = folder(x.parent); hops += 1 }
        return parts.joined(separator: " / ")
    }
}

struct FolderMenu: View {
    var folder: Folder
    @Environment(AppModel.self) private var app
    var body: some View {
        Button("重命名…", systemImage: "pencil") { app.rename(folder) }
        Button("新建子文件夹", systemImage: "folder.badge.plus") { app.newFolder(in: folder.id) }
        Menu("移动到", systemImage: "folder") {
            Button("最上层") { var f = folder; f.parent = nil; app.change { try app.core.updateFolder(folder: f) } }
            ForEach(app.folders.filter { $0.id != folder.id }) { t in Button(app.path(t)) { var f = folder; f.parent = t.id; app.change { try app.core.updateFolder(folder: f) } } }
        }
        Button("删除文件夹", systemImage: "trash", role: .destructive) { app.deletingFolder = folder }
    }
}

let importTypes: [UTType] = [.folder, .plainText, UTType(filenameExtension: "md") ?? .plainText, UTType("org.textbundle.package") ?? .package, .package]

@MainActor func importFiles(_ urls: [URL], _ app: AppModel, folder: String?) {
    var n = 0
    for u in urls {
        let scoped = u.startAccessingSecurityScopedResource()
        defer { if scoped { u.stopAccessingSecurityScopedResource() } }
        n += app.attempt { try app.core.importPath(path: u.path, folder: folder).count } ?? 0
    }
    app.reload()
    if n > 0 { app.show("已导入 \(n) 篇笔记") } else if !urls.isEmpty, app.toast == nil { app.show("没有找到 Markdown 笔记") }
}

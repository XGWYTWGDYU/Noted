import SwiftUI
import UniformTypeIdentifiers

/// 一篇或几篇笔记的菜单,列表的右键菜单、多选操作和编辑页的「更多」共用。
struct DocMenu: View {
    var ids: Set<String>
    var before: () -> Void = {}
    var pins = true
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    var body: some View {
        let docs = ids.compactMap { app.byID[$0] }
        if docs.allSatisfy({ $0.trashed != nil }) {
            Button("恢复", systemImage: "arrow.uturn.backward") { app.change { for id in ids { try app.core.untrash(id: id) } } }
            Button("永久删除", systemImage: "trash", role: .destructive) { app.purging = ids }
        } else {
            if pins {
                let on = docs.allSatisfy(\.meta.favorite)
                Button(on ? "取消置顶" : "置顶", systemImage: on ? "pin.slash" : "pin") { before(); app.edit(ids) { $0.favorite = !on } }
            }
            MoveMenu(ids: ids, before: before)
            if let d = docs.first, docs.count == 1 {
                Button("复制一份", systemImage: "plus.square.on.square") {
                    before()
                    if let new = app.change({ try app.core.duplicate(id: d.id, title: d.meta.title.isEmpty ? "" : d.meta.title + " 副本") }) { router.open(new) }
                }
                Button("拷贝笔记链接", systemImage: "link") { Pasteboard.copy(d.meta.title.isEmpty ? "noted://doc/\(d.id)" : "[[\(d.meta.title)]]") }
                Menu("共享与导出", systemImage: "square.and.arrow.up") { ExportItems(id: d.id, before: before) }
            }
            Divider()
            Button("删除", systemImage: "trash", role: .destructive) { before(); router.trash(ids, app) }
        }
    }
}

struct MoveMenu: View {
    var ids: Set<String>
    var before: () -> Void = {}
    @Environment(AppModel.self) private var app
    var body: some View {
        Menu("移动到", systemImage: "folder") {
            Button("笔记") { before(); app.move(ids, to: nil) }
            ForEach(app.folders) { f in Button(app.path(f)) { before(); app.move(ids, to: f.id) } }
        }
    }
}

/// 侧滑「移动」弹出的文件夹列表。
private struct MoveSheet: View {
    var ids: Set<String>
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                row("笔记", nil)
                ForEach(app.folders) { row(app.path($0), $0.id) }
            }
            .navigationTitle("移动到")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }.presentationDetents([.medium, .large])
    }
    private func row(_ name: String, _ f: String?) -> some View {
        Button { app.move(ids, to: f); dismiss() } label: {
            Label { Text(name).foregroundStyle(Color.primary) } icon: { Image(systemName: "folder").foregroundStyle(Color(Look.accent)) }
        }
    }
}

struct ExportItems: View {
    var id: String
    var before: () -> Void = {}
    @Environment(AppModel.self) private var app
    var body: some View {
        Button("拷贝为 Markdown", systemImage: "doc.on.doc") { before(); if let s = app.attempt({ try app.core.docMarkdown(id: id) }) { Pasteboard.copy(s); app.show("已拷贝") } }
        Button("导出 Markdown…", systemImage: "arrow.down.doc") { before(); Exporter.export(id, "md", app) }
        Button("导出 TextBundle(含附件)…", systemImage: "shippingbox") { before(); Exporter.export(id, "textbundle", app) }
        Button("导出网页…", systemImage: "globe") { before(); Exporter.export(id, "html", app) }
        Button("打印或存为 PDF…", systemImage: "printer") { before(); Exporter.printDoc(id, app) }
    }
}

struct FolderMenu: View {
    var folder: Folder
    @Environment(AppModel.self) private var app
    var body: some View {
        Button("新建子文件夹", systemImage: "folder.badge.plus") { app.newFolder(in: folder.id) }
        Button("重新命名", systemImage: "pencil") { app.rename(folder) }
        Menu("移动此文件夹", systemImage: "folder") {
            if folder.parent != nil { Button("最上层") { move(nil) } }
            ForEach(app.folders.filter { !app.inside($0, folder) && $0.id != folder.parent }) { t in Button(app.path(t)) { move(t.id) } }
        }
        Button("删除文件夹", systemImage: "trash", role: .destructive) { app.deletingFolder = folder }
    }
    private func move(_ p: String?) { var f = folder; f.parent = p; app.change { try app.core.updateFolder(folder: f) } }
}

extension AppModel {
    func move(_ ids: Set<String>, to f: String?) { edit(ids) { $0.folder = f }; show("已移到「\(folder(f)?.name ?? "笔记")」") }
    /// `f` 是不是 `top` 本身或在它里面。
    func inside(_ f: Folder, _ top: Folder) -> Bool {
        var p: Folder? = f, hops = 0
        while let x = p, hops < 20 { if x.id == top.id { return true }; p = folder(x.parent); hops += 1 }
        return false
    }
}

extension Router {
    /// 移到「最近删除」。列表里紧挨着的下一篇接着显示。
    func trash(_ ids: Set<String>, _ app: AppModel) {
        app.change { for id in ids { try app.core.trash(id: id) } }
        if !selection.isDisjoint(with: ids) { selection = []; opened = false }
        app.show(ids.count == 1 ? "已移到「最近删除」" : "已把 \(ids.count) 篇移到「最近删除」")
    }
}

/// 新建文件夹、重新命名、确认删除,以及底部的提示。整个窗口只挂一份。
struct Dialogs: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    func body(content: Content) -> some View {
        @Bindable var app = app
        content
            .alert(app.folderDraft?.folder == nil ? "新建文件夹" : "重新命名文件夹", isPresented: Binding(get: { app.folderDraft != nil }, set: { if !$0 { app.folderDraft = nil } }), presenting: app.folderDraft) { d in
                TextField("名称", text: $app.folderName)
                Button("取消", role: .cancel) {}
                Button("存储") { app.saveFolder(d) }
            }
            .confirmationDialog("删除「\(app.deletingFolder?.name ?? "")」?", isPresented: Binding(get: { app.deletingFolder != nil }, set: { if !$0 { app.deletingFolder = nil } }), titleVisibility: .visible, presenting: app.deletingFolder) { f in
                Button("删除文件夹", role: .destructive) {
                    if router.filter == .folder(f.id) { router.show(.all) }
                    app.change { try app.core.removeFolder(id: f.id) }
                }
            } message: { _ in Text("里面的笔记不会被删除,会移到上一层。") }
            .confirmationDialog("永久删除 \(app.purging.count) 篇笔记?", isPresented: Binding(get: { !app.purging.isEmpty }, set: { if !$0 { app.purging = [] } }), titleVisibility: .visible) {
                let ids = app.purging
                Button("永久删除", role: .destructive) {
                    router.selection.subtract(ids)
                    app.change { for id in ids { try app.core.purge(id: id) } }
                }
            } message: { Text("所有已配对设备上的这些笔记也会删除,无法撤销。") }
            .sheet(isPresented: Binding(get: { !app.moving.isEmpty }, set: { if !$0 { app.moving = [] } })) { MoveSheet(ids: app.moving) }
            .overlay(alignment: .bottom) {
                if let t = app.toast {
                    Text(t).font(.callout).padding(.horizontal, 18).padding(.vertical, 11).glassCapsule().padding(.bottom, 64).padding(.horizontal, 20)
                        .transition(.move(edge: .bottom).combined(with: .opacity)).allowsHitTesting(false)
                }
            }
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

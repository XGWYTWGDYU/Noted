import SwiftUI
#if os(iOS)
import UIKit
#endif

enum Filter: Hashable {
    case all, favorites, trash
    case folder(String), tag(String)
}

/// 资料库在界面这一侧的镜像。唯一的数据来源是 Rust 核心。
@MainActor @Observable
final class AppModel {
    let core: Noted
    let vault: URL
    private(set) var docs: [DocSummary] = []
    private(set) var byID: [String: DocSummary] = [:]
    private(set) var folders: [Folder] = []
    private(set) var sync: SyncStatus
    /// 每次资料库变化加一,打开着的编辑器据此检查外来改动。
    private(set) var revision = 0
    var toast: String?
    /// 正在新建或重命名的文件夹,以及输入框里的名字;点「保存」之前什么都不写。
    var folderDraft: FolderDraft?
    var folderName = ""
    /// 等待确认彻底删除的笔记。
    var purging: String?
    var deletingFolder: Folder?
    private var bridge: Bridge?
    private var reloadPending = false

    init() throws {
        let fm = FileManager.default
        let env = ProcessInfo.processInfo.environment
        let state: URL, vault: URL
        if let root = env["NOTED_HOME"] {
            vault = URL(fileURLWithPath: root).appending(path: "Notes")
            state = URL(fileURLWithPath: root).appending(path: "State")
        } else {
            state = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appending(path: "Noted")
            #if os(macOS)
            // 不放在「文稿」里:那里可能被 iCloud 接管。
            vault = UserDefaults.standard.string(forKey: "vault").map { URL(fileURLWithPath: $0) } ?? fm.homeDirectoryForCurrentUser.appending(path: "Noted")
            #else
            vault = try fm.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            #endif
        }
        #if os(macOS)
        let device = env["NOTED_NAME"] ?? Host.current().localizedName ?? "Mac"
        #else
        let device = env["NOTED_NAME"] ?? UIDevice.current.name
        #endif
        core = try Noted(vault: vault.path, state: state.path, deviceName: device)
        self.vault = vault
        sync = core.syncStatus()
        let b = Bridge { [weak self] event in Task { @MainActor in self?.handle(event) } }
        bridge = b
        core.setListener(listener: b)
        reload()
        if docs.isEmpty && !UserDefaults.standard.bool(forKey: "welcomed") && env["NOTED_HOME"] == nil { welcome() }
        UserDefaults.standard.set(true, forKey: "welcomed")
        startSync()
    }

    func startSync() { attempt { try core.syncStart() } }

    private func handle(_ e: Event) {
        switch e {
        case .libraryChanged:
            guard !reloadPending else { return }
            reloadPending = true
            Task { try? await Task.sleep(for: .milliseconds(60)); reloadPending = false; reload() }
        case .syncChanged: sync = core.syncStatus()
        case .paired(let name): show("已与「\(name)」配对"); sync = core.syncStatus()
        case .overlap(_, let title): show("「\(title)」在两台设备上改了同一处,两个版本都保留了")
        }
    }

    func reload() {
        docs = core.docs()
        folders = core.folders()
        byID = Dictionary(uniqueKeysWithValues: docs.map { ($0.id, $0) })
        revision += 1
    }

    func show(_ s: String) {
        withAnimation(.snappy) { toast = s }
        Task { try? await Task.sleep(for: .seconds(4)); if toast == s { withAnimation(.snappy) { toast = nil } } }
    }

    /// 执行一项可能失败的操作,失败时把原因告诉用户。
    @discardableResult
    func attempt<T>(_ f: () throws -> T) -> T? {
        do { return try f() } catch {
            show(Self.describe(error))
            return nil
        }
    }

    static func describe(_ e: Error) -> String {
        switch e {
        case NotedError.Io(let m), NotedError.Db(let m), NotedError.Data(let m), NotedError.NotFound(let m), NotedError.Other(let m): m
        default: e.localizedDescription
        }
    }

    /// 写入并立刻刷新,调用方可以马上用到结果。
    @discardableResult
    func change<T>(_ f: () throws -> T) -> T? {
        let r = attempt(f)
        reload()
        return r
    }

    // MARK: 查询

    /// 总是最近更新的在前,`docs` 本身就是这个顺序。
    func list(_ f: Filter) -> [DocSummary] {
        docs.filter { d in
            switch f {
            case .trash: d.trashed != nil
            case .all: d.trashed == nil
            case .favorites: d.trashed == nil && d.meta.favorite
            case .folder(let id): d.trashed == nil && d.meta.folder == id
            case .tag(let t): d.trashed == nil && d.allTags.contains { $0 == t || $0.hasPrefix(t + "/") }
            }
        }
    }

    func folder(_ id: String?) -> Folder? { id.flatMap { i in folders.first { $0.id == i } } }

    var tags: [(String, Int)] {
        var n: [String: Int] = [:]
        for d in docs where d.trashed == nil { for t in d.allTags { n[t, default: 0] += 1 } }
        return n.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { ($0.key, $0.value) }
    }

    func title(_ f: Filter) -> String {
        switch f {
        case .all: "所有笔记"
        case .favorites: "收藏"
        case .trash: "回收站"
        case .folder(let id): folder(id)?.name ?? "文件夹"
        case .tag(let t): "#" + t
        }
    }

    func assetURL(_ path: String) -> URL? { core.assetPath(path: path).map { URL(fileURLWithPath: $0) } }

    func edit(_ id: String, _ f: (inout DocMeta) -> Void) {
        guard var m = byID[id]?.meta else { return }
        f(&m)
        change { try core.setMeta(id: id, m: m) }
    }

    /// 一次改多篇,只刷新一次。
    func edit(_ ids: Set<String>, _ f: (inout DocMeta) -> Void) {
        change {
            for id in ids {
                guard var m = byID[id]?.meta else { continue }
                f(&m)
                try core.setMeta(id: id, m: m)
            }
        }
    }

    // MARK: 动作

    func newFolder(in parent: String?) {
        folderName = ""
        folderDraft = FolderDraft(folder: nil, parent: parent)
    }

    func rename(_ f: Folder) {
        folderName = f.name
        folderDraft = FolderDraft(folder: f, parent: f.parent)
    }

    func saveFolder(_ draft: FolderDraft) {
        let name = folderName.trimmingCharacters(in: .whitespaces)
        if var f = draft.folder {
            guard !name.isEmpty else { return }
            f.name = name
            change { try core.updateFolder(folder: f) }
        } else {
            change { try core.createFolder(name: name.isEmpty ? "新文件夹" : name, parent: draft.parent) }
        }
    }

    func newDoc(in f: Filter = .all) -> String? {
        var folder: String?
        if case .folder(let id) = f { folder = id }
        guard let id = change({ try core.createDoc(title: "", body: "", folder: folder) }) else { return nil }
        if case .tag(let t) = f { edit(id) { $0.tags = [t] } }
        if f == .favorites { edit(id) { $0.favorite = true } }
        return id
    }

    /// 用随手写下的文字新建一篇:全部是正文,不自作主张拆出标题。
    func newDoc(text: String, folder: String?, in f: Filter = .all) -> String? {
        let body = text.trimmingCharacters(in: .newlines)
        guard let id = change({ try core.createDoc(title: "", body: body.allSatisfy(\.isWhitespace) ? "" : body, folder: folder) }) else { return nil }
        if case .tag(let t) = f { edit(id) { $0.tags = [t] } }
        if f == .favorites { edit(id) { $0.favorite = true } }
        return id
    }

    private func welcome() {
        let body = """
        Noted 把每一篇笔记都存成普通的 Markdown 文件。你看到的是卡片,磁盘上的仍是纯文本。

        > [!TIP]
        > 在空行输入 `/` 可以插入任何内容,输入 `[[` 可以链接另一篇笔记。

        ## 试一试

        - **粗体**、*斜体*、==高亮==、`代码`、~~删除线~~
        - 点一下这一行,就能看到它的 Markdown 语法
        + 点左侧三角可以折叠
          - 折叠的内容在这里

        ## 在设备之间同步

        在「设置」里点「配对设备」,让一台设备显示配对码,在另一台上输入。之后只要两台设备在同一网络里,笔记就会直接加密传过去,不经过任何服务器。
        """
        guard let id = attempt({ try core.createDoc(title: "欢迎使用 Noted", body: body, folder: nil) }) else { return }
        reload()
    }
}

struct FolderDraft { var folder: Folder?; var parent: String? }

private final class Bridge: CoreListener, @unchecked Sendable {
    let send: @Sendable (Event) -> Void
    init(_ send: @escaping @Sendable (Event) -> Void) { self.send = send }
    func onEvent(event: Event) { send(event) }
}

extension DocSummary: Identifiable {
    /// 列表里用来称呼这篇笔记的文字:没有标题就用正文的第一行。
    var title: String {
        if !meta.title.isEmpty { return meta.title }
        var line = preview.prefix { $0 != "\n" }
        for mark in ["• ", "☑ ", "☐ "] where line.hasPrefix(mark) { line = line.dropFirst(mark.count) }
        return line.isEmpty ? "无标题" : String(line)
    }
}
extension Folder: Identifiable {}
extension Version: Identifiable { public var id: Int64 { number } }

extension Int64 {
    var date: Date { Date(timeIntervalSince1970: Double(self) / 1000) }
    var ago: String {
        let s = Date().timeIntervalSince(date)
        if s < 60 { return "刚刚" }
        if s < 7 * 86400 { return date.formatted(.relative(presentation: .named).locale(Locale(identifier: "zh_CN"))) }
        return date.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_CN")))
    }
}

extension Color {
    #if os(macOS)
    var platform: NSColor { NSColor(self) }
    #else
    var platform: UIColor { UIColor(self) }
    #endif
}

@MainActor enum Pasteboard {
    static func copy(_ s: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        #else
        UIPasteboard.general.string = s
        #endif
    }
}

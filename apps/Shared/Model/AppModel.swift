import SwiftUI
#if os(iOS)
import UIKit
#endif

enum Filter: Hashable {
    /// `unfiled` 是没有放进任何文件夹的笔记,`tagged` 是带有任意标签的笔记。
    case all, unfiled, tagged, trash
    case folder(String), tag(String), kind(Kind)
    /// 搜索页建议的几类内容。
    enum Kind: CaseIterable {
        case checklist, drawing, table, attachment
        var name: String { switch self { case .checklist: "含核对清单的笔记"; case .drawing: "含涂鸦的笔记"; case .table: "含表格的笔记"; case .attachment: "含附件的笔记" } }
        var symbol: String { switch self { case .checklist: "checklist"; case .drawing: "pencil.tip.crop.circle"; case .table: "tablecells"; case .attachment: "paperclip" } }
        func matches(_ b: Block) -> Bool {
            switch self {
            case .checklist: b.kind == .check
            case .drawing: b.isBoard
            case .table: b.kind == .table
            case .attachment: b.kind == .file || b.kind == .image && !b.isBoard
            }
        }
    }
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
    var purging: Set<String> = []
    /// 正在为这些笔记选目标文件夹。
    var moving: Set<String> = []
    var deletingFolder: Folder?
    /// 这次运行中新建、还没确认写过东西的笔记。
    private var fresh: Set<String> = []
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
            case .unfiled: d.trashed == nil && folder(d.meta.folder) == nil
            case .tagged: d.trashed == nil && !d.allTags.isEmpty
            case .kind(let k): d.trashed == nil && parseBlocks(body: (try? core.body(id: d.id)) ?? "").contains(where: k.matches)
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
        case .unfiled: "笔记"
        case .tagged: "所有标签"
        case .kind(let k): k.name
        case .trash: "最近删除"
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
        fresh.insert(id)
        return id
    }

    /// 新建后什么都没写就离开,不留下空笔记。
    func discardIfEmpty(_ id: String) {
        guard fresh.remove(id) != nil, let d = byID[id], d.meta.title.isEmpty, (try? core.body(id: id))?.isEmpty == true else { return }
        change { try core.purge(id: id) }
    }

    private func welcome() {
        let body = """
        每一篇笔记都是一个普通的 Markdown 文件。你看到的是排好的样子,磁盘上的仍是纯文本。

        ## 直接写

        点工具栏里的「Aa」选择样式,或者直接输入 Markdown:

        - 行首输入 `-` 和空格是列表
        - 行首输入 `##` 和空格是小标题
        - **粗体**、*斜体*、~~删除线~~、==高亮==

        ## 核对清单

        - [x] 打开 Noted
        - [ ] 点一下左边的圆圈

        ## 在设备之间同步

        在「设置」里配对设备。之后只要两台设备在同一网络里,笔记就会直接加密传过去,不经过任何服务器。
        """
        guard attempt({ try core.createDoc(title: "欢迎使用 Noted", body: body, folder: nil) }) != nil else { return }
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
    private var lines: [String] {
        preview.components(separatedBy: "\n").map { l in
            for mark in ["• ", "☑ ", "☐ "] where l.hasPrefix(mark) { return String(l.dropFirst(mark.count)) }
            return l
        }.filter { !$0.isEmpty }
    }
    /// 列表里用来称呼这篇笔记的文字:没有标题就用正文的第一行。
    var title: String { meta.title.isEmpty ? lines.first ?? "新建笔记" : meta.title }
    /// 标题下面的那一行。
    var excerpt: String { (meta.title.isEmpty ? lines.dropFirst().first : lines.first) ?? "无更多文本" }
}
extension Folder: Identifiable {}
extension Version: Identifiable { public var id: Int64 { number } }

extension Int64 {
    var date: Date { Date(timeIntervalSince1970: Double(self) / 1000) }
    /// 列表里的日期:今天只写时间,一周内写星期,再早写日期。
    var short: String {
        let zh = Locale(identifier: "zh_CN"), c = Calendar.current
        if c.isDateInToday(date) { return date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(zh)) }
        if c.isDateInYesterday(date) { return "昨天" }
        if Date().timeIntervalSince(date) < 6 * 86400 { return date.formatted(.dateTime.weekday(.wide).locale(zh)) }
        return date.formatted(.dateTime.year().month(.defaultDigits).day().locale(zh))
    }
    var ago: String {
        let s = Date().timeIntervalSince(date)
        if s < 60 { return "刚刚" }
        if s < 7 * 86400 { return date.formatted(.relative(presentation: .named).locale(Locale(identifier: "zh_CN"))) }
        return date.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_CN")))
    }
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

extension AppModel {
    /// 文件夹连同上级的完整名字。
    func path(_ f: Folder) -> String {
        var parts = [f.name], p = folder(f.parent), hops = 0
        while let x = p, hops < 20 { parts.insert(x.name, at: 0); p = folder(x.parent); hops += 1 }
        return parts.joined(separator: " / ")
    }
}

// MARK: - 排序与分组

enum SortKey: String, CaseIterable {
    case modified, created, title
    var name: String { switch self { case .modified: "编辑日期"; case .created: "创建日期"; case .title: "标题" } }
}

struct DocGroup: Identifiable {
    var id: String
    var docs: [DocSummary]
}

extension AppModel {
    func groups(_ docs: [DocSummary], sort: SortKey, ascending: Bool, byDate: Bool) -> [DocGroup] {
        func day(_ d: DocSummary) -> Int64 { sort == .created ? d.created : d.modified }
        var all = docs.sorted { a, b in
            switch sort {
            case .title: a.title.localizedStandardCompare(b.title) == .orderedAscending
            default: day(a) > day(b)
            }
        }
        if ascending { all.reverse() }
        let pinned = all.filter { $0.meta.favorite && $0.trashed == nil }
        let rest = all.filter { !$0.meta.favorite || $0.trashed != nil }
        var out = pinned.isEmpty ? [] : [DocGroup(id: "置顶", docs: pinned)]
        guard byDate, sort != .title else { if !rest.isEmpty { out.append(DocGroup(id: pinned.isEmpty ? "" : "笔记", docs: rest)) }; return out }
        for d in rest {
            let name = Self.period(day(d).date)
            if out.last?.id == name { out[out.count - 1].docs.append(d) } else { out.append(DocGroup(id: name, docs: [d])) }
        }
        return out
    }
    static func period(_ d: Date, now: Date = Date()) -> String {
        let c = Calendar.current, days = c.dateComponents([.day], from: c.startOfDay(for: d), to: c.startOfDay(for: now)).day ?? 0
        if days <= 0 { return "今天" }
        if days == 1 { return "昨天" }
        if days <= 7 { return "过去 7 天" }
        if days <= 30 { return "过去 30 天" }
        let x = c.dateComponents([.year, .month], from: d)
        return x.year == c.component(.year, from: now) ? "\(x.month!)月" : "\(x.year!)年"
    }
}

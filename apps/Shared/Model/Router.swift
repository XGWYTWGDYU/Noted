import SwiftUI

/// 一个窗口正在看什么:哪个文件夹、哪几篇笔记。
@MainActor @Observable
final class Router {
    enum Step: Hashable { case list(Filter), note(String) }

    /// 手机停在文件夹页时为空。
    var filter: Filter?
    var selection: Set<String> = []
    /// 画廊里双击或点按打开的那一篇;列表视图直接看 `selection`。
    var opened = false
    var query = ""
    var searching = false
    var settings = false
    var importing = false
    /// 刚新建的笔记,编辑页出现后把光标放进去。
    var focusing: String?
    var columns: NavigationSplitViewVisibility = .all

    init(_ f: Filter?) { filter = f }

    var note: String? { selection.count == 1 ? selection.first : nil }
    var seeking: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// 手机的系统导航路径。系统的返回手势会把它变短,这里跟着退。
    var path: [Step] {
        get { (filter.map { [.list($0)] } ?? []) + (note.map { [.note($0)] } ?? []) }
        set {
            var f: Filter?, n: String?
            for s in newValue { switch s { case .list(let x): f = x; case .note(let x): n = x } }
            if filter != f { filter = f }
            if note != n { selection = n.map { [$0] } ?? [] }
        }
    }

    func open(_ id: String) { selection = [id]; opened = true }
    func show(_ f: Filter) { query = ""; searching = false; if filter != f { selection = []; opened = false }; filter = f }

    func create(_ app: AppModel) {
        let f = filter ?? .all
        if f == .trash { show(.all) }
        guard let id = app.newDoc(in: f) else { return }
        query = ""; searching = false
        if case .kind = f { filter = .all }
        focusing = id
        open(id)
    }

    func open(_ url: URL, _ app: AppModel) {
        guard url.scheme == "noted", url.host() == "doc" else { return }
        let id = url.lastPathComponent
        if app.byID[id] != nil { open(id) } else { app.show("找不到这篇笔记,它可能还没有同步到这台设备") }
    }
}

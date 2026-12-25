import SwiftUI

enum Route: Hashable {
    case home, library(Filter), doc(String)
}

struct WorkTab: Identifiable, Hashable {
    let id = UUID()
    var stack: [Route]
    var index = 0
    var route: Route { stack[index] }
}

/// 一个窗口的导航状态。
@MainActor @Observable
final class Router {
    var tabs: [WorkTab]
    var current: UUID
    var sheet: Sheet?
    /// 手机上的新建小卡片是否打开。
    var composing = false
    /// 小卡片已经长成全屏:退场只淡出,不再下滑,也不要遮罩。
    var composeFull = false
    /// 从小卡片展开而来的笔记,编辑页一出现就把光标接到正文末尾,键盘不落下。
    var focusEnd: String?
    var showsSidebar = true
    /// 「所有笔记」里搜索框的内容。
    var query = ""
    /// 请求把光标放进搜索框。
    var seeking = false

    enum Sheet: String, Identifiable {
        case quickOpen, quickNote, settings
        var id: String { rawValue }
    }

    init(_ root: Route = .library(.all)) {
        let first = WorkTab(stack: [root])
        tabs = [first]
        current = first.id
    }

    private var i: Int { tabs.firstIndex { $0.id == current } ?? 0 }
    var tab: WorkTab { tabs[i] }
    var route: Route { tab.route }
    var canBack: Bool { tab.index > 0 }
    var canForward: Bool { tab.index < tab.stack.count - 1 }
    var filter: Filter { if case .library(let f) = route { f } else { .all } }

    /// 给系统导航用的路径:根页面之上的每一层。系统的返回手势会把它变短,这里只需跟着退。
    var path: [Route] {
        get { Array(tab.stack[...tab.index].dropFirst()) }
        set { tabs[i].index = min(newValue.count, tab.index) }
    }

    func go(_ r: Route) {
        guard r != route else { return }
        tabs[i].stack = Array(tabs[i].stack[...tabs[i].index]) + [r]
        tabs[i].index += 1
    }
    func back() { if canBack { tabs[i].index -= 1 } }
    func forward() { if canForward { tabs[i].index += 1 } }
    func newTab(_ r: Route = .library(.all)) {
        let t = WorkTab(stack: [r])
        tabs.insert(t, at: i + 1)
        current = t.id
    }
    /// 返回 false 表示这是最后一个标签页。
    @discardableResult
    func close(_ id: UUID) -> Bool {
        guard tabs.count > 1, let n = tabs.firstIndex(where: { $0.id == id }) else { return false }
        tabs.remove(at: n)
        if current == id { current = tabs[min(n, tabs.count - 1)].id }
        return true
    }
    func step(_ d: Int) { current = tabs[(i + d + tabs.count) % tabs.count].id }

    /// 文档彻底删除后,把它从所有标签页的历史里拿掉。
    func forget(_ id: String) {
        for n in tabs.indices {
            let keep = tabs[n].stack.enumerated().filter { $0.element != .doc(id) }
            let index = keep.lastIndex { $0.offset <= tabs[n].index } ?? 0
            tabs[n].stack = keep.isEmpty ? [.library(.all)] : keep.map(\.element)
            tabs[n].index = index
        }
    }

    func open(_ url: URL, _ app: AppModel) {
        guard url.scheme == "noted", url.host() == "doc" else { return }
        let id = url.lastPathComponent
        if app.byID[id] != nil { go(.doc(id)) } else { app.show("找不到这篇笔记,它可能还没有同步到这台设备") }
    }
}

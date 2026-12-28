import SwiftUI

@main
struct NotedApp: App {
    var body: some Scene { WindowGroup { Launch { TouchRoot() } } }
}

struct TouchRoot: View {
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.scenePhase) private var phase
    @State private var router = Router(UIDevice.current.userInterfaceIdiom == .phone ? nil : .all)

    var body: some View {
        @Bindable var router = router
        Group {
            if width == .regular { SplitRoot() } else {
                // 返回按钮、右滑返回和转场都交给系统。
                NavigationStack(path: $router.path) {
                    FolderList(compact: true).navigationDestination(for: Router.Step.self) { s in
                        switch s {
                        case .list(let f): NoteList(filter: f, compact: true)
                        case .note(let id): EditorView(id: id)
                        }
                    }
                }
            }
        }
        .modifier(Dialogs())
        .sheet(isPresented: $router.settings) {
            SettingsView().environment(app).environment(router)
        }
        .environment(router)
        .onOpenURL { router.open($0, app) }
        .onChange(of: phase) { _, p in
            // iOS 会在后台断开连接,回到前台时重新开始。
            if p == .active { app.startSync(); app.attempt { _ = try app.core.rescan() } } else if p == .background { app.core.syncStop() }
        }
    }
}

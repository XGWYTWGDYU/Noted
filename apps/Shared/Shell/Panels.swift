import SwiftUI

/// 手机上等页面推入完成再弹键盘,键盘才会从底部升起,而不是跟着转场从右边横着滑进来。
@MainActor func pushed(_ width: UserInterfaceSizeClass?) async {
    if width == .compact { try? await Task.sleep(for: .milliseconds(520)) }
}

struct QuickOpen: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var q = ""
    @State private var i = 0
    @FocusState private var focus: Bool
    private var hits: [DocSummary] {
        let all = app.docs.filter { $0.trashed == nil }
        return Array((q.isEmpty ? all.sorted { $0.opened > $1.opened } : all.filter { $0.title.localizedCaseInsensitiveContains(q) }).prefix(9))
    }
    var body: some View {
        VStack(spacing: 10) {
            TextField("快速开启…", text: $q).textFieldStyle(.plain).font(.system(size: 18)).padding(14).fluxTint(radius: 22).focused($focus).onSubmit { pick(hits[safe: i]) }
                .onChange(of: q) { i = 0 }
                .onKeyPress(.downArrow) { i = min(i + 1, max(hits.count - 1, 0)); return .handled }
                .onKeyPress(.upArrow) { i = max(i - 1, 0); return .handled }
            ForEach(Array(hits.enumerated()), id: \.element.id) { n, d in
                Button { pick(d) } label: { HStack { Image(systemName: "doc.text").foregroundStyle(Flux.soft).frame(width: 24); Text(d.title).lineLimit(1); Spacer(); Text(app.folder(d.meta.folder)?.name ?? "").foregroundStyle(Flux.faint) }.font(.system(size: 14)).foregroundStyle(Flux.ink).padding(9) }.buttonStyle(RowButtonStyle(active: n == i))
            }
            Spacer(minLength: 0)
        }.padding(16).background { Flux.canvas.ignoresSafeArea() }.onAppear { focus = true }
        #if os(macOS)
        .frame(width: 520, height: 470)
        #endif
        .onExitCommandCompat { dismiss() }
    }
    private func pick(_ d: DocSummary?) { if let d { router.go(.doc(d.id)); dismiss() } }
}

extension View {
    @ViewBuilder func onExitCommandCompat(_ f: @escaping () -> Void) -> some View {
        #if os(macOS)
        onExitCommand(perform: f)
        #else
        self
        #endif
    }
}

/// 快速记录:先写,再决定放哪。
struct QuickNote: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var folder: String?
    @FocusState private var focus: Bool
    var body: some View {
        VStack(spacing: 12) {
            HStack {
                FolderPick(folder: $folder).fixedSize()
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark") }.buttonStyle(ChipButtonStyle()).accessibilityLabel("关闭")
            }
            TextEditor(text: $text).font(.system(size: 16)).lineSpacing(5).scrollContentBackground(.hidden).focused($focus).padding(12).fluxTint(radius: 20)
                .overlay(alignment: .topLeading) { if text.isEmpty { Text("写点什么").font(.system(size: 16)).foregroundStyle(Flux.faint).padding(.leading, 17).padding(.top, 12).allowsHitTesting(false) } }
            HStack { Text("支持 Markdown").font(.system(size: 12)).foregroundStyle(Flux.faint); Spacer(); Button(action: save) { Image(systemName: "arrow.up") }.buttonStyle(GlowButtonStyle()).keyboardShortcut(.return, modifiers: .command).disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).accessibilityLabel("保存") }
        }.padding(16).background { Flux.canvas.ignoresSafeArea() }.onAppear { focus = true; if case .folder(let f) = router.filter { folder = f } }
        #if os(macOS)
        .frame(width: 480, height: 330)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }
    private func save() {
        guard app.newDoc(text: text, folder: folder) != nil else { return }
        dismiss()
        app.show("已保存")
    }
}

/// 新建时选择放进哪个文件夹;一个文件夹都没有时不出现。
struct FolderPick: View {
    @Environment(AppModel.self) private var app
    @Binding var folder: String?
    var body: some View {
        if !app.folders.isEmpty {
            Menu {
                if folder != nil { Button("不放进文件夹") { folder = nil } }
                ForEach(app.folders) { f in Button(app.path(f)) { folder = f.id } }
            } label: { Label(app.folder(folder)?.name ?? "文件夹", systemImage: "folder").lineLimit(1) }
                .menuStyle(.button).buttonStyle(ChipButtonStyle())
                .accessibilityLabel(app.folder(folder).map { "存到文件夹:\($0.name)" } ?? "选择文件夹")
        }
    }
}

struct SettingsPanel: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @AppStorage("theme") private var theme = "auto"
    #if os(iOS)
    @AppStorage("newNote") private var newNote = "card"
    #endif
    @State private var name = ""
    @State private var importing = false
    @State private var pairing = false
    var body: some View {
        Group {
            #if os(iOS)
            NavigationStack {
                main.background { Flux.canvas.ignoresSafeArea() }.navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { commit(); dismiss() } } }
                    .navigationDestination(isPresented: $pairing) { SyncView().navigationTitle("配对设备").navigationBarTitleDisplayMode(.inline) }
            }.tint(Flux.ink)
            #else
            ZStack {
                if pairing { SyncView { withAnimation(.smooth(duration: 0.3)) { pairing = false } }.transition(.move(edge: .trailing)) } else { main.transition(.move(edge: .leading)) }
            }
            .frame(width: 480, height: 620).clipped()
            #endif
        }
        .foregroundStyle(Flux.ink).background { Flux.canvas.ignoresSafeArea() }.onAppear { name = app.sync.deviceName }
        .fileImporter(isPresented: $importing, allowedContentTypes: importTypes, allowsMultipleSelection: true) { r in if case .success(let u) = r { importFiles(u, app, folder: nil) } }
    }
    private var main: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                #if os(macOS)
                HStack { Text("设置").font(.system(size: 20, weight: .bold)); Spacer(); Button("完成") { commit(); dismiss() }.buttonStyle(ChipButtonStyle()) }
                #endif
                SectionLabel("外观")
                GrooveSwitch(value: $theme, items: [("auto", "circle.lefthalf.filled", "跟随系统"), ("light", "sun.max", "浅色"), ("dark", "moon", "深色")], showsText: true)
                #if os(iOS)
                if UIDevice.current.userInterfaceIdiom == .phone {
                    SectionLabel("新建笔记时")
                    GrooveSwitch(value: $newNote, items: [("card", "rectangle.bottomhalf.inset.filled", "先用小卡片"), ("editor", "square.and.pencil", "直接打开编辑器")], showsText: true)
                }
                #endif
                SectionLabel("这台设备的名称")
                TextField("设备名称", text: $name).textFieldStyle(.plain).padding(12).fluxTint(radius: 22).onSubmit(commit)
                SectionLabel("设备同步")
                SyncRow {
                    commit()
                    #if os(iOS)
                    pairing = true
                    #else
                    withAnimation(.smooth(duration: 0.3)) { pairing = true }
                    #endif
                }
                SectionLabel("笔记")
                HStack {
                    Button { importing = true } label: { Label("导入", systemImage: "square.and.arrow.down") }.buttonStyle(ChipButtonStyle())
                    Button { Exporter.exportAll(app) } label: { Label("导出全部", systemImage: "square.and.arrow.up") }.buttonStyle(ChipButtonStyle())
                }
                #if os(macOS)
                SectionLabel("笔记文件夹")
                Text(app.vault.path).font(.system(size: 12, design: .monospaced)).foregroundStyle(Flux.soft).textSelection(.enabled)
                HStack {
                    Button("在访达中显示") { NSWorkspace.shared.open(app.vault) }.buttonStyle(ChipButtonStyle())
                }
                #else
                Text("笔记文件也能在「文件」App 的「我的 iPhone › Noted」里看到。").font(.system(size: 13)).foregroundStyle(Flux.soft)
                #endif
                SectionLabel("关于")
                Text("Noted 以 MIT 许可开源。公式由 KaTeX 渲染,图表由 Mermaid 渲染,均在本机离线运行。").font(.system(size: 13)).foregroundStyle(Flux.soft)
            }.padding(22)
        }
    }
    private func commit() { let n = name.trimmingCharacters(in: .whitespaces); if !n.isEmpty, n != app.sync.deviceName { app.attempt { try app.core.setDeviceName(name: n) } } }
}

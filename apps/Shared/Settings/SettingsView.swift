import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @AppStorage("theme") private var theme = "auto"
    @State private var name = ""
    @State private var importing = false
    var body: some View {
        NavigationStack {
            Form {
                Section("外观") {
                    Picker("主题", selection: $theme) { Text("跟随系统").tag("auto"); Text("浅色").tag("light"); Text("深色").tag("dark") }
                }
                Section("同步") {
                    TextField("这台设备的名称", text: $name).onSubmit(commit)
                    NavigationLink { SyncView() } label: { LabeledContent("配对设备", value: app.syncState) }
                }
                Section {
                    Button("导入 Markdown…") { importing = true }
                    Button("导出全部笔记…") { Exporter.exportAll(app) }
                    #if os(macOS)
                    LabeledContent("存放位置") {
                        HStack { Text(app.vault.path).textSelection(.enabled).lineLimit(1).truncationMode(.middle); Button("在访达中显示") { NSWorkspace.shared.open(app.vault) } }
                    }
                    #endif
                } header: { Text("笔记") } footer: {
                    #if os(iOS)
                    Text("每篇笔记都是一个 Markdown 文件,也能在「文件」App 的 Noted 文件夹里看到。")
                    #endif
                }
                Section("关于") { Text("Noted 以 MIT 许可开源。公式由 KaTeX 渲染,图表由 Mermaid 渲染,均在本机离线运行。").font(.footnote).foregroundStyle(.secondary) }
            }
            .formStyle(.grouped)
            .navigationTitle("设置")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .onAppear { name = app.sync.deviceName }
        .onDisappear(perform: commit)
        .fileImporter(isPresented: $importing, allowedContentTypes: importTypes, allowsMultipleSelection: true) { r in if case .success(let u) = r { importFiles(u, app, folder: nil) } }
    }
    private func commit() {
        let n = name.trimmingCharacters(in: .whitespaces)
        if !n.isEmpty, n != app.sync.deviceName { app.attempt { try app.core.setDeviceName(name: n) } }
    }
}

extension AppModel {
    var syncState: String {
        let on = sync.peers.filter(\.online).count
        return sync.problem != nil ? "需要处理" : sync.peers.isEmpty ? "未配对" : sync.peers.contains(where: \.syncing) ? "正在同步" : on > 0 ? "\(on) 台在线" : "不在线"
    }
}

import SwiftUI

/// 配对设备,从设置里进入。
struct SyncView: View {
    @Environment(AppModel.self) private var app
    /// 正在向哪台设备输入配对码。
    @State private var target: String?
    @State private var code = ""
    @State private var busy = false
    @State private var error: String?
    @State private var removing: PeerInfo?
    @State private var tick = 0
    @FocusState private var typing: Bool

    var body: some View {
        let s = app.sync
        Form {
            if let p = s.problem {
                Section("无法同步") { row(p, nil) { Button("重试") { app.core.syncStop(); app.startSync() } } }
            }
            Section { shown(s) } header: { Text("配对码") } footer: { Text("在另一台设备上选择「\(s.deviceName)」,输入这里显示的数字。") }
            if !s.peers.isEmpty {
                Section("已配对") {
                    ForEach(s.peers, id: \.id) { p in
                        row(p.name, state(p)) { Button("移除", role: .destructive) { removing = p }.accessibilityLabel("取消与\(p.name)的配对") }
                    }
                    Button("立即同步") { app.core.syncNow() }
                }
            }
            Section {
                ForEach(s.nearby, id: \.id) { n in
                    row(n.name, "识别码 \(n.id.prefix(6))") { if target != n.id { Button("配对") { begin(n.id) } } }
                    if target == n.id { entry }
                }
                if s.nearby.isEmpty { HStack(spacing: 10) { ProgressView().controlSize(.small); Text("正在查找…").foregroundStyle(.secondary) } }
            } header: { Text("附近的设备") } footer: { Text("在另一台设备上打开 Noted,并连到同一个 Wi-Fi,它就会出现在这里。") }
            Section("这台设备") { LabeledContent(s.deviceName, value: "识别码 \(s.deviceId.prefix(6))").textSelection(.enabled) }
        }
        .formStyle(.grouped)
        .buttonStyle(.borderless)
        .navigationTitle("配对设备")
        .onDisappear { app.core.cancelPairing() }
        .task { while !Task.isCancelled { try? await Task.sleep(for: .seconds(1)); tick += 1 } }
        .confirmationDialog("取消与「\(removing?.name ?? "")」的配对?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("取消配对", role: .destructive) { if let r = removing { app.attempt { try app.core.unpair(id: r.id) } } }
        } message: { Text("两台设备上已有的笔记都会保留,之后不再互相同步。") }
    }

    /// 这台设备显示的配对码。
    @ViewBuilder private func shown(_ s: SyncStatus) -> some View {
        let live = tick >= 0 ? app.core.syncStatus() : s
        if let c = live.code {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.prefix(3) + " " + c.dropFirst(3)).font(.title.monospacedDigit().bold())
                    Text("\(live.codeSeconds) 秒后失效").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer()
                Button("停止") { app.core.cancelPairing(); tick += 1 }
            }
        } else { Button("显示配对码") { target = nil; _ = app.core.beginPairing(); tick += 1 } }
    }

    /// 输入另一台设备上的配对码。
    @ViewBuilder private var entry: some View {
        TextField("另一台设备上的 6 位配对码", text: $code).monospacedDigit().focused($typing)
            #if os(iOS)
            .keyboardType(.numberPad)
            #endif
            .onChange(of: code) { _, c in
                let f = String(c.filter(\.isNumber).prefix(6))
                if f != c { code = f } else if f.count == 6 { pair() }
            }
            .onSubmit(pair)
            .onAppear { typing = true }
        if let error { Text(error).foregroundStyle(.red) }
        HStack {
            Button("取消") { withAnimation { target = nil } }
            Spacer()
            Button(busy ? "正在配对…" : "配对", action: pair).disabled(busy || code.count != 6)
        }
    }

    private func row<V: View>(_ title: String, _ detail: String?, @ViewBuilder _ trailing: () -> V) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
            trailing()
        }
    }

    private func state(_ p: PeerInfo) -> String {
        p.syncing ? "正在同步…" : p.error ?? ((p.online ? "在线" : "不在线") + (p.lastSync > 0 ? " · 上次同步 \(p.lastSync.ago)" : ""))
    }

    private func begin(_ t: String) {
        app.core.cancelPairing()
        code = ""; error = nil
        withAnimation { target = t }
    }

    private func pair() {
        guard !busy, code.count == 6, let target else { return }
        busy = true; error = nil
        let core = app.core, c = code
        Task {
            let r = await Task.detached { Result { try core.pair(target: target, code: c) } }.value
            busy = false
            switch r {
            case .success: withAnimation { self.target = nil }
            case .failure(let e): error = AppModel.describe(e); code = ""; typing = true
            }
        }
    }
}

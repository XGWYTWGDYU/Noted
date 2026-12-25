import SwiftUI

/// 配对设备,从设置里进入,用和设置同样的分组与行。
struct SyncView: View {
    /// 只有 Mac 需要:手机上由系统导航返回。
    var back: () -> Void = {}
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
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                #if os(macOS)
                HStack(spacing: 10) {
                    Button(action: back) { Image(systemName: "chevron.left") }.buttonStyle(ChipButtonStyle()).accessibilityLabel("返回设置")
                    Text("配对设备").font(.system(size: 20, weight: .bold))
                }
                #endif
                if let p = s.problem {
                    row("无法同步", p) { Button("重试") { app.core.syncStop(); app.startSync() }.buttonStyle(ChipButtonStyle()) }
                }
                SectionLabel("配对码")
                shown(s)
                if !s.peers.isEmpty {
                    SectionLabel("已配对")
                    ForEach(s.peers, id: \.id) { p in
                        row(p.name, state(p)) { Button("移除") { removing = p }.buttonStyle(ChipButtonStyle()).accessibilityLabel("取消与\(p.name)的配对") }
                    }
                    Button("立即同步") { app.core.syncNow() }.buttonStyle(ChipButtonStyle())
                }
                SectionLabel("附近的设备")
                if s.nearby.isEmpty { note("在另一台设备上打开 Noted,并连到同一个 Wi-Fi,它就会出现在这里。") }
                ForEach(s.nearby, id: \.id) { n in
                    row(n.name, "识别码 \(n.id.prefix(6))") { if target != n.id { Button("配对") { begin(n.id) }.buttonStyle(ChipButtonStyle()) } }
                    if target == n.id { entry }
                }
                SectionLabel("这台设备")
                Text("\(s.deviceName) · 识别码 \(s.deviceId.prefix(6))").font(.system(size: 13)).foregroundStyle(Flux.soft).textSelection(.enabled)
            }.padding(22).frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(Flux.ink).background { Flux.canvas.ignoresSafeArea() }
        .onDisappear { app.core.cancelPairing() }
        .task { while !Task.isCancelled { try? await Task.sleep(for: .seconds(1)); tick += 1 } }
        .confirmationDialog("取消与「\(removing?.name ?? "")」的配对?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("取消配对", role: .destructive) { if let r = removing { app.attempt { try app.core.unpair(id: r.id) } } }
        } message: { Text("两台设备上已有的笔记都会保留,之后不再互相同步。") }
    }

    /// 这台设备显示的配对码。
    @ViewBuilder private func shown(_ s: SyncStatus) -> some View {
        let live = tick >= 0 ? app.core.syncStatus() : s
        if let c = live.code {
            row(c.prefix(3) + " " + c.dropFirst(3), "\(live.codeSeconds) 秒后失效", size: 22) { Button("停止") { app.core.cancelPairing(); tick += 1 }.buttonStyle(ChipButtonStyle()) }
            note("在另一台设备上选择「\(s.deviceName)」,输入这串数字。")
        } else {
            row("显示配对码", "在另一台设备上输入它") { Button("显示") { target = nil; _ = app.core.beginPairing(); tick += 1 }.buttonStyle(ChipButtonStyle()) }
        }
    }

    /// 输入另一台设备上的配对码。
    private var entry: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("另一台设备上的 6 位配对码", text: $code).textFieldStyle(.plain).monospacedDigit().focused($typing).padding(12).fluxTint(radius: 22)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
                .onChange(of: code) { _, c in
                    let f = String(c.filter(\.isNumber).prefix(6))
                    if f != c { code = f } else if f.count == 6 { pair() }
                }
                .onSubmit(pair)
                .onAppear { typing = true }
            if let error { note(error) }
            HStack {
                Button(busy ? "正在配对…" : "配对", action: pair).buttonStyle(ChipButtonStyle()).disabled(busy || code.count != 6)
                Button("取消") { withAnimation(.snappy) { target = nil } }.buttonStyle(ChipButtonStyle())
            }
        }
    }

    private func row<V: View>(_ title: some StringProtocol, _ detail: String, size: CGFloat = 14, @ViewBuilder _ trailing: () -> V) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: size, weight: .medium).monospacedDigit()).foregroundStyle(Flux.ink)
                Text(detail).font(.system(size: 12).monospacedDigit()).foregroundStyle(Flux.soft)
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8).frame(minHeight: 52).fluxTint(radius: 22)
    }

    private func note(_ s: String) -> some View { Text(s).font(.system(size: 13)).foregroundStyle(Flux.soft) }

    private func state(_ p: PeerInfo) -> String {
        p.syncing ? "正在同步…" : p.error ?? ((p.online ? "在线" : "不在线") + (p.lastSync > 0 ? " · 上次同步 \(p.lastSync.ago)" : ""))
    }

    private func begin(_ t: String) {
        app.core.cancelPairing()
        code = ""; error = nil
        withAnimation(.snappy) { target = t }
    }

    private func pair() {
        guard !busy, code.count == 6, let target else { return }
        busy = true; error = nil
        let core = app.core, c = code
        Task {
            let r = await Task.detached { Result { try core.pair(target: target, code: c) } }.value
            busy = false
            switch r {
            case .success: withAnimation(.snappy) { self.target = nil }
            case .failure(let e): error = AppModel.describe(e); code = ""; typing = true
            }
        }
    }
}

/// 设置里的一行:写明同步状态,点按进入设备同步。
struct SyncRow: View {
    @Environment(AppModel.self) private var app
    var open: () -> Void
    var body: some View {
        let s = app.sync, busy = s.peers.contains(where: \.syncing), on = s.peers.filter(\.online).count
        let state = s.problem != nil ? "需要处理" : s.peers.isEmpty ? "未配对" : busy ? "正在同步" : on > 0 ? "\(on) 台在线" : "不在线"
        Button(action: open) {
            HStack(spacing: 10) {
                Image(systemName: s.problem != nil ? "wifi.exclamationmark" : "arrow.triangle.2.circlepath").foregroundStyle(s.problem != nil ? Glow.amber.deep : Flux.soft)
                Text("配对设备").foregroundStyle(Flux.ink)
                Spacer(minLength: 8)
                Text(state).foregroundStyle(s.problem != nil ? Glow.amber.deep : Flux.soft)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(Flux.faint)
            }
            .font(.system(size: 14, weight: .medium)).padding(.horizontal, 14).frame(height: 44).fluxTint(radius: 22).contentShape(Capsule())
        }.buttonStyle(.plain)
    }
}

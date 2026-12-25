import SwiftUI
import WebKit
#if os(iOS)
import QuickLook
#endif

// MARK: - 图片

@MainActor final class ImageCache {
    static let shared = ImageCache()
    private let cache = NSCache<NSString, CGImageBox>()
    final class CGImageBox { let image: CGImage; init(_ i: CGImage) { image = i } }

    /// 按显示尺寸解码,大图不会占满内存。附件写入后不变,所以路径可以直接作键。
    func image(_ url: URL, max: CGFloat) -> CGImage? {
        let key = "\(url.path)@\(Int(max))" as NSString
        if let b = cache.object(forKey: key) { return b.image }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max] as CFDictionary) else { return nil }
        cache.setObject(CGImageBox(img), forKey: key)
        return img
    }
}

struct AssetImage: View {
    @Environment(AppModel.self) private var app
    var path: String
    var max: CGFloat = 1600
    var fill = false
    var body: some View {
        if let url = app.assetURL(path) {
            if url.pathExtension == "svg" {
                SketchView(sketch: Sketch(url: url))
            } else if let img = ImageCache.shared.image(url, max: max) {
                Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: fill ? .fill : .fit)
            } else { missing("无法显示这张图片") }
        } else {
            missing(path.hasPrefix("http") ? "网络图片不会自动加载" : "图片还没有同步到这台设备")
        }
    }
    private func missing(_ s: String) -> some View {
        Label(s, systemImage: "photo").font(.system(size: 13)).foregroundStyle(Flux.faint)
            .frame(maxWidth: .infinity, minHeight: 80).fluxTint(radius: 16)
    }
}

// MARK: - 公式与图表

#if os(macOS)
/// 让滚轮事件穿过渲染结果,不打断页面滚动。
final class QuietWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }
}
#else
typealias QuietWebView = WKWebView
#endif

struct RenderView: View {
    var kind: String
    var source: String
    @State private var height: CGFloat = 60
    var body: some View {
        WebRender(kind: kind, source: source, height: $height).frame(height: height).accessibilityLabel(source)
    }
}

private struct WebRender {
    var kind: String
    var source: String
    @Binding var height: CGFloat
    @Environment(\.colorScheme) private var scheme

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var owner: WebRender
        var ready = false
        var last = ""
        weak var web: WKWebView?
        init(_ o: WebRender) { owner = o }

        func push() {
            let dark = owner.scheme == .dark
            let key = "\(dark)\(owner.kind)\(owner.source)"
            guard ready, key != last else { return }
            last = key
            web?.callAsyncJavaScript("await render(kind, source, dark)", arguments: ["kind": owner.kind, "source": owner.source, "dark": dark], in: nil, in: .page, completionHandler: nil)
        }
        func webView(_ w: WKWebView, didFinish n: WKNavigation!) { ready = true; push() }
        func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
            a.request.url?.isFileURL == true && a.navigationType == .other ? .allow : .cancel
        }
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            if let h = m.body as? Double, h > 0, abs(h - owner.height) > 1 { owner.height = min(h, 4000) }
        }
    }
    /// WebKit 会强引用消息处理者,中间隔一层弱引用避免泄漏。
    private final class Relay: NSObject, WKScriptMessageHandler {
        weak var to: Coordinator?
        init(_ c: Coordinator) { to = c }
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { to?.userContentController(c, didReceive: m) }
    }

    @MainActor func makeCoordinator() -> Coordinator { Coordinator(self) }
    @MainActor func make(_ c: Coordinator) -> QuietWebView {
        let conf = WKWebViewConfiguration()
        conf.websiteDataStore = .nonPersistent()
        conf.userContentController.add(Relay(c), name: "size")
        let w = QuietWebView(frame: .zero, configuration: conf)
        w.navigationDelegate = c
        c.web = w
        #if os(macOS)
        w.setValue(false, forKey: "drawsBackground")
        #else
        w.isOpaque = false
        w.backgroundColor = .clear
        w.scrollView.isScrollEnabled = false
        w.isUserInteractionEnabled = false
        #endif
        let dir = Bundle.main.resourceURL!.appending(path: "Web")
        w.loadFileURL(dir.appending(path: "render.html"), allowingReadAccessTo: dir)
        return w
    }
}
#if os(macOS)
extension WebRender: NSViewRepresentable {
    func makeNSView(context: Context) -> QuietWebView { make(context.coordinator) }
    func updateNSView(_ w: QuietWebView, context: Context) { context.coordinator.owner = self; context.coordinator.push() }
}
#else
extension WebRender: UIViewRepresentable {
    func makeUIView(context: Context) -> QuietWebView { make(context.coordinator) }
    func updateUIView(_ w: QuietWebView, context: Context) { context.coordinator.owner = self; context.coordinator.push() }
}
#endif

/// 代码、公式、图表共用。平时只有内容本身,工具在悬停或编辑时才出现。
struct SourceBlock: View {
    @Bindable var editor: EditorModel
    var block: EBlock
    @State private var hover = false
    var body: some View {
        let code = block.info.kind == .code, open = editor.editingSource == block.id
        let blank = block.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // 手机上按钮常驻,要自己占一行,不能压在图表和代码上。
        VStack(alignment: .leading, spacing: 8) {
            if Self.touch, !code { row(code, open) }
            if !code, !blank {
                RenderView(kind: block.info.kind == .math ? "math" : "mermaid", source: block.content)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { editor.editingSource = block.id }
            }
            if code || open || blank {
                VStack(alignment: .leading, spacing: 0) {
                    if Self.touch, code { row(code, open) }
                    field.padding(.horizontal, 14).padding(.vertical, Self.touch && code ? 4 : 12).padding(.bottom, Self.touch && code ? 8 : 0).frame(maxWidth: .infinity, alignment: .leading)
                }.fluxTint()
            }
        }
        .overlay(alignment: .topTrailing) { if !Self.touch { tools(code, open).opacity(hover || open || editor.focused == block.id ? 1 : 0) } }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .animation(.smooth(duration: 0.15), value: hover)
    }
    private static var touch: Bool {
        #if os(iOS)
        true
        #else
        false
        #endif
    }
    private func row(_ code: Bool, _ open: Bool) -> some View { HStack { Spacer(); tools(code, open) } }
    private func tools(_ code: Bool, _ open: Bool) -> some View {
        HStack(spacing: 10) {
            if code {
                TextField("语言", text: Binding(get: { block.info.target }, set: { lang in
                    var b = block; b.info.target = lang.filter { !$0.isWhitespace && $0 != "`" }
                    editor.setRaw(block.id, b.composed(block.content), structural: false)
                }))
                .textFieldStyle(.plain).font(.system(size: 11, design: .monospaced)).multilineTextAlignment(.trailing).frame(width: 80)
            } else {
                Button { withAnimation(.snappy) { editor.editingSource = open ? nil : block.id } } label: { Image(systemName: open ? "checkmark" : "pencil") }
                    .accessibilityLabel(open ? "完成编辑" : "编辑源码")
            }
            Button { Pasteboard.copy(block.content); editor.app.show("已复制") } label: { Image(systemName: "doc.on.doc") }.accessibilityLabel("复制源码")
        }
        .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Flux.faint).padding(10)
    }
    private var field: some View {
        MarkdownField(
            text: block.content, style: FieldStyle(size: 13.5, line: 4, code: true, language: block.info.kind == .math ? "tex" : block.info.target),
            focused: editor.focused == block.id, caret: editor.caret?.block == block.id ? editor.caret : nil, find: editor.find, label: "源码",
            onKey: { k in
                switch k {
                case .escape: editor.editingSource = nil; editor.select(block.id, extend: false); return true
                case .up: return editor.moveFocus(from: block.id, -1)
                case .down: return editor.moveFocus(from: block.id, 1)
                case .undo: editor.undo(); return true
                case .redo: editor.redo(); return true
                default: return false
                }
            },
            onChange: { s, _ in editor.setRaw(block.id, block.composed(s), structural: false) },
            onFocus: { if $0 { editor.focused = block.id; editor.selection = [] } }, onOpen: { _ in })
    }
}

// MARK: - 表格 / 图库 / 看板

struct TableBlock: View {
    @Bindable var editor: EditorModel
    var block: EBlock
    @Environment(AppModel.self) private var app
    @State private var hover = false

    var body: some View {
        let t = parseTable(text: block.raw)
        VStack(alignment: .leading, spacing: 8) {
            switch t.view {
            case "gallery": gallery(t)
            case "board": board(t)
            default: grid(t)
            }
            // 工具条留着位置,出现时正文不会跳动。
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { views(t); Spacer(); adds }
                VStack(alignment: .leading, spacing: 8) { HStack(spacing: 6) { views(t) }; HStack(spacing: 6) { adds } }
            }
            .opacity(toolsVisible ? 1 : 0)
        }
        .contentShape(Rectangle()).onHover { hover = $0 }.animation(.smooth(duration: 0.15), value: hover)
    }
    @ViewBuilder private func views(_ t: Table) -> some View {
                GrooveSwitch(value: Binding(get: { t.view }, set: { v in
                    edit { $0.view = v; if v == "board", !$0.header.contains($0.group) { $0.group = $0.header.last ?? "" } }
                }), items: [("table", "tablecells", "表格"), ("gallery", "square.grid.2x2", "图库"), ("board", "rectangle.split.3x1", "看板")])
                if t.view == "board" {
                    Menu {
                        ForEach(t.header, id: \.self) { h in Button(h) { edit { $0.group = h } } }
                    } label: { Label("按「\(t.group)」分组", systemImage: "line.3.horizontal.decrease").font(.system(size: 12)) }
                    .menuStyle(.button).buttonStyle(ChipButtonStyle(size: 28)).fixedSize()
                }
    }
    @ViewBuilder private var adds: some View {
                Button { edit { $0.rows.append(Array(repeating: "", count: $0.header.count)) } } label: { Label("一行", systemImage: "plus") }.buttonStyle(ChipButtonStyle(size: 28)).fixedSize()
                Button { edit { t in t.header.append("列\(t.header.count + 1)"); t.aligns.append(""); for i in t.rows.indices { t.rows[i].append("") } } } label: { Label("一列", systemImage: "plus") }.buttonStyle(ChipButtonStyle(size: 28)).fixedSize()
    }
    private var toolsVisible: Bool {
        #if os(iOS)
        true
        #else
        hover
        #endif
    }

    private func edit(_ structural: Bool = true, _ f: (inout Table) -> Void) {
        var t = parseTable(text: editor.blocks.first { $0.id == block.id }?.raw ?? block.raw)
        f(&t)
        editor.setRaw(block.id, formatTable(table: t), structural: structural)
    }
    private func cell(_ r: Int, _ c: Int) -> Binding<String> {
        Binding(get: {
            let t = parseTable(text: block.raw)
            return r < 0 ? t.header[safe: c] ?? "" : t.rows[safe: r]?[safe: c] ?? ""
        }, set: { v in
            edit(false) { t in
                if r < 0 {
                    guard t.header.indices.contains(c) else { return }
                    if t.group == t.header[c] { t.group = v }
                    t.header[c] = v
                } else if t.rows.indices.contains(r), t.rows[r].indices.contains(c) { t.rows[r][c] = v }
            }
        })
    }

    /// 列宽由内容决定并固定下来;横向滚动里没有确定宽度时,iOS 的多行输入框会缩成空白。
    private func width(_ t: Table, _ c: Int) -> CGFloat {
        let longest = ([t.header[c]] + t.rows.map { $0[safe: c] ?? "" }).map { $0.reduce(0) { $0 + ($1.isASCII ? 8.5 : 15) } }.max() ?? 0
        return min(max(longest + 34, 130), 280)
    }
    private func grid(_ t: Table) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(t.header.indices, id: \.self) { c in
                        CellField(text: cell(-1, c), align: t.aligns[safe: c] ?? "", bold: true, width: width(t, c)).contextMenu { columnMenu(t, c) }
                    }
                }
                .background(Flux.ink.opacity(0.045))
                ForEach(t.rows.indices, id: \.self) { r in
                    Rectangle().fill(Flux.line).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        ForEach(t.header.indices, id: \.self) { c in
                            CellField(text: cell(r, c), align: t.aligns[safe: c] ?? "", bold: false, width: width(t, c)).contextMenu { rowMenu(r) }
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Flux.line) }
        }
    }

    @ViewBuilder private func columnMenu(_ t: Table, _ c: Int) -> some View {
        Button("按此列升序") { edit { $0.rows.sort { $0[c].localizedStandardCompare($1[c]) == .orderedAscending } } }
        Button("按此列降序") { edit { $0.rows.sort { $0[c].localizedStandardCompare($1[c]) == .orderedDescending } } }
        Menu("对齐") {
            Button("左") { edit { $0.aligns[c] = "l" } }
            Button("中") { edit { $0.aligns[c] = "c" } }
            Button("右") { edit { $0.aligns[c] = "r" } }
        }
        if c > 0 { Button("左移") { swapColumn(c, c - 1) } }
        if c < t.header.count - 1 { Button("右移") { swapColumn(c, c + 1) } }
        if t.header.count > 1 {
            Button("删除此列", role: .destructive) { edit { t in t.header.remove(at: c); t.aligns.remove(at: c); for i in t.rows.indices { t.rows[i].remove(at: c) } } }
        }
    }
    private func swapColumn(_ a: Int, _ b: Int) {
        edit { t in t.header.swapAt(a, b); t.aligns.swapAt(a, b); for i in t.rows.indices { t.rows[i].swapAt(a, b) } }
    }
    @ViewBuilder private func rowMenu(_ r: Int) -> some View {
        Button("在下方插入一行") { edit { $0.rows.insert(Array(repeating: "", count: $0.header.count), at: r + 1) } }
        Button("复制此行") { edit { $0.rows.insert($0.rows[r], at: r + 1) } }
        if r > 0 { Button("上移") { edit { $0.rows.swapAt(r, r - 1) } } }
        Button("删除此行", role: .destructive) { edit { $0.rows.remove(at: r) } }
    }

    private func image(in row: [String]) -> String? {
        row.lazy.compactMap { c in inlineSpans(text: c).first { $0.style == .image }?.target ?? (c.hasPrefix("assets/") ? c : nil) }.first
    }

    private func gallery(_ t: Table) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12, alignment: .top)], spacing: 12) {
            ForEach(t.rows.indices, id: \.self) { r in card(t, r, hide: nil).contextMenu { rowMenu(r) } }
        }
    }

    private func card(_ t: Table, _ r: Int, hide: Int?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let p = image(in: t.rows[r]) {
                Color.clear.frame(height: 110).overlay { AssetImage(path: p, max: 500, fill: true) }.clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            ForEach(t.header.indices.filter { $0 != hide }, id: \.self) { c in
                if c == 0 {
                    TextField(t.header[c], text: cell(r, c), axis: .vertical).font(.system(size: 14, weight: .semibold))
                } else {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(t.header[c]).font(.system(size: 10.5)).foregroundStyle(Flux.faint)
                        TextField("空", text: cell(r, c), axis: .vertical).font(.system(size: 13)).foregroundStyle(Flux.soft).lineLimit(1...3)
                    }
                }
            }
        }
        .textFieldStyle(.plain).padding(11).frame(maxWidth: .infinity, alignment: .leading)
        .fluxTint(Flux.raised, radius: 10).overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Flux.line) }
    }

    private func board(_ t: Table) -> some View {
        let g = t.header.firstIndex(of: t.group) ?? max(0, t.header.count - 1)
        var lanes: [String] = []
        for r in t.rows where !lanes.contains(r[g]) { lanes.append(r[g]) }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(lanes, id: \.self) { lane in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(lane.isEmpty ? "未分组" : lane).font(.system(size: 13, weight: .semibold)).foregroundStyle(Glow.of(lane).deep)
                            Text("\(t.rows.filter { $0[g] == lane }.count)").font(.system(size: 12)).foregroundStyle(Flux.faint)
                            Spacer()
                            Button { edit { t in var n = Array(repeating: "", count: t.header.count); n[g] = lane; t.rows.append(n) } } label: { Image(systemName: "plus") }
                                .buttonStyle(.plain).foregroundStyle(Flux.soft).accessibilityLabel("在此列新增")
                        }
                        ForEach(t.rows.indices.filter { t.rows[$0][g] == lane }, id: \.self) { r in
                            card(t, r, hide: g).draggable("row:\(r)")
                                .contextMenu {
                                    Menu("移到") { ForEach(lanes.filter { $0 != lane }, id: \.self) { l in Button(l.isEmpty ? "未分组" : l) { edit { $0.rows[r][g] = l } } } }
                                    rowMenu(r)
                                }
                        }
                    }
                    .padding(8).frame(width: 210, alignment: .topLeading).fluxTint(radius: 14)
                    .dropDestination(for: String.self) { items, _ in
                        guard let r = items.first?.split(separator: ":").last.flatMap({ Int($0) }), items[0].hasPrefix("row:"), t.rows.indices.contains(r) else { return false }
                        edit { $0.rows[r][g] = lane }
                        return true
                    }
                }
                Button { edit { t in
                    var n = 1; while lanes.contains("分组 \(n)") { n += 1 }
                    var row = Array(repeating: "", count: t.header.count); row[g] = "分组 \(n)"; t.rows.append(row)
                } } label: { Label("分组", systemImage: "plus") }.buttonStyle(ChipButtonStyle())
            }
            .padding(2)
        }
    }
}

private struct CellField: View {
    @Binding var text: String
    var align: String
    var bold: Bool
    var width: CGFloat
    var body: some View {
        TextField("", text: $text, axis: .vertical).textFieldStyle(.plain)
            .font(.system(size: 14, weight: bold ? .semibold : .regular)).foregroundStyle(Flux.ink)
            .multilineTextAlignment(align == "c" ? .center : align == "r" ? .trailing : .leading)
            .padding(.horizontal, 12).padding(.vertical, 9).frame(width: width, alignment: .topLeading)
            .overlay(alignment: .trailing) { Rectangle().fill(Flux.line).frame(width: 1) }
    }
}

extension Array { subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil } }

// MARK: - 白板

/// 白板就是一张 SVG:只含 <path>,任何浏览器都能打开。
struct Sketch: Equatable {
    struct Stroke: Equatable, Identifiable {
        let id = UUID()
        var points: [CGPoint]
        var color: String
        var width: CGFloat
    }
    static let size = CGSize(width: 1200, height: 750)
    var strokes: [Stroke] = []
    init() {}

    init(url: URL) {
        guard let s = try? String(contentsOf: url, encoding: .utf8), s.utf8.count < 20_000_000 else { return }
        for m in s.matches(of: #/<path d="([^"]*)" stroke="(#[0-9A-Fa-f]{6})" stroke-width="([0-9.]+)"/#) {
            let n = m.1.split(whereSeparator: { !"0123456789.-".contains($0) }).compactMap { Double($0) }
            let pts = stride(from: 0, to: n.count - 1, by: 2).map { CGPoint(x: n[$0], y: n[$0 + 1]) }
            if !pts.isEmpty { strokes.append(Stroke(points: pts, color: String(m.2), width: Double(m.3) ?? 4)) }
        }
    }
    var svg: String {
        let f = { (v: CGFloat) in String(format: "%.1f", v) }
        let paths = strokes.map { s in
            let d = s.points.enumerated().map { "\($0.offset == 0 ? "M" : "L")\(f($0.element.x)) \(f($0.element.y))" }.joined(separator: " ")
            return "<path d=\"\(d)\" stroke=\"\(s.color)\" stroke-width=\"\(f(s.width))\"/>"
        }
        return "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 1200 750\"><g fill=\"none\" stroke-linecap=\"round\" stroke-linejoin=\"round\">\n\(paths.joined(separator: "\n"))\n</g></svg>\n"
    }
}

struct SketchView: View {
    var sketch: Sketch
    var body: some View {
        Canvas { c, size in
            let k = size.width / Sketch.size.width
            for s in sketch.strokes {
                var p = Path()
                p.move(to: s.points[0])
                if s.points.count == 1 { p.addLine(to: CGPoint(x: s.points[0].x + 0.1, y: s.points[0].y)) }
                for i in s.points.indices.dropFirst() {
                    let a = s.points[i - 1], b = s.points[i]
                    p.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a)
                }
                if let l = s.points.last { p.addLine(to: l) }
                c.stroke(p.applying(.init(scaleX: k, y: k)), with: .color(Color(hex: UInt32(s.color.dropFirst(), radix: 16) ?? 0)), style: .init(lineWidth: s.width * k, lineCap: .round, lineJoin: .round))
            }
        }
        .aspectRatio(Sketch.size.width / Sketch.size.height, contentMode: .fit)
        .background(Color(hex: 0xFBFBFC))
        .accessibilityLabel("白板")
    }
}

struct BoardEditor: View {
    var original: String?
    var done: (String) -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var sketch = Sketch()
    @State private var redo: [Sketch.Stroke] = []
    @State private var color = "#22252B"
    @State private var width: CGFloat = 5
    @State private var erasing = false
    @State private var drawing = false
    private let colors = ["#22252B", "#0A84C9", "#14996A", "#E09A16", "#E0503E", "#8B6CF0"]

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                Button("取消") { dismiss() }.buttonStyle(ChipButtonStyle())
                Spacer()
                Button { if let s = sketch.strokes.popLast() { redo.append(s) } } label: { Image(systemName: "arrow.uturn.backward") }.buttonStyle(ChipButtonStyle()).disabled(sketch.strokes.isEmpty).accessibilityLabel("撤销")
                Button { if let s = redo.popLast() { sketch.strokes.append(s) } } label: { Image(systemName: "arrow.uturn.forward") }.buttonStyle(ChipButtonStyle()).disabled(redo.isEmpty).accessibilityLabel("重做")
                Button("完成") {
                    if let p = app.attempt({ try app.core.addAsset(name: "whiteboard.svg", bytes: Data(sketch.svg.utf8)) }) { done(p); dismiss() }
                }
                .buttonStyle(GlowButtonStyle(compact: true)).disabled(sketch.strokes.isEmpty)
            }
            GeometryReader { g in
                SketchView(sketch: sketch).clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                        let k = Sketch.size.width / g.size.width
                        let p = CGPoint(x: min(max(v.location.x * k, 0), Sketch.size.width), y: min(max(v.location.y * k, 0), Sketch.size.height))
                        if erasing {
                            sketch.strokes.removeAll { s in s.points.contains { hypot($0.x - p.x, $0.y - p.y) < 16 + s.width } }
                        } else if drawing {
                            sketch.strokes[sketch.strokes.count - 1].points.append(p)
                        } else {
                            drawing = true; redo = []
                            sketch.strokes.append(.init(points: [p], color: color, width: width))
                        }
                    }.onEnded { _ in drawing = false })
            }
            .aspectRatio(Sketch.size.width / Sketch.size.height, contentMode: .fit)
            .fluxCard(22, fill: Flux.raised, lifted: true)
            HStack(spacing: 12) {
                ForEach(colors, id: \.self) { c in
                    Button { color = c; erasing = false } label: {
                        Circle().fill(Color(hex: UInt32(c.dropFirst(), radix: 16)!)).frame(width: 22, height: 22)
                            .overlay { Circle().strokeBorder(.white, lineWidth: color == c && !erasing ? 3 : 1) }
                            .shadow(color: .black.opacity(0.2), radius: color == c && !erasing ? 5 : 1)
                    }.buttonStyle(.plain).accessibilityLabel("颜色 \(c)")
                }
                Slider(value: $width, in: 2...30).frame(maxWidth: 140).accessibilityLabel("笔画粗细")
                Button { erasing.toggle() } label: { Image(systemName: "eraser") }.buttonStyle(ChipButtonStyle(active: erasing)).accessibilityLabel("橡皮")
            }
            .padding(10).fluxTint(radius: 22)
        }
        .padding(20).background(Flux.canvas)
        #if os(macOS)
        .frame(width: 860)
        #endif
        .onAppear { if let original, let u = app.assetURL(original) { sketch = Sketch(url: u) } }
        .interactiveDismissDisabled()
    }
}

// MARK: - 打开文件

@MainActor func openExternally(_ url: URL) {
    #if os(macOS)
    NSWorkspace.shared.open(url)
    #else
    UIApplication.shared.open(url)
    #endif
}

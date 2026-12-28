import SwiftUI
import WebKit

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

extension Block {
    /// 白板是以固定名字开头的 SVG。
    var isBoard: Bool { kind == .image && target.contains("whiteboard-") }
}

struct AssetImage: View {
    @Environment(AppModel.self) private var app
    var path: String
    var body: some View {
        if let url = app.assetURL(path) {
            if url.pathExtension == "svg" { SketchView(sketch: Sketch(url: url)) } else if let img = ImageCache.shared.image(url, max: 1800) {
                Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fit)
            } else { missing("无法显示这张图片") }
        } else { missing(path.hasPrefix("http") ? "网络图片不会自动加载" : "图片还没有同步到这台设备") }
    }
    private func missing(_ s: String) -> some View {
        Label(s, systemImage: "photo").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 80)
            .background(Color(Look.fill), in: .rect(cornerRadius: 8))
    }
}

/// 正文里的控件。内容自己决定高度,再报告给编辑区留出位置。
struct WidgetView: View {
    @Bindable var box: WidgetBox
    var editor: EditorModel
    var measured: (CGFloat) -> Void

    var body: some View {
        content.padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measured(ceil($0)) }
            .frame(maxHeight: .infinity, alignment: .top)
            .tint(Color(Look.accent))
    }

    @ViewBuilder private var content: some View {
        switch box.block.kind {
        case .image: image
        case .table: TableWidget(box: box, editor: editor)
        case .math, .mermaid: render
        case .file: file
        default: page
        }
    }

    static func estimate(_ b: Block, _ app: AppModel, width: CGFloat) -> CGFloat {
        switch b.kind {
        case .image:
            guard let u = app.assetURL(b.target), u.pathExtension != "svg", let s = CGImageSourceCreateWithURL(u as CFURL, nil),
                  let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any], let w = p[kCGImagePropertyPixelWidth] as? CGFloat, let h = p[kCGImagePropertyPixelHeight] as? CGFloat, w > 0
            else { return width * 0.625 + 8 }
            return min(width, w / 2) * h / w + 8
        case .table: return CGFloat(b.text.components(separatedBy: "\n").count) * 32 + 8
        case .file, .pageCard: return 68
        default: return 80
        }
    }

    private var ring: some View { RoundedRectangle(cornerRadius: 8).strokeBorder(Color(Look.accent), lineWidth: box.selected ? 3 : 0) }
    @ViewBuilder private func menu(_ name: String) -> some View { Button("删除\(name)", systemImage: "trash", role: .destructive) { editor.remove(box) } }

    private var image: some View {
        let b = box.block, url = editor.app.assetURL(b.target)
        let natural: CGFloat = url.flatMap { u in u.pathExtension == "svg" ? nil : ImageCache.shared.image(u, max: 1800).map { CGFloat($0.width) / 2 } } ?? .infinity
        func edit() { editor.sheet = .board(editor.view?.engine.range(of: box), b.target) }
        return AssetImage(path: b.target).clipShape(.rect(cornerRadius: 8)).overlay { ring }
            .frame(maxWidth: natural, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { if b.isBoard { edit() } else { editor.preview = url } }
            .contextMenu {
                if b.isBoard { Button("编辑涂鸦", systemImage: "pencil.tip") { edit() } }
                if let url { ShareLink(item: url) { Label("共享…", systemImage: "square.and.arrow.up") } }
                menu("图片")
            }
            .accessibilityElement().accessibilityLabel(b.content.isEmpty ? (b.isBoard ? "涂鸦" : "图片") : b.content).accessibilityAddTraits(.isButton)
    }

    private var render: some View {
        let b = box.block, name = b.kind == .math ? "公式" : "图表"
        func edit() { editor.sheet = .source(b, editor.view?.engine.range(of: box)) }
        return Group {
            if b.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Label("点按以输入\(name)", systemImage: b.kind == .math ? "function" : "flowchart").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 60)
                    .background(Color(Look.fill), in: .rect(cornerRadius: 8))
            } else { RenderView(kind: b.kind == .math ? "math" : "mermaid", source: b.content) }
        }
        .overlay { ring }.contentShape(Rectangle()).onTapGesture(perform: edit)
        .contextMenu {
            Button("编辑\(name)", systemImage: "pencil", action: edit)
            Button("复制源码", systemImage: "doc.on.doc") { Pasteboard.copy(b.content) }
            menu(name)
        }
        .accessibilityElement().accessibilityLabel("\(name):\(b.content)").accessibilityAddTraits(.isButton)
    }

    private func card(_ symbol: String, _ title: String, _ detail: String, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.title2).foregroundStyle(Color(Look.control)).frame(width: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).frame(height: 60).frame(maxWidth: 420).background(Color(Look.fill), in: .rect(cornerRadius: 10)).overlay { ring }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
    private var file: some View {
        let b = box.block, url = editor.app.assetURL(b.target)
        let size = url.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
        let ext = (b.target as NSString).pathExtension.uppercased()
        return card("doc", b.content, url == nil ? "还没有同步到这台设备" : [ext, size].compactMap { $0 }.joined(separator: " · ")) { editor.open(b.target) }
            .contextMenu { if let url { ShareLink(item: url) { Label("共享…", systemImage: "square.and.arrow.up") } }; menu("附件") }
    }
    private var page: some View {
        let t = box.block.target, d = editor.app.core.resolve(title: t).flatMap { editor.app.byID[$0] }
        return card("note.text", t, d.map { $0.preview.components(separatedBy: "\n")[0] } ?? "点按以新建这篇笔记") { editor.open("[[" + t) }
            .contextMenu { menu("链接") }
    }
}

// MARK: - 表格

struct TableWidget: View {
    @Bindable var box: WidgetBox
    var editor: EditorModel
    private struct Cell: Hashable { var r: Int, c: Int }
    @FocusState private var focus: Cell?
    @State private var width: CGFloat = 0

    #if os(macOS)
    private let size: CGFloat = 13, pad: CGFloat = 6
    #else
    private let size: CGFloat = 16, pad: CGFloat = 9
    #endif

    var body: some View {
        let t = parseTable(text: box.block.text), w = widths(t)
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(t.header.indices, id: \.self) { c in
                        Group { if focus?.c == c { handle("列") { columnMenu(t, c) } } else { Color.clear } }.frame(width: w[c], height: 14)
                    }
                }
                ForEach(-1..<t.rows.count, id: \.self) { r in
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(t.header.indices, id: \.self) { c in cell(t, r, c, w[c]) }
                    }.fixedSize(horizontal: false, vertical: true)
                        // 压在第一格左侧的留白上,表格就能与正文左对齐。
                        .overlay(alignment: .leading) { if focus?.r == r { handle("行", vertical: true) { rowMenu(t, r) }.frame(width: 9) } }
                }
            }.padding([.leading, .trailing, .bottom], 1)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(Color(Look.accent), lineWidth: box.selected ? 2 : 0) }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onChange(of: focus) { _, f in editor.inCell = f != nil }
        .contextMenu { Button("拷贝表格", systemImage: "doc.on.doc") { Pasteboard.copy(box.block.text) }; Button("删除表格", systemImage: "trash", role: .destructive) { editor.remove(box) } }
    }

    private func cell(_ t: Table, _ r: Int, _ c: Int, _ w: CGFloat) -> some View {
        let a = t.aligns[safe: c] ?? "", me = Cell(r: r, c: c)
        return TextField("", text: Binding(get: { value(r, c) }, set: { v in type(t, r, c, v) }), axis: .vertical)
            .textFieldStyle(.plain).font(.system(size: size * Typeset.zoom, weight: r < 0 ? .semibold : .regular))
            .multilineTextAlignment(a == "c" ? .center : a == "r" ? .trailing : .leading)
            .focused($focus, equals: me)
            .onSubmit { next(t, r, c, down: true) }
            #if os(macOS)
            .onKeyPress(.tab) { next(t, r, c, down: false); return .handled }
            #endif
            .padding(.horizontal, 8).padding(.vertical, pad)
            .frame(width: w, alignment: .topLeading).frame(maxHeight: .infinity, alignment: .top)
            .overlay { Rectangle().strokeBorder(focus == me ? Color(Look.accent) : Color(Look.faint).opacity(0.5), lineWidth: focus == me ? 1.5 : 0.5).padding(-0.25) }
            .contentShape(Rectangle()).onTapGesture { focus = me }
            .accessibilityLabel("第 \(r + 2) 行第 \(c + 1) 列")
    }

    private func handle<M: View>(_ name: String, vertical: Bool = false, @ViewBuilder _ items: () -> M) -> some View {
        Menu(content: items) {
            Image(systemName: "ellipsis").font(.system(size: 9, weight: .bold)).rotationEffect(.degrees(vertical ? 90 : 0)).foregroundStyle(Color(Look.onControl))
                .frame(maxWidth: vertical ? 8 : 30, maxHeight: vertical ? 24 : 11).background(Color(Look.control), in: .capsule).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).accessibilityLabel("\(name)选项")
    }

    /// 单元格走到头就加一行,和备忘录一样。
    private func next(_ t: Table, _ r: Int, _ c: Int, down: Bool) {
        var n = Cell(r: r, c: c + 1)
        if down || n.c >= t.header.count { n = Cell(r: r + 1, c: down ? c : 0) }
        let grows = n.r >= t.rows.count
        if grows { edit { $0.rows.append(Array(repeating: "", count: $0.header.count)) } }
        // 立刻转移,否则接着打的字会落进正文;新加的一行要等它出现。
        focus = n
        if grows { DispatchQueue.main.async { focus = n } }
    }

    /// 会自动换行的输入框在 iOS 上按回车会得到换行符,而 Markdown 的单元格里不能有。
    private func type(_ t: Table, _ r: Int, _ c: Int, _ v: String) {
        if v.contains("\n") {
            if v.replacingOccurrences(of: "\n", with: "") == value(r, c) { return next(t, r, c, down: true) }
            return edit { set(&$0, r, c, v.replacingOccurrences(of: "\n", with: " ")) }
        }
        edit { set(&$0, r, c, v) }
    }

    private func value(_ r: Int, _ c: Int) -> String {
        let t = parseTable(text: box.block.text)
        return r < 0 ? t.header[safe: c] ?? "" : t.rows[safe: r]?[safe: c] ?? ""
    }
    private func set(_ t: inout Table, _ r: Int, _ c: Int, _ v: String) {
        if r < 0 {
            guard t.header.indices.contains(c) else { return }
            if !t.group.isEmpty, t.group == t.header[c] { t.group = v }
            t.header[c] = v
        } else if t.rows.indices.contains(r), t.rows[r].indices.contains(c) { t.rows[r][c] = v }
    }
    private func edit(_ f: (inout Table) -> Void) {
        var t = parseTable(text: box.block.text)
        f(&t)
        editor.replace(box, formatTable(table: t))
    }

    private func widths(_ t: Table) -> [CGFloat] {
        let base: [CGFloat] = t.header.indices.map { c in
            let longest = ([t.header[c]] + t.rows.map { $0[safe: c] ?? "" }).map { $0.reduce(0.0) { $0 + ($1.isASCII ? size * 0.6 : size * 1.05) } }.max() ?? 0
            return min(max(CGFloat(longest) * Typeset.zoom + 24, 80), 280)
        }
        let spare = width - 2 - base.reduce(0, +)
        return spare > 0 ? base.map { $0 + spare / CGFloat(base.count) } : base
    }

    @ViewBuilder private func columnMenu(_ t: Table, _ c: Int) -> some View {
        Button("在前面添加列") { insertColumn(c) }
        Button("在后面添加列") { insertColumn(c + 1) }
        Menu("对齐") {
            ForEach([("靠左", "l"), ("居中", "c"), ("靠右", "r")], id: \.1) { x in Button(x.0) { edit { $0.aligns[c] = x.1 } } }
        }
        Button("升序排列") { edit { $0.rows.sort { $0[c].localizedStandardCompare($1[c]) == .orderedAscending } } }
        Button("降序排列") { edit { $0.rows.sort { $0[c].localizedStandardCompare($1[c]) == .orderedDescending } } }
        if c > 0 { Button("左移") { swapColumn(c, c - 1) } }
        if c < t.header.count - 1 { Button("右移") { swapColumn(c, c + 1) } }
        if t.header.count > 1 { Button("删除列", role: .destructive) { focus = nil; edit { t in t.header.remove(at: c); t.aligns.remove(at: c); for i in t.rows.indices { t.rows[i].remove(at: c) } } } }
    }
    private func insertColumn(_ at: Int) { edit { t in t.header.insert("", at: at); t.aligns.insert("", at: at); for i in t.rows.indices { t.rows[i].insert("", at: at) } } }
    private func swapColumn(_ a: Int, _ b: Int) { edit { t in t.header.swapAt(a, b); t.aligns.swapAt(a, b); for i in t.rows.indices { t.rows[i].swapAt(a, b) } } }
    @ViewBuilder private func rowMenu(_ t: Table, _ r: Int) -> some View {
        // Markdown 表格的第一行是表头,上面不能再有行。
        if r >= 0 { Button("在上面添加行") { edit { $0.rows.insert(Array(repeating: "", count: $0.header.count), at: r) } } }
        Button("在下面添加行") { edit { $0.rows.insert(Array(repeating: "", count: $0.header.count), at: r + 1) } }
        if r > 0 { Button("上移") { edit { $0.rows.swapAt(r, r - 1) } } }
        if r >= 0, r < t.rows.count - 1 { Button("下移") { edit { $0.rows.swapAt(r, r + 1) } } }
        if r >= 0 { Button("删除行", role: .destructive) { focus = nil; edit { $0.rows.remove(at: r) } } }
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

/// 公式和图表的源码在单独的面板里改,正文里只看结果。
struct SourceSheet: View {
    var block: Block
    var done: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var source = ""
    @FocusState private var focus: Bool
    private var math: Bool { block.kind == .math }
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView { RenderView(kind: math ? "math" : "mermaid", source: source).padding() }.frame(maxHeight: .infinity)
                Divider()
                TextEditor(text: $source).font(.system(.body, design: .monospaced)).focused($focus).autocorrectionDisabled().scrollContentBackground(.hidden).padding(8).frame(maxHeight: .infinity)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
            }
            .navigationTitle(math ? "公式(LaTeX)" : "图表(Mermaid)")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { done(math ? "$$\n\(source)\n$$" : "```mermaid\n\(source)\n```"); dismiss() } }
            }
        }
        #if os(macOS)
        .frame(width: 560, height: 460)
        #endif
        .onAppear { source = block.content; focus = true }
    }
}

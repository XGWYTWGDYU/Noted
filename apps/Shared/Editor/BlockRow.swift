import SwiftUI

/// 编辑页向块提供的动作。
struct EditorActions {
    var open: (String) -> Void
    var run: (InsertAction, UUID) -> Void
    var preview: (URL) -> Void
    var sketch: (EBlock) -> Void
}

struct BlockRow: View {
    @Bindable var editor: EditorModel
    var block: EBlock
    var meta: DocMeta
    var actions: EditorActions
    @Environment(AppModel.self) private var app
    @State private var hover = false

    private var selected: Bool { editor.selection.contains(block.id) }
    private var focused: Bool { editor.focused == block.id }

    var body: some View {
        content
            .padding(.leading, CGFloat(block.isList ? block.info.level : 0) * 24)
            .padding(.vertical, block.isList ? 2 : block.isText ? 4 : 7)
            .padding(.top, block.info.kind == .heading ? CGFloat(max(0, 14 - Int(block.info.level) * 2)) : 0)
            .background {
                if selected { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Flux.ink.opacity(0.07)).padding(.horizontal, -8) }
            }
            .overlay(alignment: .topLeading) { gutter }
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            // 文字块用输入框自带的菜单;图片、表格这些没有文字光标的块,靠右键或长按拿到块操作。
            .modifier(BlockContext(on: !block.isText) { BlockMenu(editor: editor, block: block, actions: actions) })
            .overlay {
                if editor.slash?.block == block.id {
                    GeometryReader { g in
                        // 默认在下方展开;下面放不下而上面更宽裕时才翻上去。
                        let view = g.bounds(of: .scrollView) ?? CGRect(x: 0, y: 0, width: 0, height: 1000)
                        let below = view.maxY - g.size.height, above = -view.minY
                        let up = below < 310 && above > below
                        SlashMenu(editor: editor) { pick($0) }
                            .frame(height: 290, alignment: up ? .bottomLeading : .topLeading)
                            .offset(y: up ? -296 : g.size.height + 6)
                    }
                }
            }
            .zIndex(editor.slash?.block == block.id ? 10 : 0)
    }

    /// Mac 上写标题、引用这些行时,行首淡淡地标出它的 Markdown 记号。
    @ViewBuilder private var gutter: some View {
        #if os(macOS)
        if focused, block.info.prefix > 0, !block.isList {
            Text(block.prefix.trimmingCharacters(in: .whitespaces)).font(.system(size: 11, design: .monospaced)).foregroundStyle(Flux.faint)
                .frame(width: 60, alignment: .trailing).offset(x: -68, y: block.info.kind == .heading ? 14 : 5)
        }
        #endif
    }

    // MARK: 内容

    @ViewBuilder private var content: some View {
        switch block.info.kind {
        case .paragraph, .html, .heading, .bullet, .ordered, .toggle, .check, .quote, .callout: textRow
        case .code, .mermaid, .math: SourceBlock(editor: editor, block: block)
        case .table: TableBlock(editor: editor, block: block)
        case .divider: divider
        case .pageBreak:
            HStack { dash; Text("分页").font(.system(size: 11)).foregroundStyle(Flux.faint); dash }.padding(.vertical, 8)
        case .image: image
        case .file: file
        case .pageLink, .pageCard: PageCard(title: block.info.target, large: block.info.kind == .pageCard) { actions.open("[[" + block.info.target) }
        case .bookmark:
            Button { actions.open(block.info.target) } label: {
                Label { VStack(alignment: .leading) {
                    Text(URL(string: block.info.target)?.host() ?? block.info.target).font(.system(size: 14, weight: .semibold)).foregroundStyle(Flux.ink)
                    Text(block.info.target).font(.system(size: 12)).foregroundStyle(Flux.faint).lineLimit(1)
                } } icon: { Image(systemName: "link").foregroundStyle(Flux.soft) }
                .padding(.horizontal, 12).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading).fluxTint()
            }.buttonStyle(.plain)
        }
    }

    private var dash: some View { Line().stroke(Flux.faint, style: .init(lineWidth: 1, dash: [4, 4])).frame(height: 1) }

    /// 所有文字块共用同一个输入框,换格式只换外观:输入框一旦重建就会失焦,键盘会落下再弹起。
    private var textRow: some View {
        let kind = block.info.kind
        return HStack(alignment: .top, spacing: kind == .callout ? 12 : kind == .heading ? 6 : 8) {
            // 原生文字视图不提供基线,所以让记号在首行的高度里居中。
            if block.isList { Color.clear.frame(width: 20, height: lineHeight).overlay { mark } }
            if kind == .callout { calloutMenu }
            field(placeholder: kind == .paragraph || kind == .html)
            if kind == .heading, hover || editor.folded.contains(block.id) { foldButton.frame(height: lineHeight) }
        }
        .padding(.leading, kind == .quote ? 18 : kind == .callout ? 14 : 0).padding(.trailing, kind == .callout ? 14 : 0)
        .padding(.vertical, kind == .quote ? 4 : kind == .callout ? 11 : 0)
        .background { if kind == .callout { Color.clear.fluxTint(calloutLook.0.color.opacity(0.12)) } }
        .overlay(alignment: .leading) { if kind == .quote { Capsule().fill(Flux.ink.opacity(0.75)).frame(width: 3) } }
    }

    @ViewBuilder private var mark: some View {
        switch block.info.kind {
        case .ordered: Text(block.info.target + ".").font(.system(size: 14, weight: .semibold).monospacedDigit()).foregroundStyle(Flux.soft).fixedSize()
        case .toggle: foldButton
        case .check:
            Button { editor.toggleCheck(block.id) } label: {
                Image(systemName: block.info.checked ? "checkmark" : "").font(.system(size: 10, weight: .bold)).foregroundStyle(Flux.raised)
                    .frame(width: 18, height: 18)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(block.info.checked ? Flux.soft : Flux.raised))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Flux.line, lineWidth: 1.5))
            }.buttonStyle(.plain).accessibilityLabel(block.info.checked ? "已勾选" : "未勾选")
        default: Circle().fill(Flux.soft).frame(width: 5, height: 5)
        }
    }

    private var lineHeight: CGFloat {
        let f = Typeset.font(style)
        return ceil(f.ascender - f.descender + f.leading)
    }

    private var foldButton: some View {
        let on = editor.folded.contains(block.id)
        return Button { withAnimation(.snappy) { if on { editor.folded.remove(block.id) } else { editor.folded.insert(block.id) } } } label: {
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(Flux.soft).rotationEffect(.degrees(on ? 0 : 90))
                .frame(width: 20, height: 20).background(Circle().fill(Flux.ink.opacity(on ? 0.1 : 0.05))).contentShape(Circle())
        }.buttonStyle(.plain).accessibilityLabel(on ? "展开" : "折叠")
    }

    private var calloutLook: (Glow, String) {
        switch block.info.target {
        case "tip", "success": (.mint, "lightbulb")
        case "warning", "caution": (.amber, "exclamationmark.triangle")
        case "important", "danger": (.coral, "exclamationmark.octagon")
        default: (.sky, "info.circle")
        }
    }

    private var calloutMenu: some View {
        Menu {
            ForEach([("NOTE", "说明"), ("TIP", "提示"), ("IMPORTANT", "重要"), ("WARNING", "警告")], id: \.0) { t in
                Button(t.1) { var b = block; b.info.target = t.0; editor.setRaw(block.id, b.composed(block.content)) }
            }
        } label: { Image(systemName: calloutLook.1).font(.system(size: 15, weight: .semibold)).foregroundStyle(calloutLook.0.deep) }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().frame(height: lineHeight).accessibilityLabel("提示块类型")
    }

    @ViewBuilder private var divider: some View {
        let g = LinearGradient(colors: [.clear, Flux.faint, .clear], startPoint: .leading, endPoint: .trailing)
        Group {
            switch block.info.level {
            case 1: Capsule().fill(LinearGradient(colors: [.clear, Flux.soft, Flux.soft, .clear], startPoint: .leading, endPoint: .trailing)).frame(height: 4)
            case 2: Rectangle().fill(g).frame(height: 0.5)
            case 3: Line().stroke(Flux.faint, style: .init(lineWidth: 3, lineCap: .round, dash: [0.1, 9])).frame(height: 3)
            default: Rectangle().fill(g).frame(height: 1.5)
            }
        }
        .padding(.vertical, 10).contentShape(Rectangle()).onTapGesture { editor.select(block.id, extend: false) }
    }

    private var image: some View {
        VStack(spacing: 6) {
            AssetImage(path: block.info.target).frame(maxHeight: 620).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .onTapGesture(count: 2) {
                    if block.info.target.contains("whiteboard-") { actions.sketch(block) } else if let u = app.assetURL(block.info.target) { actions.preview(u) }
                }
            TextField("添加说明", text: Binding(get: { block.info.content }, set: { s in
                editor.setRaw(block.id, "![\(s.filter { !"[]\n".contains($0) })](\(block.info.target))", structural: false)
            })).textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(Flux.soft).multilineTextAlignment(.center)
            .opacity(block.info.content.isEmpty && !hover && !selected ? 0 : 1)
        }
        .frame(maxWidth: .infinity)
    }

    private var file: some View {
        Button { if let u = app.assetURL(block.info.target) { actions.preview(u) } else { app.show("文件还没有同步到这台设备") } } label: {
            HStack(spacing: 12) {
                Text((block.info.target as NSString).pathExtension.uppercased().prefix(4)).font(.system(size: 11, weight: .bold)).foregroundStyle(Glow.rose.deep)
                    .frame(width: 42, height: 42).background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Glow.rose.color.opacity(0.2)))
                Text(block.info.content).font(.system(size: 15, weight: .medium)).foregroundStyle(Flux.ink).lineLimit(2)
                Spacer()
                if let u = app.assetURL(block.info.target), let n = (try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
                    Text(Int64(n), format: .byteCount(style: .file)).font(.system(size: 12)).foregroundStyle(Flux.faint)
                }
            }
            .padding(8).fluxTint()
        }.buttonStyle(.plain)
    }

    // MARK: 文字

    private func field(placeholder: Bool = false) -> some View {
        MarkdownField(
            text: block.content, style: style, focused: focused, caret: editor.caret?.block == block.id ? editor.caret : nil, find: editor.find, label: "段落",
            onKey: key, onChange: { editor.type(block.id, $0, caret: $1) },
            onFocus: { on in
                if on { editor.focused = block.id; editor.selection = [] } else if editor.focused == block.id {
                    editor.focused = nil
                    // 点菜单也会让输入框失焦,稍等再收起。
                    Task { try? await Task.sleep(for: .milliseconds(250)); if editor.focused != block.id, editor.slash?.block == block.id { editor.slash = nil } }
                }
            },
            onOpen: actions.open,
            onFiles: { files in
                editor.insert(files.compactMap { f in app.attempt { try app.core.addAsset(name: f.0, bytes: f.1) }.map { assetMarkdown(f.0, $0) } }, after: block.id)
            })
        .overlay(alignment: .topLeading) {
            if block.content.isEmpty, focused || editor.blocks.count == 1 || !placeholder {
                Text(placeholder ? "写点什么,或输入 / 插入内容" : block.info.kind == .heading ? "标题" : "")
                    .font(Font(Typeset.font(style) as CTFont)).foregroundStyle(Flux.faint.opacity(0.8)).allowsHitTesting(false)
            }
        }
    }

    private var style: FieldStyle {
        var s = FieldStyle()
        switch block.info.kind {
        case .heading:
            s.size = [28, 23, 19.5, 17, 16, 15][Int(min(max(block.info.level, 1), 6)) - 1]
            s.weight = 0.4
            s.line = 3
        case .html: s.size = 12.5; s.code = true; s.language = "html"; s.faded = true
        case .quote: s.faded = true
        case .check: s.faded = block.info.checked
        default: break
        }
        return s
    }

    private func key(_ k: FieldKey) -> Bool {
        let id = block.id
        if let s = editor.slash, s.block == id {
            let n = s.mode == .insert ? InsertItem.match(s.query).count : editor.pageChoices(s.query).count
            if n > 0 {
                switch k {
                case .menuOpen: return true
                case .up: editor.slash?.index = (s.index - 1 + n) % n; return true
                case .down: editor.slash?.index = (s.index + 1) % n; return true
                case .enter, .tab: pick(min(s.index, n - 1)); return true
                case .escape: editor.slash = nil; return true
                default: break
                }
            }
        }
        switch k {
        case .menuOpen: return false
        case .enter(let p): editor.enter(id, at: p); return true
        case .backspace: editor.backspace(id); return true
        case .up: return editor.moveFocus(from: id, -1)
        case .down: return editor.moveFocus(from: id, 1)
        case .tab(let back): editor.indent([id], back ? -1 : 1); return true
        case .escape: editor.select(id, extend: false); return true
        case .undo: editor.undo(); return true
        case .redo: editor.redo(); return true
        }
    }

    private func pick(_ i: Int) {
        guard let s = editor.slash, let n = editor.index(s.block) else { return }
        let u = Array(editor.blocks[n].content.utf16), open = s.mode == .insert ? 1 : 2
        let before = String(decoding: u[..<min(s.start, u.count)], as: UTF16.self)
        let after = String(decoding: u[min(s.start + open + s.query.utf16.count, u.count)...], as: UTF16.self)
        editor.slash = nil
        if s.mode == .page {
            guard let choice = editor.pageChoices(s.query)[safe: i] else { return }
            let title = choice.1 ? app.change { try app.core.createPage(title: choice.0, folder: meta.folder) } : choice.0
            guard let title else { return }
            let link = "[[\(title)]]"
            editor.setRaw(s.block, editor.blocks[n].composed(before + link + after))
            if editor.blocks[n].isText { editor.focus(s.block, at: (before + link).utf16.count) } else { editor.focused = nil }
        } else {
            guard let item = InsertItem.match(s.query)[safe: i] else { return }
            editor.setRaw(s.block, editor.blocks[n].composed(before + after))
            editor.focus(s.block, at: before.utf16.count)
            actions.run(item.action, s.block)
        }
    }
}

struct Line: Shape {
    func path(in r: CGRect) -> Path { Path { $0.move(to: CGPoint(x: 0, y: r.midY)); $0.addLine(to: CGPoint(x: r.width, y: r.midY)) } }
}

func assetMarkdown(_ name: String, _ path: String) -> String {
    let ext = (path as NSString).pathExtension.lowercased()
    let label = name.filter { !"[]\n".contains($0) }
    return ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp"].contains(ext) ? "![](\(path))" : "[\(label)](\(path))"
}

/// 正文里的子页面。
struct PageCard: View {
    @Environment(AppModel.self) private var app
    var title: String
    var large: Bool
    var open: () -> Void
    var body: some View {
        let d = app.core.resolve(title: title).flatMap { app.byID[$0] }
        Button(action: open) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: d == nil ? "plus" : "doc.text").font(.system(size: 14, weight: .medium)).foregroundStyle(Flux.soft).frame(width: 34, height: 34)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Flux.ink.opacity(0.05)))
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.system(size: large ? 17 : 15, weight: .semibold)).foregroundStyle(Flux.ink)
                    if d == nil { Text("还没有这篇笔记,点按创建").font(.system(size: 12)).foregroundStyle(Flux.faint) }
                    else if large { Text(d!.preview).font(.system(size: 13)).foregroundStyle(Flux.soft).lineLimit(5).lineSpacing(3).multilineTextAlignment(.leading) }
                }
                .frame(minHeight: 34)
                Spacer(minLength: 0)
                if large, let p = d?.image, !p.isEmpty {
                    AssetImage(path: p, max: 400, fill: true).frame(width: 110, height: 86).clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
            }
            .padding(large ? 16 : 2).frame(maxWidth: .infinity, alignment: .leading)
            .modifier(CardIf(on: large)).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct CardIf: ViewModifier {
    var on: Bool
    func body(content: Content) -> some View { if on { content.fluxCard(18, fill: Flux.raised) } else { content } }
}

private struct BlockContext<M: View>: ViewModifier {
    var on: Bool
    @ViewBuilder var menu: () -> M
    func body(content: Content) -> some View { if on { content.contextMenu { menu() } } else { content } }
}

struct BlockMenu: View {
    @Bindable var editor: EditorModel
    var block: EBlock
    var actions: EditorActions
    private var ids: Set<UUID> { editor.selection.contains(block.id) ? editor.selection : [block.id] }
    var body: some View {
        if block.isText {
            Menu("转换为", systemImage: "arrow.triangle.2.circlepath") {
                ForEach(InsertItem.all) { i in
                    if case .convert(let p) = i.action { Button(i.name, systemImage: i.symbol) { editor.convert(ids, to: p) } }
                }
            }
        }
        if block.info.target.contains("whiteboard-") { Button("编辑白板", systemImage: "scribble") { actions.sketch(block) } }
        if block.info.kind == .pageLink || block.info.kind == .pageCard {
            Button(block.info.kind == .pageLink ? "显示为卡片" : "显示为页面", systemImage: "rectangle.portrait.on.rectangle.portrait") {
                editor.setRaw(block.id, (block.info.kind == .pageLink ? "!" : "") + "[[\(block.info.target)]]")
            }
        }
        Button("选中", systemImage: "checkmark.circle") { editor.select(block.id, extend: false) }
        Divider()
        Button("上移", systemImage: "arrow.up") { editor.move(ids, by: -1) }
        Button("下移", systemImage: "arrow.down") { editor.move(ids, by: 1) }
        Button("创建副本", systemImage: "plus.square.on.square") { editor.duplicate(ids) }
        Button("移到新页面", systemImage: "doc.badge.plus") { editor.extract(ids, card: false) }
        Button("收进卡片", systemImage: "rectangle.stack.badge.plus") { editor.extract(ids, card: true) }
        Divider()
        Button("删除", systemImage: "trash", role: .destructive) { editor.delete(ids) }
    }
}

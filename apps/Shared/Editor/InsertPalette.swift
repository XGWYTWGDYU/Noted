import SwiftUI

enum InsertAction: Hashable {
    case convert(String), raw(String), image, file, board, page(card: Bool), today
}

struct InsertItem: Identifiable, Hashable {
    var symbol: String
    var name: String
    var hint: String
    var keys: String
    var action: InsertAction
    var glow: Glow = .ink
    var id: String { name }

    static let all: [InsertItem] = [
        .init(symbol: "text.alignleft", name: "正文", hint: "", keys: "zw text", action: .convert("")),
        .init(symbol: "1.circle", name: "一级标题", hint: "#", keys: "bt h1", action: .convert("# ")),
        .init(symbol: "2.circle", name: "二级标题", hint: "##", keys: "bt h2", action: .convert("## ")),
        .init(symbol: "3.circle", name: "三级标题", hint: "###", keys: "bt h3", action: .convert("### ")),
        .init(symbol: "4.circle", name: "四级标题", hint: "####", keys: "bt h4", action: .convert("#### ")),
        .init(symbol: "list.bullet", name: "列表", hint: "-", keys: "lb list", action: .convert("- ")),
        .init(symbol: "list.number", name: "编号列表", hint: "1.", keys: "bh number", action: .convert("1. ")),
        .init(symbol: "chevron.down.circle", name: "折叠列表", hint: "+", keys: "zd toggle", action: .convert("+ ")),
        .init(symbol: "quote.opening", name: "引用", hint: ">", keys: "yy quote", action: .convert("> ")),
        .init(symbol: "lightbulb", name: "提示块", hint: "[!TIP]", keys: "ts tip callout", action: .convert("> [!TIP]\n> "), glow: .mint),
        .init(symbol: "info.circle", name: "说明块", hint: "[!NOTE]", keys: "sm note callout", action: .convert("> [!NOTE]\n> "), glow: .sky),
        .init(symbol: "exclamationmark.triangle", name: "警告块", hint: "[!WARNING]", keys: "jg warning callout", action: .convert("> [!WARNING]\n> "), glow: .amber),
        .init(symbol: "doc", name: "页面", hint: "[[ ]]", keys: "ym page", action: .page(card: false)),
        .init(symbol: "rectangle.portrait.on.rectangle.portrait", name: "卡片", hint: "![[ ]]", keys: "kp card", action: .page(card: true)),
        .init(symbol: "photo", name: "图片", hint: "![ ]( )", keys: "tp image", action: .image),
        .init(symbol: "paperclip", name: "文件", hint: "[ ]( )", keys: "wj file", action: .file),
        .init(symbol: "scribble.variable", name: "白板", hint: "SVG", keys: "bb draw", action: .board),
        .init(symbol: "tablecells", name: "表格", hint: "| |", keys: "bg table", action: .raw("| 列一 | 列二 | 列三 |\n| --- | --- | --- |\n|  |  |  |\n|  |  |  |")),
        .init(symbol: "square.grid.2x2", name: "图库", hint: "| |", keys: "tk gallery", action: .raw("<!-- view: gallery -->\n| 名称 | 图片 | 说明 |\n| --- | --- | --- |\n| 第一项 |  |  |\n| 第二项 |  |  |")),
        .init(symbol: "rectangle.split.3x1", name: "看板", hint: "| |", keys: "kb kanban board", action: .raw("<!-- view: board group: 阶段 -->\n| 名称 | 阶段 |\n| --- | --- |\n| 第一项 | 构思 |\n| 第二项 | 整理 |")),
        .init(symbol: "chevron.left.forwardslash.chevron.right", name: "代码块", hint: "```", keys: "dm code", action: .raw("```\n\n```")),
        .init(symbol: "function", name: "公式", hint: "$$", keys: "gs math latex", action: .raw("$$\n\n$$")),
        .init(symbol: "point.3.connected.trianglepath.dotted", name: "图表", hint: "mermaid", keys: "tb mermaid chart", action: .raw("```mermaid\ngraph LR\n  想法 --> 笔记 --> 卡片\n```")),
        .init(symbol: "minus", name: "分隔线", hint: "---", keys: "fg divider", action: .raw("---")),
        .init(symbol: "equal", name: "粗分隔线", hint: "***", keys: "fg divider", action: .raw("***")),
        .init(symbol: "line.diagonal", name: "细分隔线", hint: "___", keys: "fg divider", action: .raw("___")),
        .init(symbol: "ellipsis", name: "点分隔线", hint: "- - -", keys: "fg divider", action: .raw("- - -")),
        .init(symbol: "arrow.up.and.line.horizontal.and.arrow.down", name: "分页", hint: "", keys: "fy pagebreak", action: .raw("<!-- pagebreak -->")),
        .init(symbol: "calendar", name: "今天的日期", hint: "", keys: "rq date today", action: .today),
    ]

    static func match(_ q: String) -> [InsertItem] {
        q.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(q) || $0.hint == q || $0.keys.split(separator: " ").contains { $0.hasPrefix(q.lowercased()) } }
    }
}

/// 斜杠菜单与 `[[` 页面选择共用的浮卡。
struct SlashMenu: View {
    @Bindable var editor: EditorModel
    var run: (Int) -> Void
    var body: some View {
        if let s = editor.slash {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        if s.mode == .insert {
                            ForEach(Array(InsertItem.match(s.query).enumerated()), id: \.element.id) { i, item in
                                row(i, item.symbol, item.name, item.hint, item.glow, s.index)
                            }
                        } else {
                            ForEach(Array(editor.pageChoices(s.query).enumerated()), id: \.offset) { i, p in
                                row(i, p.1 ? "plus" : "doc", p.1 ? "新建「\(p.0)」" : p.0, "", .ink, s.index)
                            }
                        }
                    }
                    .padding(6)
                }
                .onChange(of: s.index) { _, i in proxy.scrollTo(i) }
            }
            .frame(width: 270).frame(maxHeight: 290)
            .fixedSize(horizontal: false, vertical: true)
            .fluxCard(20, fill: Flux.raised, lifted: true)
        }
    }
    private func row(_ i: Int, _ symbol: String, _ name: String, _ hint: String, _ glow: Glow, _ on: Int) -> some View {
        Button { run(i) } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(glow.deep)
                    .frame(width: 28, height: 28).background(Circle().fill(glow.color.opacity(0.18)))
                Text(name).font(.system(size: 14)).foregroundStyle(Flux.ink).lineLimit(1)
                Spacer()
                Text(hint).font(.system(size: 11, design: .monospaced)).foregroundStyle(Flux.faint)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
        }
        .buttonStyle(RowButtonStyle(active: i == on, glow: glow)).id(i)
    }
}

extension EditorModel {
    /// 标题与是否为新建。
    func pageChoices(_ q: String) -> [(String, Bool)] {
        let hits = app.docs.filter { $0.trashed == nil && $0.id != docID && !$0.meta.title.isEmpty && (q.isEmpty || $0.title.localizedCaseInsensitiveContains(q)) }.prefix(8).map { ($0.title, false) }
        let t = q.trimmingCharacters(in: .whitespaces)
        return hits + (t.isEmpty || hits.contains { $0.0 == t } ? [] : [(t, true)])
    }
}

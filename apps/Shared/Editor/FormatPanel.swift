import SwiftUI

/// 格式面板。只收 Markdown 写得出来的格式,作用于选中的块,没有选中时作用于光标所在的块。
struct FormatPanel: View {
    @Bindable var editor: EditorModel
    /// 在指定块的位置新建页面(false)或卡片(true)。
    var newPage: (Bool, UUID) -> Void

    private var ids: Set<UUID> { editor.targets }
    private var textual: Bool { editor.blocks.contains { ids.contains($0.id) && $0.isText } }
    private var listed: Bool { editor.blocks.contains { ids.contains($0.id) && $0.isList } }
    private var typing: Bool { editor.selection.isEmpty && textual }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            section("段落") {
                grid(3) {
                    style("正文", "", size: 13, weight: .regular)
                    style("一级标题", "# ", size: 15.5, weight: .bold)
                    style("二级标题", "## ", size: 14.5, weight: .bold)
                    style("三级标题", "### ", size: 13.5, weight: .semibold)
                    style("四级标题", "#### ", size: 12.5, weight: .semibold)
                    style("引用", "> ", size: 13, weight: .regular)
                }
            }
            section("文字") {
                grid(6) {
                    mark("bold", "粗体", "**")
                    mark("italic", "斜体", "*")
                    mark("strikethrough", "删除线", "~~")
                    mark("highlighter", "高亮", "==")
                    mark("chevron.left.forwardslash.chevron.right", "行内代码", "`")
                    icon("link", "链接", enabled: typing) { FieldHub.shared.link() }
                }
            }
            section("列表") {
                grid(6) {
                    list("list.bullet", "列表", "- ")
                    list("list.number", "编号列表", "1. ")
                    list("chevron.down.circle", "折叠列表", "+ ")
                    list("checkmark.square", "勾选列表", "- [ ] ")
                    icon("decrease.indent", "减少缩进", enabled: listed) { editor.indent(ids, -1) }
                    icon("increase.indent", "增加缩进", enabled: listed) { editor.indent(ids, 1) }
                }
            }
            section("提示块") {
                grid(3) {
                    style("提示", "> [!TIP]\n> ", size: 13, weight: .medium, glow: .mint)
                    style("说明", "> [!NOTE]\n> ", size: 13, weight: .medium, glow: .sky)
                    style("警告", "> [!WARNING]\n> ", size: 13, weight: .medium, glow: .amber)
                }
            }
            section("收进") {
                grid(2) {
                    gather("页面", "doc", card: false)
                    gather("卡片", "rectangle.portrait.on.rectangle.portrait", card: true)
                }
            }
            section(editor.selection.count > 1 ? "已选 \(editor.selection.count) 块" : "块") {
                grid(4) {
                    icon("arrow.up", "上移") { editor.move(ids, by: -1) }
                    icon("arrow.down", "下移") { editor.move(ids, by: 1) }
                    icon("plus.square.on.square", "创建副本") { editor.duplicate(ids) }
                    icon("trash", "删除") { editor.delete(ids) }
                }
            }
        }
        .disabled(ids.isEmpty)
    }

    private func section<V: View>(_ title: String, @ViewBuilder _ content: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 8) { SectionLabel(title); content() }
    }

    private func grid<V: View>(_ n: Int, @ViewBuilder _ content: () -> V) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: n), spacing: 6, content: content)
    }

    private func style(_ name: String, _ prefix: String, size: CGFloat, weight: Font.Weight, glow: Glow = .ink) -> some View {
        let on = editor.has(prefix)
        return Button { editor.toggle(prefix) } label: { Text(name).font(.system(size: size, weight: weight)).lineLimit(1).minimumScaleFactor(0.8) }
            .buttonStyle(TileButtonStyle(active: on, glow: glow)).disabled(!textual)
            .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func list(_ symbol: String, _ name: String, _ prefix: String) -> some View {
        let on = editor.has(prefix)
        return Button { editor.toggle(prefix) } label: { Image(systemName: symbol) }
            .buttonStyle(TileButtonStyle(active: on)).disabled(!textual)
            .help(name).accessibilityLabel(name).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func mark(_ symbol: String, _ name: String, _ m: String) -> some View {
        icon(symbol, name, enabled: typing) { FieldHub.shared.wrap(m) }
    }

    private func icon(_ symbol: String, _ name: String, enabled: Bool = true, _ f: @escaping () -> Void) -> some View {
        Button(action: f) { Image(systemName: symbol) }.buttonStyle(TileButtonStyle()).disabled(!enabled).help(name).accessibilityLabel(name)
    }

    private func gather(_ name: String, _ symbol: String, card: Bool) -> some View {
        Button {
            let part = editor.blocks.filter { ids.contains($0.id) }
            // 空行上没有内容可收,直接在这里新建一个。
            if part.count == 1, part[0].isText, part[0].content.isEmpty { newPage(card, part[0].id) } else { editor.extract(ids, card: card) }
        } label: { Label(name, systemImage: symbol) }
        .buttonStyle(TileButtonStyle())
    }
}

import SwiftUI

/// Mac 上从「Aa」弹出的格式菜单。
struct FormatMenu: View {
    @Bindable var editor: EditorModel
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                ForEach([(Inline.bold, "bold"), (.italic, "italic"), (.strike, "strikethrough"), (.code, "chevron.left.forwardslash.chevron.right"), (.highlight, "highlighter")], id: \.0) { f, symbol in
                    let on = editor.inline.contains(f)
                    Button { editor.toggle(f) } label: {
                        Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(Color(on ? Look.onControl : Look.text)).frame(width: 26, height: 24)
                            .background(on ? Color(Look.control) : .clear, in: .rect(cornerRadius: 5)).contentShape(Rectangle())
                    }.buttonStyle(.plain).help(f.name).accessibilityLabel(f.name).accessibilityAddTraits(on ? .isSelected : [])
                }
            }.padding(.horizontal, 8).padding(.vertical, 7)
            Divider().padding(.horizontal, 8)
            VStack(alignment: .leading, spacing: 0) {
                row(.title, .system(size: 20, weight: .bold))
                row(.heading, .system(size: 16, weight: .bold))
                row(.subheading, .system(size: 13, weight: .bold))
                row(.body, .system(size: 13))
                row(.mono, .system(size: 12, design: .monospaced))
                row(.bullet, .system(size: 13), lead: "•")
                row(.dash, .system(size: 13), lead: "–")
                row(.number, .system(size: 13), lead: "1.")
            }.padding(.vertical, 5)
            Divider().padding(.horizontal, 8)
            row(.quote, .system(size: 13), lead: "▎").padding(.vertical, 5)
        }
        .frame(width: 176)
    }
    private func row(_ s: Style, _ font: Font, lead: String = "") -> some View { MenuRow(style: s, font: font, lead: lead, on: editor.style == s) { editor.toggle(s) } }

    private struct MenuRow: View {
        var style: Style, font: Font, lead: String, on: Bool
        var act: () -> Void
        @State private var hover = false
        var body: some View {
            Button(action: act) {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).opacity(on ? 1 : 0).frame(width: 14)
                    if !lead.isEmpty { Text(lead).font(font) }
                    Text(style.name).font(font)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color(hover ? Look.onControl : Look.text)).padding(.horizontal, 6).frame(height: 28)
                .background(hover ? Color(Look.control) : .clear, in: .rect(cornerRadius: 6)).contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(.horizontal, 6).onHover { hover = $0 }.accessibilityAddTraits(on ? .isSelected : [])
        }
    }
}

#if os(iOS)
/// iPhone 上换掉键盘、iPad 上从工具栏弹出的格式面板。
struct FormatPanel: View {
    @Bindable var editor: EditorModel
    var close: () -> Void
    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("格式").font(.headline)
                Spacer()
                Button(action: close) { Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)).foregroundStyle(.primary).frame(width: 36, height: 36).glassCapsule() }.buttonStyle(.plain).accessibilityLabel("关闭")
            }.padding(.horizontal, 20)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        chip(.title, .system(size: 24, weight: .bold))
                        chip(.heading, .system(size: 20, weight: .bold))
                        chip(.subheading, .system(size: 17, weight: .bold))
                        chip(.body, .system(size: 17))
                        chip(.mono, .system(size: 16, design: .monospaced))
                    }.padding(.horizontal, 14)
                }
                .onAppear { proxy.scrollTo(editor.style, anchor: .center) }
            }
            HStack(spacing: 10) {
                group {
                    key("bold", Inline.bold); key("italic", Inline.italic); key("strikethrough", Inline.strike)
                }
                group { key("highlighter", Inline.highlight); key("chevron.left.forwardslash.chevron.right", Inline.code) }
            }.padding(.horizontal, 16)
            HStack(spacing: 10) {
                group { key("list.bullet", Style.bullet); key("list.dash", Style.dash); key("list.number", Style.number) }
                group {
                    tap("decrease.indent", "减少缩进", false) { editor.indent(-1) }
                    tap("increase.indent", "增加缩进", false) { editor.indent(1) }
                }
                group { key("text.quote", Style.quote) }.frame(maxWidth: 60)
            }.padding(.horizontal, 16)
            Spacer(minLength: 0)
        }
        .padding(.top, 14)
        .tint(Color(Look.control))
    }
    private func chip(_ s: Style, _ f: Font) -> some View {
        let on = editor.style == s
        return Button { editor.set(s) } label: {
            Text(s.name).font(f).foregroundStyle(Color(on ? Look.onControl : Look.text)).padding(.horizontal, 14).frame(height: 42).background(on ? Color(Look.control) : .clear, in: .capsule).contentShape(Rectangle())
        }.buttonStyle(.plain).id(s).accessibilityAddTraits(on ? .isSelected : [])
    }
    private func group<V: View>(@ViewBuilder _ v: () -> V) -> some View { HStack(spacing: 2, content: v).clipShape(.capsule) }
    private func key(_ symbol: String, _ f: Inline) -> some View { tap(symbol, f.name, editor.inline.contains(f)) { editor.toggle(f) } }
    private func key(_ symbol: String, _ s: Style) -> some View { tap(symbol, s.name, editor.style == s) { editor.toggle(s) } }
    private func tap(_ symbol: String, _ name: String, _ on: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: symbol).font(.system(size: 18, weight: .medium)).foregroundStyle(Color(on ? Look.onControl : Look.text)).frame(maxWidth: .infinity).frame(height: 44)
                .background(on ? Color(Look.control) : Color(uiColor: .secondarySystemFill)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(name).accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// iPhone 键盘上方的工具条。
struct KeyboardBar: View {
    @Bindable var editor: EditorModel
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                Button { editor.view?.showPanel(true) } label: { Text("Aa").font(.system(size: 19, weight: .medium)).frame(width: 46, height: 44).contentShape(Rectangle()) }.accessibilityLabel("格式")
                key("checklist", "核对清单") { editor.toggle(.check) }
                key("tablecells", "表格") { editor.insertTable() }
                AttachMenu(editor: editor) { Image(systemName: "paperclip").frame(width: 46, height: 44).contentShape(Rectangle()) }
                key("pencil.tip.crop.circle", "涂鸦") { editor.sheet = .board(nil, nil) }
                key("link", "链接") { editor.askLink() }
                key("decrease.indent", "减少缩进") { editor.indent(-1) }
                key("increase.indent", "增加缩进") { editor.indent(1) }
                key("arrow.up.to.line", "上移") { editor.move(-1) }
                key("arrow.down.to.line", "下移") { editor.move(1) }
                key("text.quote", "块引用") { editor.toggle(.quote) }
                Menu {
                    Button("项目符号", systemImage: "list.bullet") { editor.toggle(.bullet) }
                    Button("短划线", systemImage: "list.dash") { editor.toggle(.dash) }
                    Button("编号", systemImage: "list.number") { editor.toggle(.number) }
                } label: { Image(systemName: "list.bullet").frame(width: 46, height: 44).contentShape(Rectangle()) }.accessibilityLabel("列表")
            }
            .font(.system(size: 19)).foregroundStyle(.primary).buttonStyle(.plain).padding(.horizontal, 8)
        }
        .frame(height: 46).clipShape(.capsule).glassCapsule().padding(.horizontal, 14).padding(.vertical, 6)
    }
    private func key(_ symbol: String, _ name: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: symbol).frame(width: 46, height: 44).contentShape(Rectangle()) }.accessibilityLabel(name)
    }
}
#endif

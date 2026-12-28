import SwiftUI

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
    private let colors = [("#22252B", "黑色"), ("#0A84C9", "蓝色"), ("#14996A", "绿色"), ("#E09A16", "黄色"), ("#E0503E", "红色"), ("#8B6CF0", "紫色")]

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                canvas
                HStack(spacing: 12) {
                    ForEach(colors, id: \.0) { c, name in
                        Button { color = c; erasing = false } label: {
                            Circle().fill(Color(hex: UInt32(c.dropFirst(), radix: 16)!)).frame(width: 24, height: 24)
                                .padding(3).overlay { Circle().strokeBorder(Color(Look.control), lineWidth: color == c && !erasing ? 2 : 0) }
                        }.buttonStyle(.plain).accessibilityLabel(name).accessibilityAddTraits(color == c && !erasing ? .isSelected : [])
                    }
                    Slider(value: $width, in: 2...30).frame(maxWidth: 140).accessibilityLabel("笔画粗细")
                    Toggle(isOn: $erasing) { Image(systemName: "eraser") }.toggleStyle(.button).accessibilityLabel("橡皮擦")
                }
                Spacer(minLength: 0)
            }
            .padding()
            .navigationTitle("涂鸦")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItemGroup {
                    Button("撤销", systemImage: "arrow.uturn.backward") { if let s = sketch.strokes.popLast() { redo.append(s) } }.disabled(sketch.strokes.isEmpty)
                    Button("重做", systemImage: "arrow.uturn.forward") { if let s = redo.popLast() { sketch.strokes.append(s) } }.disabled(redo.isEmpty)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { if let p = app.attempt({ try app.core.addAsset(name: "whiteboard.svg", bytes: Data(sketch.svg.utf8)) }) { done(p); dismiss() } }.disabled(sketch.strokes.isEmpty)
                }
            }
        }
        #if os(macOS)
        .frame(width: 820, height: 640)
        #endif
        .onAppear { if let original, let u = app.assetURL(original) { sketch = Sketch(url: u) } }
        .interactiveDismissDisabled()
    }

    private var canvas: some View {
        GeometryReader { g in
            SketchView(sketch: sketch).clipShape(.rect(cornerRadius: 10)).overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.separator) }
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    let k = Sketch.size.width / g.size.width
                    let p = CGPoint(x: min(max(v.location.x * k, 0), Sketch.size.width), y: min(max(v.location.y * k, 0), Sketch.size.height))
                    if erasing { sketch.strokes.removeAll { s in s.points.contains { hypot($0.x - p.x, $0.y - p.y) < 16 + s.width } } } else if drawing {
                        sketch.strokes[sketch.strokes.count - 1].points.append(p)
                    } else {
                        drawing = true; redo = []
                        sketch.strokes.append(.init(points: [p], color: color, width: width))
                    }
                }.onEnded { _ in drawing = false })
        }
        .aspectRatio(Sketch.size.width / Sketch.size.height, contentMode: .fit)
    }
}

// 生成窗口底上的染色位图(原创构图,可重复生成):swift scripts/make-gradient.swift
// 一条光带从左下流向右上,两侧是冷暖不同的余光。透明度很低且几乎恒定,变化只在颜色里。
import AppKit

let n = 256
let tint = 0.6
struct Spot { var x, y, r: Double; var c: (Double, Double, Double) }

func render(_ spots: [Spot], alpha: Double, swing: Double, to path: String) throws {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB, bitmapFormat: .alphaNonpremultiplied, bytesPerRow: n * 4, bitsPerPixel: 32)!
    let p = rep.bitmapData!
    var seed: UInt64 = 7
    func noise() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 40) / Double(1 << 24) - 0.5 }
    for j in 0..<n { for i in 0..<n {
        let u = Double(i) / Double(n - 1), v = Double(j) / Double(n - 1)
        // 坐标轻轻弯一下,光带就有了流动的弧度。
        let x = u + 0.09 * sin(v * 3.4 + 0.6), y = v + 0.07 * sin(u * 4.1)
        var sum = (0.0, 0.0, 0.0), w = 0.0
        for s in spots {
            let k = exp(-(pow(x - s.x, 2) + pow(y - s.y, 2)) / (2 * s.r * s.r))
            sum = (sum.0 + s.c.0 * k, sum.1 + s.c.1 * k, sum.2 + s.c.2 * k); w += k
        }
        // 向自身的灰度靠拢,只留一点色相,不让底色抢过内容。
        let grey = (sum.0 + sum.1 + sum.2) / 3
        sum = (grey + (sum.0 - grey) * tint, grey + (sum.1 - grey) * tint, grey + (sum.2 - grey) * tint)
        let ribbon = exp(-pow(x + y - 1.02, 2) / 0.05)
        let o = (j * n + i) * 4
        // 抖动消除低透明度下的色带。
        p[o] = UInt8(max(0, min(255, sum.0 / w + noise()))); p[o + 1] = UInt8(max(0, min(255, sum.1 / w + noise()))); p[o + 2] = UInt8(max(0, min(255, sum.2 / w + noise())))
        p[o + 3] = UInt8(max(0, min(255, (alpha + swing * ribbon) * 255 + noise())))
    } }
    rep.size = NSSize(width: n / 2, height: n / 2)
    try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

let out = "apps/Shared/Assets.xcassets/WindowGlow.imageset/"
try render([
    Spot(x: 0.05, y: 0.02, r: 0.26, c: (255, 214, 190)), Spot(x: 0.45, y: 0.10, r: 0.24, c: (255, 200, 224)),
    Spot(x: 0.98, y: 0.08, r: 0.28, c: (190, 184, 255)), Spot(x: 0.52, y: 0.50, r: 0.22, c: (150, 214, 255)),
    Spot(x: 0.04, y: 0.92, r: 0.28, c: (120, 205, 255)), Spot(x: 0.60, y: 0.96, r: 0.26, c: (170, 236, 212)),
    Spot(x: 1.00, y: 0.80, r: 0.26, c: (255, 226, 176)),
], alpha: 0.11, swing: 0.02, to: out + "window-glow-light.png")
try render([
    Spot(x: 0.05, y: 0.02, r: 0.26, c: (150, 70, 60)), Spot(x: 0.45, y: 0.10, r: 0.24, c: (160, 50, 110)),
    Spot(x: 0.98, y: 0.08, r: 0.28, c: (96, 76, 210)), Spot(x: 0.52, y: 0.50, r: 0.22, c: (30, 110, 200)),
    Spot(x: 0.04, y: 0.92, r: 0.28, c: (14, 130, 190)), Spot(x: 0.60, y: 0.96, r: 0.26, c: (24, 130, 96)),
    Spot(x: 1.00, y: 0.80, r: 0.26, c: (130, 90, 30)),
], alpha: 0.07, swing: 0.015, to: out + "window-glow-dark.png")

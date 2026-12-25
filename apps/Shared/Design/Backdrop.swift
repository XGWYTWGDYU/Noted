import SwiftUI

/// 整个窗口唯一的底。Mac 上是桌面透上来的模糊,再染一层很淡的光;侧栏与内容都直接落在上面。
struct Backdrop: View {
    var body: some View {
        #if os(macOS)
        WindowBlur()
        #else
        // iOS 的应用身后没有内容可透,用同一张光染在纯色底上。
        ZStack { Flux.canvas; Image("WindowGlow").resizable().opacity(0.8) }.accessibilityHidden(true)
        #endif
    }
}

#if os(macOS)
private struct WindowBlur: NSViewRepresentable {
    final class Blur: NSVisualEffectView {
        private let glow = NSImageView()
        init() {
            super.init(frame: .zero)
            blendingMode = .behindWindow
            material = .headerView
            state = .followsWindowActiveState
            glow.image = NSImage(named: "WindowGlow")
            glow.imageScaling = .scaleAxesIndependently
            glow.alphaValue = 0.8
            glow.autoresizingMask = [.width, .height]
            glow.setAccessibilityElement(false)
            // 位图自身的尺寸不参与布局,只跟着窗口拉伸。
            for a in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
                glow.setContentHuggingPriority(.init(1), for: a); glow.setContentCompressionResistancePriority(.init(1), for: a)
            }
            addSubview(glow)
        }
        required init?(coder: NSCoder) { fatalError("不从 nib 创建") }
        override func layout() { super.layout(); glow.frame = bounds }
        /// 切换深浅色时重设材质,避免停在旧外观的色调上。
        override func viewDidChangeEffectiveAppearance() {
            material = .headerView
            super.viewDidChangeEffectiveAppearance()
        }
    }
    func makeNSView(context: Context) -> Blur { Blur() }
    func updateNSView(_ v: Blur, context: Context) {}
}
#endif

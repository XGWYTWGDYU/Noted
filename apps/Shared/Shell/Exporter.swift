import SwiftUI
import WebKit

@MainActor enum Exporter {
    #if os(macOS)
    private static func choose(_ title: String) -> URL? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = "导出到这里"; p.message = title
        return p.runModal() == .OK ? p.url : nil
    }
    private static func finish(_ path: String?) { if let path { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } }
    static func export(_ id: String, _ format: String, _ app: AppModel) {
        guard let d = choose("选择导出位置") else { return }
        finish(app.attempt { try app.core.exportDoc(id: id, format: format, directory: d.path) })
    }
    static func exportAll(_ app: AppModel) {
        guard let d = choose("全部笔记会以 Markdown 导出到一个新文件夹") else { return }
        finish(app.attempt { try app.core.exportAll(directory: d.path) })
    }
    private static var printer: Printer?
    private final class Printer: NSObject, WKNavigationDelegate {
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 595, height: 842), configuration: { let c = WKWebViewConfiguration(); c.defaultWebpagePreferences.allowsContentJavaScript = false; return c }())
        func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
            guard let window = NSApp.keyWindow ?? NSApp.windows.first else { return }
            let info = NSPrintInfo.shared.copy() as! NSPrintInfo
            info.horizontalPagination = .fit; info.verticalPagination = .automatic
            let op = w.printOperation(with: info)
            op.view?.frame = w.bounds
            op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        }
    }
    static func printDoc(_ id: String, _ app: AppModel) {
        guard let html = app.attempt({ try app.core.docHtml(id: id) }) else { return }
        let p = Printer(); printer = p
        p.web.navigationDelegate = p
        p.web.loadHTMLString(html, baseURL: nil)
    }
    #else
    private static func share(_ url: URL) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }), var top = scene.keyWindow?.rootViewController else { return }
        while let p = top.presentedViewController { top = p }
        let c = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        c.popoverPresentationController?.sourceView = top.view
        c.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
        top.present(c, animated: true)
    }
    private static func temp() -> String { FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).path }
    static func export(_ id: String, _ format: String, _ app: AppModel) {
        if let p = app.attempt({ try app.core.exportDoc(id: id, format: format, directory: temp()) }) { share(URL(fileURLWithPath: p)) }
    }
    static func exportAll(_ app: AppModel) {
        if let p = app.attempt({ try app.core.exportAll(directory: temp()) }) { share(URL(fileURLWithPath: p)) }
    }
    static func printDoc(_ id: String, _ app: AppModel) {
        guard let html = app.attempt({ try app.core.docHtml(id: id) }) else { return }
        let c = UIPrintInteractionController.shared
        let f = UIMarkupTextPrintFormatter(markupText: html)
        f.perPageContentInsets = UIEdgeInsets(top: 48, left: 48, bottom: 48, right: 48)
        c.printFormatter = f
        c.present(animated: true)
    }
    #endif
}

import SwiftUI
import VisionKit

/// 系统相机。
struct CameraView: UIViewControllerRepresentable {
    static var available: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }
    var done: (Data) -> Void
    @Environment(\.dismiss) private var dismiss
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let owner: CameraView
        init(_ o: CameraView) { owner = o }
        func imagePickerController(_ c: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let d = (info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.85) { owner.done(d) }
            owner.dismiss()
        }
        func imagePickerControllerDidCancel(_ c: UIImagePickerController) { owner.dismiss() }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let c = UIImagePickerController()
        c.sourceType = .camera
        c.delegate = context.coordinator
        return c
    }
    func updateUIViewController(_ c: UIImagePickerController, context: Context) {}
}

/// 系统的文稿扫描,每一页存成一张图片。
struct ScanView: UIViewControllerRepresentable {
    static var available: Bool { VNDocumentCameraViewController.isSupported }
    var done: ([Data]) -> Void
    @Environment(\.dismiss) private var dismiss
    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let owner: ScanView
        init(_ o: ScanView) { owner = o }
        func documentCameraViewController(_ c: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            owner.done((0..<scan.pageCount).compactMap { scan.imageOfPage(at: $0).jpegData(compressionQuality: 0.8) })
            owner.dismiss()
        }
        func documentCameraViewControllerDidCancel(_ c: VNDocumentCameraViewController) { owner.dismiss() }
        func documentCameraViewController(_ c: VNDocumentCameraViewController, didFailWithError e: any Error) { owner.dismiss() }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let c = VNDocumentCameraViewController()
        c.delegate = context.coordinator
        return c
    }
    func updateUIViewController(_ c: VNDocumentCameraViewController, context: Context) {}
}

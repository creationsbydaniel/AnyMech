import SwiftUI
import UIKit

/// The camera, wrapped for SwiftUI — "Take Photo" next to
/// "Choose from Library", the same pattern as the Fox's Den.
/// A photo is a first-class door in this app (Brain Code §3):
/// the picture is what the brain answers from.
struct CameraPicker: UIViewControllerRepresentable {
    let onCapture: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController,
                                context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onCapture: onCapture, dismiss: { dismiss() })
    }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate,
                             UINavigationControllerDelegate {
        let onCapture: (UIImage) -> Void
        let dismiss: () -> Void

        init(onCapture: @escaping (UIImage) -> Void,
             dismiss: @escaping () -> Void) {
            self.onCapture = onCapture
            self.dismiss = dismiss
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage {
                onCapture(image)
            }
            dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            dismiss()
        }
    }
}

/// One staged photo: the JPEG that will go to the middleman
/// plus the image itself for the staging-bar thumbnail.
struct StagedPhoto: Identifiable {
    let id = UUID()
    let jpeg: Data
    let image: UIImage
}

/// Downscale to at most 1024px on the long edge and re-encode
/// as JPEG — plenty for the brain's eyes, kind to the upload.
/// (Same treatment as the Fox's photo flow.)
///
/// Field Find 13 (2026-11-25): the renderer MUST be pinned
/// to scale 1 — the default format renders at the phone's
/// screen scale (3x), so this "1024px" resize really came
/// out ~3072px and photos bounced off the server's door.
enum PhotoPrep {
    static func jpegForUpload(_ image: UIImage) -> Data? {
        let maxEdge: CGFloat = 1024
        let longest = max(image.size.width, image.size.height)
        var upload = image
        if longest > maxEdge {
            let scale = maxEdge / longest
            let size = CGSize(width: image.size.width * scale,
                              height: image.size.height * scale)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let renderer = UIGraphicsImageRenderer(size: size,
                                                   format: format)
            upload = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
        }
        return upload.jpegData(compressionQuality: 0.8)
    }
}

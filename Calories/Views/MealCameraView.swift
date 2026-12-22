import PhotosUI
import SwiftUI
import UIKit

struct MealCameraView: UIViewControllerRepresentable {
    @MainActor
    static func present(_ isPresented: Binding<Bool>) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            isPresented.wrappedValue = true
        }
    }

    let onResult: (UIImage?, Date) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let controller = UIImagePickerController()
        controller.sourceType = .camera
        controller.cameraCaptureMode = .photo
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onResult: onResult) }

    @MainActor
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onResult: (UIImage?, Date) -> Void

        init(onResult: @escaping (UIImage?, Date) -> Void) { self.onResult = onResult }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onResult(nil, .now) }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            let date = Date.now
            onResult(info[.originalImage] as? UIImage, date)
        }
    }
}

struct PendingMealPhoto: Identifiable {
    let id = UUID()
    let prepare: @MainActor () async throws -> MealDraftPhoto
}

struct MealPhotoPicker: ViewModifier {
    @Binding var library: Bool
    @Binding var camera: Bool
    let onPhoto: (PendingMealPhoto) -> Void
    @State private var selection: PhotosPickerItem?
    @State private var capture: (UIImage, Date)?

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: $library, selection: $selection,
                          matching: .images, preferredItemEncoding: .compatible)
            .onChange(of: selection) { _, _ in importSelection() }
            .onChange(of: library) { _, _ in importSelection() }
            .fullScreenCover(isPresented: $camera, onDismiss: {
                guard let capture else { return }
                self.capture = nil
                let (image, date) = capture
                onPhoto(PendingMealPhoto {
                    let encoded = await Task.detached(priority: .userInitiated) {
                        image.jpegData(compressionQuality: 0.9)
                    }.value
                    try Task.checkCancellation()
                    guard let encoded else { throw MealImportError.invalid("Couldn’t prepare the photo.") }
                    return try await MealDraftPhoto.prepare(encoded, takenAt: date)
                })
            }) {
                MealCameraView { image, date in
                    if let image { capture = (image, date) }
                    camera = false
                }
                .ignoresSafeArea()
            }
    }

    private func importSelection() {
        guard !library, let item = selection else { return }
        selection = nil
        onPhoto(PendingMealPhoto {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                throw MealImportError.invalid("Couldn’t load the photo. Please try again.")
            }
            try Task.checkCancellation()
            return try await MealDraftPhoto.prepare(data, takenAt: .now)
        })
    }
}

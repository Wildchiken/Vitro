import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Composer Surface & Chips

struct ComposerSurfaceModifier: ViewModifier {
    var isFocused: Bool

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: DSRadius.composer, style: .continuous)
        if !reduceTransparency, #available(iOS 26, *) {
            content
                .floatingGlass(in: shape, tint: isFocused ? Color.brand.opacity(0.05) : nil)
        } else {
            content
                .floatingGlass(in: shape)
                .overlay(shape.stroke(isFocused ? Color.brand.opacity(0.35) : Color.clear, lineWidth: 1))
        }
    }
}

/// Composer's trailing button: filled (`.borderedProminent`) for send / voice / stop, plain bordered while
/// a recording is transcribing. Non-glass because it sits on the glass composer card.
struct ComposerPrimaryButtonStyle: ViewModifier {
    var prominent: Bool

    func body(content: Content) -> some View {
        if prominent {
            content.buttonStyle(.borderedProminent)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

/// DeepThink / Search switch: a system `Toggle` in button style (capsule), tinted when on.
struct CapabilityChip: View {
    var title: String
    var systemImage: String
    var isOn: Bool
    var action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Toggle(isOn: Binding(get: { isOn }, set: { _ in action() })) {
            // At accessibility sizes both labels can't fit one row; keep the icon (VoiceOver reads the title).
            if dynamicTypeSize.isAccessibilitySize {
                Image(systemName: systemImage)
            } else {
                Label(title, systemImage: systemImage)
            }
        }
        .toggleStyle(.button)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .font(.subheadline.weight(.medium))
        .lineLimit(1)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        // Off reads as plain secondary text, on as the tinted filled capsule.
        .tint(isOn ? Color.brand : Color.secondaryText)
        .accessibilityLabel(title)
    }
}

/// UIImagePickerController wrapper for taking a photo.
struct CameraPicker: UIViewControllerRepresentable {
    var onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onImage(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

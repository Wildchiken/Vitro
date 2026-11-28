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

/// Toggle chip for DeepThink / Search: tinted when on, quiet outline when off.
struct CapabilityChip: View {
    var title: String
    var systemImage: String
    var isOn: Bool
    var action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: action) {
            // At accessibility sizes both labels can't fit one row; keep the icon (VoiceOver reads the title).
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    Image(systemName: systemImage)
                } else {
                    Label(title, systemImage: systemImage)
                }
            }
                .font(.subheadline.weight(.medium))
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                .lineLimit(1)
                .foregroundStyle(isOn ? Color.brandText : Color.secondaryText)
                .padding(.horizontal, 12)
                .frame(minHeight: 32)
                .background(isOn ? Color.toggleOnFill : Color.clear, in: Capsule())
                .overlay(Capsule().stroke(isOn ? Color.clear : Color.hairline, lineWidth: 0.75))
                .contentShape(Capsule())
        }
        .buttonStyle(TactileScaleButtonStyle(scale: 0.96))
        .hoverEffect(.highlight)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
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

import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Composer Surface & Chips

struct ComposerSurfaceModifier: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: DSRadius.composer, style: .continuous)
        content.floatingGlass(in: shape)
    }
}

/// DeepThink / Search switch: symbol and title in a capsule. Both states keep the same capsule so the row
/// never shifts: off is outlined with primary text, on is a soft brand fill with brand text.
struct CapabilityChip: View {
    var title: String
    /// At accessibility text sizes only the symbol stays, where two labels don't fit one row.
    var systemImage: String
    var isOn: Bool
    var action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                // One box for every symbol, so icon-only chips keep the same size.
                Image(systemName: systemImage)
                    .frame(minWidth: 20, minHeight: 20)
                if !dynamicTypeSize.isAccessibilitySize {
                    Text(title)
                }
            }
            .font(.subheadline.weight(.medium))
            .lineLimit(1)
        }
        .buttonStyle(ComposerChipButtonStyle(isOn: isOn))
        // Past this the symbols would outgrow the round buttons beside them.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityValue(isOn ? tr("a11yOn") : tr("a11yOff"))
    }
}

struct ComposerChipButtonStyle: ButtonStyle {
    var isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isOn ? Color.brand : Color.primaryText)
            .padding(.horizontal, 12)
            .frame(minHeight: 34)
            .background(Capsule().fill(isOn ? Color.brand.opacity(0.12) : Color.clear))
            .overlay(Capsule().strokeBorder(isOn ? Color.brand.opacity(0.35) : Color.hairline, lineWidth: 1))
            .contentShape(Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(reduceMotion ? nil : DSMotion.quickSpring, value: configuration.isPressed)
            // 44 pt tall hit area around the 34 pt capsule.
            .padding(.vertical, 5)
            .contentShape(Rectangle())
    }
}

/// Round buttons inside the composer card: `+` is an outlined circle, the trailing button (voice, send,
/// stop) is always filled, so the main action has one fixed place and shape.
struct ComposerCircleButtonStyle: ButtonStyle {
    var diameter: CGFloat
    var fill: Color? = nil
    var glyph: Color = Color.primaryText
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(glyph)
            .frame(width: diameter, height: diameter)
            .background(Circle().fill(fill ?? (configuration.isPressed ? Color.subtleFill : Color.clear)))
            .overlay(Circle().strokeBorder(fill == nil ? Color.hairline : Color.clear, lineWidth: 1))
            .contentShape(Circle())
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.35)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1)
            .animation(reduceMotion ? nil : DSMotion.quickSpring, value: configuration.isPressed)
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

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
    /// Draws an iridescent pearl instead of `fill` (the stop button while a reply streams).
    var pearl: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(glyph)
            .frame(width: diameter, height: diameter)
            .background {
                ZStack {
                    Circle().fill(fill ?? (configuration.isPressed ? Color.subtleFill : Color.clear))
                    // Only while shown, so its timeline does not run behind the other buttons.
                    if pearl {
                        IridescentPearl()
                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                    }
                }
            }
            .overlay(Circle().strokeBorder(fill == nil && !pearl ? Color.hairline : Color.clear, lineWidth: 1))
            .contentShape(Circle())
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.35)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1)
            .animation(reduceMotion ? nil : DSMotion.quickSpring, value: configuration.isPressed)
    }
}

/// A soft pastel pearl whose colours drift slowly around it, with a fixed highlight, so it reads as
/// "working" without spinning. Still when Reduce Motion is on.
struct IridescentPearl: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    /// Periwinkle, sky, lilac, aqua, rose-lilac: pearl tones around the brand blue.
    private static let colors: [Color] = [0xD5DCFF, 0xCDE4FA, 0xE3D8FA, 0xD2EEF1, 0xEEDDF5].map { value in
        Color(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    var body: some View {
        if reduceMotion {
            pearl(at: 0)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                pearl(at: context.date.timeIntervalSinceReferenceDate)
            }
        }
    }

    private func pearl(at time: Double) -> some View {
        // One turn every 9 s; a second, counter-turning layer every 13 s makes the colours mix and drift.
        let turn = Angle.degrees((time / 9).truncatingRemainder(dividingBy: 1) * 360)
        let counter = Angle.degrees(-(time / 13).truncatingRemainder(dividingBy: 1) * 360)
        let wobble = CGFloat(sin(time * 0.7)) * 0.08
        return GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            ZStack {
                Circle().fill(AngularGradient(colors: Self.colors + [Self.colors[0]], center: .center, angle: turn))
                Circle()
                    .fill(AngularGradient(
                        colors: Self.colors.reversed() + [Self.colors[Self.colors.count - 1]],
                        center: UnitPoint(x: 0.5 + wobble, y: 0.5 - wobble),
                        angle: counter
                    ))
                    .opacity(0.55)
                    .blendMode(.softLight)
                // Lit from the top left, shaded toward the bottom right.
                Circle().fill(RadialGradient(
                    colors: [Color.white.opacity(0.85), Color.white.opacity(0)],
                    center: UnitPoint(x: 0.32, y: 0.26),
                    startRadius: 0,
                    endRadius: side * 0.42
                ))
                Circle().fill(RadialGradient(
                    colors: [Color.clear, Color.black.opacity(0.10)],
                    center: UnitPoint(x: 0.4, y: 0.35),
                    startRadius: side * 0.3,
                    endRadius: side * 0.62
                ))
            }
            .blur(radius: side * 0.035)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.35 : 0.9), lineWidth: 0.75))
            .shadow(color: Color.brand.opacity(colorScheme == .dark ? 0.4 : 0.22), radius: 5, y: 1)
        }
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

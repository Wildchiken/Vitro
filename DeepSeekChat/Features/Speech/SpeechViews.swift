import SwiftUI

/// Live recording spectrum (port of Spectrum.tsx): 2 pt bars with 3 pt gaps, 5 pt at rest and up to
/// 36 pt, low → high frequencies from left to right. The bar count follows the available width
/// (max 60); `levels` (0...1 per band) are interpolated across the bars.
struct VoiceSpectrumView: View {
    private static let barWidth: CGFloat = 2
    private static let barGap: CGFloat = 3
    private static let barMin: CGFloat = 5
    private static let barMax: CGFloat = 36
    private static let maxBars = 60

    private let levels: [Float]

    init(levels: [Float]) {
        self.levels = levels
    }

    var body: some View {
        Canvas { context, size in
            let fit = Int((size.width + Self.barGap) / (Self.barWidth + Self.barGap))
            let count = min(Self.maxBars, fit)
            guard count > 0 else { return }
            let total = CGFloat(count) * Self.barWidth + CGFloat(count - 1) * Self.barGap
            var x = (size.width - total) / 2
            let barMax = min(Self.barMax, size.height)
            let barMin = min(Self.barMin, barMax)
            let shading = GraphicsContext.Shading.color(Color.brand)
            for index in 0..<count {
                let level = CGFloat(Self.sample(levels, at: index, of: count))
                let height = barMin + (barMax - barMin) * level
                let rect = CGRect(x: x, y: (size.height - height) / 2, width: Self.barWidth, height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: Self.barWidth / 2), with: shading)
                x += Self.barWidth + Self.barGap
            }
        }
        .frame(height: Self.barMax)
        .frame(maxWidth: .infinity)
        .opacity(0.7)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Linear interpolation of the band levels at bar `index` of `count`.
    private static func sample(_ levels: [Float], at index: Int, of count: Int) -> Float {
        guard !levels.isEmpty else { return 0 }
        guard levels.count > 1, count > 1 else { return clamp(levels[0]) }
        let position = Float(index) * Float(levels.count - 1) / Float(count - 1)
        let base = min(levels.count - 2, Int(position))
        let weight = position - Float(base)
        return clamp(levels[base] * (1 - weight) + levels[base + 1] * weight)
    }

    private static func clamp(_ value: Float) -> Float {
        value.isFinite ? min(1, max(0, value)) : 0
    }
}

/// Animated bars on the read-aloud button (port of ReadingBars.tsx), 16×16 pt, 4 bars.
/// - loading: short grey bars with a shimmer sweeping left → right.
/// - playing: accent-colored wave (14 ↔ 4 pt, 1.6 s, each bar 0.4 s behind its left neighbour).
/// Reduce Motion shows a static frame.
struct ReadingBarsView: View {
    var mode: ReadAloudController.Status

    init(mode: ReadAloudController.Status = .playing) {
        self.mode = mode
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var settle: CGFloat = 1

    private static let barXs: [CGFloat] = [1, 5, 9, 13]
    /// Phase lead of each bar (SMIL `begin` = 0, -1.2, -0.8, -0.4 s).
    private static let phaseLeads: [Double] = [0, 1.2, 0.8, 0.4]
    private static let staticPlayingHeights: [CGFloat] = [7, 14, 4, 10]
    private static let wavePeriod = 1.6
    private static let sweepPeriod = 1.5

    /// Paused shows the bars still, in the playing colour.
    private var playing: Bool { mode == .playing || mode == .paused }

    var body: some View {
        Group {
            if reduceMotion || mode == .paused {
                Canvas { context, _ in draw(context, time: nil) }
            } else {
                TimelineView(.animation) { timeline in
                    Canvas { context, _ in
                        draw(context, time: timeline.date.timeIntervalSinceReferenceDate)
                    }
                }
            }
        }
        .frame(width: 16, height: 16)
        .scaleEffect(x: 1, y: settle, anchor: .center)
        .onAppear { if playing { runSettle() } }
        .onChange(of: playing) { _, isPlaying in
            if isPlaying { runSettle() }
        }
        .accessibilityHidden(true)
    }

    /// Short scale-in when switching to playing (`tts-settle`).
    private func runSettle() {
        guard !reduceMotion else { return }
        settle = 0.2857
        withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.15)) { settle = 1 }
    }

    private func draw(_ context: GraphicsContext, time: TimeInterval?) {
        let loadingFill = colorScheme == .dark
            ? Color(red: 0x5C / 255, green: 0x5F / 255, blue: 0x66 / 255)
            : Color(red: 0xC9 / 255, green: 0xCC / 255, blue: 0xD1 / 255)
        for (index, x) in Self.barXs.enumerated() {
            let height: CGFloat
            if playing {
                if let time {
                    height = Self.waveHeight(phase: (time + Self.phaseLeads[index]).truncatingRemainder(dividingBy: Self.wavePeriod) / Self.wavePeriod)
                } else {
                    height = Self.staticPlayingHeights[index]
                }
            } else {
                height = 4
            }
            let rect = CGRect(x: x, y: (16 - height) / 2, width: 2, height: height)
            let path = Path(roundedRect: rect, cornerRadius: 1)
            context.fill(path, with: .color(playing ? Color.brand : loadingFill))
            if !playing, let time {
                let progress = time.truncatingRemainder(dividingBy: Self.sweepPeriod) / Self.sweepPeriod
                let opacity = Self.sweepOpacity(bar: index, progress: progress)
                if opacity > 0.001 {
                    context.fill(path, with: .color(.black.opacity(opacity)))
                }
            }
        }
    }

    /// 14 → 4 → 14 with ease-in-out on each half.
    private static func waveHeight(phase: Double) -> CGFloat {
        let value: Double
        if phase < 0.5 {
            value = 14 - 10 * easeInOut(phase / 0.5)
        } else {
            value = 4 + 10 * easeInOut((phase - 0.5) / 0.5)
        }
        return CGFloat(value)
    }

    /// Gaussian shimmer peaking (0.4) on each bar in turn (`tts-sweep-1…4` keyframes).
    private static func sweepOpacity(bar: Int, progress: Double) -> Double {
        let distance = progress - Double(bar) / 3
        let sigma = 0.129
        return 0.4 * exp(-(distance * distance) / (2 * sigma * sigma))
    }

    /// cubic-bezier(0.42, 0, 0.58, 1).
    private static func easeInOut(_ x: Double) -> Double {
        let x = min(1, max(0, x))
        // Solve bezierX(t) = x with Newton iterations, then evaluate bezierY(t).
        let x1 = 0.42, x2 = 0.58
        func bezier(_ t: Double, _ p1: Double, _ p2: Double) -> Double {
            let u = 1 - t
            return 3 * u * u * t * p1 + 3 * u * t * t * p2 + t * t * t
        }
        func derivative(_ t: Double, _ p1: Double, _ p2: Double) -> Double {
            let u = 1 - t
            return 3 * u * u * p1 + 6 * u * t * (p2 - p1) + 3 * t * t * (1 - p2)
        }
        var t = x
        for _ in 0..<6 {
            let slope = derivative(t, x1, x2)
            if abs(slope) < 1e-6 { break }
            t -= (bezier(t, x1, x2) - x) / slope
            t = min(1, max(0, t))
        }
        return bezier(t, 0, 1)
    }
}

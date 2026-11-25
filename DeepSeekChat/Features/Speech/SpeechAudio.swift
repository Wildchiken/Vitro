import Accelerate
import Foundation

/// Pure audio helpers shared by voice input and read-aloud (no AVFoundation, unit-testable on macOS).
enum SpeechAudio {
    /// ASR input: mono 16-bit PCM at 16 kHz (`SAMPLE_RATE` in recorder.ts).
    static let recordSampleRate = 16_000
    /// ASR single-request limit (`MAX_SECONDS`).
    static let maxRecordSeconds = 120
    static let maxRecordSamples = maxRecordSeconds * recordSampleRate

    /// Float sample → Int16 exactly like recorder.ts `encodeWav` (asymmetric scale, truncation).
    @inline(__always)
    static func int16(_ sample: Float) -> Int16 {
        guard !sample.isNaN else { return 0 }
        let clamped = Swift.max(-1, Swift.min(1, sample))
        return clamped < 0 ? Int16(clamped * 32768) : Int16(clamped * 32767)
    }

    /// WAV container (44-byte header, PCM, mono, 16-bit) — port of `encodeWav`.
    /// Samples beyond the 120 s limit are dropped.
    static func encodeWAV(_ samples: [Int16], sampleRate: Int = recordSampleRate) -> Data {
        let count = Swift.min(samples.count, maxRecordSamples)
        var data = Data(capacity: 44 + count * 2)
        func ascii(_ text: String) { data.append(contentsOf: Array(text.utf8)) }
        func u32(_ value: Int) { withUnsafeBytes(of: UInt32(value).littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ value: Int) { withUnsafeBytes(of: UInt16(value).littleEndian) { data.append(contentsOf: $0) } }
        ascii("RIFF")
        u32(36 + count * 2)
        ascii("WAVE")
        ascii("fmt ")
        u32(16)
        u16(1) // PCM
        u16(1) // mono
        u32(sampleRate)
        u32(sampleRate * 2)
        u16(2)
        u16(16)
        ascii("data")
        u32(count * 2)
        samples.withUnsafeBufferPointer { buffer in
            let slice = UnsafeBufferPointer(rebasing: buffer[0..<count])
            if Int16(1).littleEndian == 1 {
                data.append(UnsafeBufferPointer(start: UnsafeRawPointer(slice.baseAddress)?
                    .assumingMemoryBound(to: UInt8.self), count: count * 2))
            } else {
                for sample in slice { withUnsafeBytes(of: sample.littleEndian) { data.append(contentsOf: $0) } }
            }
        }
        return data
    }
}

/// s16le PCM byte stream → Float32 samples; an odd trailing byte is carried to the next chunk
/// (`toFloat32` in readAloud.ts).
struct PCM16Decoder {
    private var carry: UInt8?

    mutating func decode(_ chunk: Data) -> [Float] {
        var bytes = [UInt8]()
        bytes.reserveCapacity(chunk.count + 1)
        if let carry { bytes.append(carry) }
        bytes.append(contentsOf: chunk)
        let count = bytes.count / 2
        carry = bytes.count % 2 == 1 ? bytes[bytes.count - 1] : nil
        guard count > 0 else { return [] }
        var samples = [Float](repeating: 0, count: count)
        for index in 0..<count {
            let value = Int16(bitPattern: UInt16(bytes[index * 2]) | UInt16(bytes[index * 2 + 1]) << 8)
            samples[index] = Float(value) / 32768
        }
        return samples
    }
}

/// Live spectrum for the recording UI — port of Spectrum.tsx: voice band 100–4000 Hz split
/// logarithmically, peak dB per band, +4 dB/octave tilt, mapped from [-80, -25] dB to 0...1.
/// Uses a 512-point FFT with a Blackman window and 1/N magnitude scaling like Web Audio's AnalyserNode.
final class SpectrumAnalyzer {
    static let fftSize = 512
    private static let freqLow: Float = 100
    private static let freqHigh: Float = 4000
    private static let dbFloor: Float = -80
    private static let dbCeil: Float = -25
    private static let tiltPerOctave: Float = 4

    let bandCount: Int
    private let log2n: vDSP_Length = 9
    private let setup: FFTSetup
    private let window: [Float]
    private let ranges: [(from: Int, to: Int, center: Float)]
    private let tilts: [Float]
    private var windowed: [Float]
    private var real: [Float]
    private var imag: [Float]
    private var decibels: [Float]

    init(bandCount: Int, sampleRate: Float = Float(SpeechAudio.recordSampleRate)) {
        let size = Self.fftSize
        let half = size / 2
        self.bandCount = bandCount
        setup = vDSP_create_fftsetup(9, FFTRadix(kFFTRadix2))!
        // Web Audio Blackman window (alpha 0.16).
        window = (0..<size).map { index in
            let x = 2 * Float.pi * Float(index) / Float(size)
            return 0.42 - 0.5 * cos(x) + 0.08 * cos(2 * x)
        }
        let binWidth = sampleRate / Float(size)
        let ratio = Self.freqHigh / Self.freqLow
        ranges = (0..<bandCount).map { index in
            let low = Self.freqLow * pow(ratio, Float(index) / Float(bandCount))
            let high = Self.freqLow * pow(ratio, Float(index + 1) / Float(bandCount))
            let from = min(half - 1, Int((low / binWidth).rounded(.down)))
            let to = min(half, max(from + 1, Int((high / binWidth).rounded(.up))))
            return (from, to, (low * high).squareRoot() / binWidth)
        }
        tilts = (0..<bandCount).map { index in
            Self.tiltPerOctave * log2(ratio) * (Float(index) / Float(bandCount))
        }
        windowed = [Float](repeating: 0, count: size)
        real = [Float](repeating: 0, count: half)
        imag = [Float](repeating: 0, count: half)
        decibels = [Float](repeating: Self.dbFloor, count: half)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// Band targets (0...1) for one frame of exactly `fftSize` samples.
    func bandLevels(_ frame: UnsafeBufferPointer<Float>) -> [Float] {
        let size = Self.fftSize
        let half = size / 2
        precondition(frame.count >= size)
        vDSP_vmul(frame.baseAddress!, 1, window, 1, &windowed, 1, vDSP_Length(size))
        real.withUnsafeMutableBufferPointer { realBuffer in
            imag.withUnsafeMutableBufferPointer { imagBuffer in
                var split = DSPSplitComplex(realp: realBuffer.baseAddress!, imagp: imagBuffer.baseAddress!)
                windowed.withUnsafeBufferPointer { input in
                    input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
            }
        }
        // vDSP's real FFT is scaled by 2; Web Audio scales the DFT by 1/N.
        let scale = 1 / (2 * Float(size))
        for bin in 0..<half {
            let magnitude: Float
            if bin == 0 {
                magnitude = abs(real[0]) * scale
            } else {
                magnitude = (real[bin] * real[bin] + imag[bin] * imag[bin]).squareRoot() * scale
            }
            decibels[bin] = 20 * log10(max(magnitude, 1e-12))
        }

        var levels = [Float](repeating: 0, count: bandCount)
        for index in 0..<bandCount {
            let range = ranges[index]
            var peak: Float
            if range.to - range.from <= 1 {
                // Narrower than a bin: interpolate between neighbours so low bars don't move in lockstep.
                let base = min(half - 2, Int(range.center.rounded(.down)))
                let weight = range.center - Float(base)
                peak = decibels[base] * (1 - weight) + decibels[base + 1] * weight
            } else {
                peak = -.infinity
                for bin in range.from..<range.to { peak = max(peak, decibels[bin]) }
            }
            let db = peak + tilts[index]
            levels[index] = min(1, max(0, (db - Self.dbFloor) / (Self.dbCeil - Self.dbFloor)))
        }
        return levels
    }

    /// Weighted average with neighbours to fill the gaps between harmonics.
    static func smoothNeighbors(_ targets: [Float]) -> [Float] {
        let count = targets.count
        guard count > 1 else { return targets }
        return (0..<count).map { index in
            let previous = targets[max(0, index - 1)]
            let next = targets[min(count - 1, index + 1)]
            return (previous + targets[index] * 2 + next) / 4
        }
    }

    /// Easing: rise almost instantly, fall a bit slower. The web coefficients (0.8 / 0.35) are per
    /// 60 Hz frame; `frames` scales them for other update rates (2 at 30 Hz).
    static func ease(_ levels: inout [Float], toward targets: [Float], frames: Float = 1) {
        if levels.count != targets.count {
            levels = [Float](repeating: 0, count: targets.count)
        }
        let rise = 1 - pow(1 - 0.8, frames)
        let fall = 1 - pow(1 - 0.35, frames)
        for index in levels.indices {
            let target = targets[index]
            levels[index] += (target - levels[index]) * (target > levels[index] ? rise : fall)
        }
    }
}

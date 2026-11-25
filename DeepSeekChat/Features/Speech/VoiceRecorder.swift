import AVFoundation

enum VoiceRecorderError: Error {
    case noDevice
    case setupFailed
}

/// Microphone capture → 16 kHz mono Int16 WAV (port of recorder.ts) plus live spectrum targets.
///
/// Threading: `start` / `stop` / `cancel` are called on the main thread; the input tap runs on an
/// audio thread and only touches lock-protected state. Callbacks are delivered on the main queue.
final class VoiceRecorder: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let outputFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: Double(SpeechAudio.recordSampleRate),
        channels: 1, interleaved: false
    )!
    private let onLimit: @MainActor @Sendable () -> Void
    private let onInterrupted: @MainActor @Sendable () -> Void

    // Main-thread state.
    private var observers: [NSObjectProtocol] = []
    private var released = false
    private var tapInstalled = false

    // Tap-thread state (only touched by the tap, or after it has been removed).
    private var converter: AVAudioConverter?
    private let analyzer: SpectrumAnalyzer
    private var pending: [Float] = []

    // Shared state, guarded by `lock`.
    private let lock = NSLock()
    private var samples: [Int16] = []
    private var limited = false
    private var targets: [Float]

    init(
        bandCount: Int,
        onLimit: @escaping @MainActor @Sendable () -> Void,
        onInterrupted: @escaping @MainActor @Sendable () -> Void
    ) {
        analyzer = SpectrumAnalyzer(bandCount: bandCount)
        targets = [Float](repeating: 0, count: bandCount)
        self.onLimit = onLimit
        self.onInterrupted = onInterrupted
        samples.reserveCapacity(SpeechAudio.recordSampleRate * 10)
    }

    deinit {
        // Safety net; the controller always calls stop() or cancel().
        if !released {
            if tapInstalled { engine.inputNode.removeTap(onBus: 0) }
            engine.stop()
        }
    }

    /// Configures the audio session and starts capturing. Throws `VoiceRecorderError` or the
    /// underlying AVFoundation error; call `cancel()` afterwards to release everything.
    func start() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try? session.setPreferredSampleRate(48_000)
        try session.setActive(true)
        guard session.isInputAvailable else { throw VoiceRecorderError.noDevice }

        let input = engine.inputNode
        // Echo cancellation + noise suppression, like getUserMedia's constraints; optional.
        try? input.setVoiceProcessingEnabled(true)
        // Make sure the output side of the graph exists (needed by voice processing).
        _ = engine.mainMixerNode
        try installTap()
        engine.prepare()
        try engine.start()

        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: session, queue: .main
        ) { [weak self] notification in
            guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            MainActor.assumeIsolated { self?.interrupted() }
        })
        observers.append(center.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.configurationChanged() }
        })
    }

    /// Latest spectrum targets (0...1 per band, neighbour-smoothed).
    func currentTargets() -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        return targets
    }

    /// Stops capturing and returns the WAV, or `nil` when nothing was recorded.
    func stop() -> Data? {
        release()
        lock.lock()
        let recorded = samples
        lock.unlock()
        return recorded.isEmpty ? nil : SpeechAudio.encodeWAV(recorded)
    }

    /// Discards the recording and releases the microphone.
    func cancel() {
        release()
    }

    // MARK: Private

    private func installTap() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw VoiceRecorderError.noDevice }
        guard let converter = AVAudioConverter(from: format, to: outputFormat) else {
            throw VoiceRecorderError.setupFailed
        }
        converter.downmix = true
        self.converter = converter
        pending.removeAll(keepingCapacity: true)
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            self?.process(buffer)
        }
        tapInstalled = true
    }

    private func removeTap() {
        guard tapInstalled else { return }
        engine.inputNode.removeTap(onBus: 0)
        tapInstalled = false
    }

    private func release() {
        guard !released else { return }
        released = true
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        removeTap()
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    @MainActor private func interrupted() {
        guard !released else { return }
        onInterrupted()
    }

    /// Route / hardware format changed (e.g. headset plugged in): the engine has stopped.
    /// Re-tap with the new input format and continue; give up only if that fails.
    @MainActor private func configurationChanged() {
        guard !released, !engine.isRunning else { return }
        do {
            removeTap()
            try installTap()
            engine.prepare()
            try engine.start()
        } catch {
            onInterrupted()
        }
    }

    /// Audio thread.
    private func process(_ buffer: AVAudioPCMBuffer) {
        guard let converter, buffer.frameLength > 0 else { return }
        let ratio = outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return }
        var supplied = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, let channel = output.floatChannelData?[0], output.frameLength > 0 else { return }
        let frames = UnsafeBufferPointer(start: channel, count: Int(output.frameLength))

        var reachedLimit = false
        lock.lock()
        if !limited {
            let room = SpeechAudio.maxRecordSamples - samples.count
            for sample in frames.prefix(room) { samples.append(SpeechAudio.int16(sample)) }
            if samples.count >= SpeechAudio.maxRecordSamples {
                limited = true
                reachedLimit = true
            }
        }
        lock.unlock()
        if reachedLimit {
            let onLimit = self.onLimit
            Task { @MainActor in onLimit() }
        }

        updateSpectrum(frames)
    }

    /// Audio thread: peak of each band over every full 512-sample window in this buffer.
    private func updateSpectrum(_ frames: UnsafeBufferPointer<Float>) {
        pending.append(contentsOf: frames)
        let size = SpectrumAnalyzer.fftSize
        guard pending.count >= size else { return }
        var peak = [Float](repeating: 0, count: analyzer.bandCount)
        var offset = 0
        pending.withUnsafeBufferPointer { all in
            while all.count - offset >= size {
                let levels = analyzer.bandLevels(UnsafeBufferPointer(rebasing: all[offset..<(offset + size)]))
                for index in peak.indices { peak[index] = max(peak[index], levels[index]) }
                offset += size
            }
        }
        pending.removeFirst(offset)
        let smoothed = SpectrumAnalyzer.smoothNeighbors(peak)
        lock.lock()
        targets = smoothed
        lock.unlock()
    }
}

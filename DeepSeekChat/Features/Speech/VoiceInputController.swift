import AVFoundation
import Observation
import SwiftUI

/// One-shot voice input (port of useVoiceInput.ts): tap to record, tap again to stop and
/// transcribe; tapping while transcribing cancels. Recording stops by itself at 120 s (or when the
/// audio session is interrupted) and is still transcribed — that transcript is delivered through
/// `onAutoTranscript`, or to a caller awaiting `stopAndTranscribe()` at that moment.
@MainActor
@Observable
final class VoiceInputController {
    enum State: Equatable { case idle, recording, transcribing }

    /// Number of spectrum bands in `levels`.
    static let bandCount = 32

    var state: State = .idle
    /// Whole seconds recorded so far (only advances while recording).
    var elapsedSeconds = 0
    /// Normalized 0...1 bars for `VoiceSpectrumView`, updated ~30 fps while recording.
    var levels: [Float] = [Float](repeating: 0, count: VoiceInputController.bandCount)
    /// Last error to toast; the UI clears it.
    var error: LocalMessage?
    /// Informational toast, e.g. `voiceInputLimitReached`; the UI clears it.
    var notice: LocalMessage?
    /// Receives the transcript of a recording that stopped automatically (time limit / interruption)
    /// when nobody is awaiting `stopAndTranscribe()`. Not called for empty or failed transcriptions.
    @ObservationIgnored var onAutoTranscript: ((String) -> Void)?

    @ObservationIgnored private var client: any DeepSeekClientProtocol
    @ObservationIgnored private var settingsProvider: (() -> any SettingsProviding)?
    @ObservationIgnored private var readAloudProvider: (() -> any ReadAloudControlling)?
    @ObservationIgnored private var operation = 0
    @ObservationIgnored private var recorder: VoiceRecorder?
    @ObservationIgnored private var meterTask: Task<Void, Never>?
    @ObservationIgnored private var transcription: Task<String?, Never>?
    @ObservationIgnored private var transcriptionClaimed = false
    @ObservationIgnored private var startedAt = Date()

    private var settings: any SettingsProviding { settingsProvider?() ?? AppSettings.shared }
    private var readAloud: any ReadAloudControlling { readAloudProvider?() ?? ReadAloudController.shared }

    init(
        client: any DeepSeekClientProtocol = LiveDeepSeekClient(),
        settings: (any SettingsProviding)? = nil,
        readAloud: (any ReadAloudControlling)? = nil
    ) {
        self.client = client
        self.settingsProvider = settings.map { s in { s } }
        self.readAloudProvider = readAloud.map { r in { r } }
    }

    func configure(
        client: any DeepSeekClientProtocol,
        settings: any SettingsProviding,
        readAloud: any ReadAloudControlling
    ) {
        self.client = client
        self.settingsProvider = { settings }
        self.readAloudProvider = { readAloud }
    }

    /// Asks for microphone permission, configures the audio session and starts recording.
    func start() async {
        guard state == .idle else { return }
        operation += 1
        let current = operation
        state = .recording
        elapsedSeconds = 0
        resetLevels()
        // Recording and read-aloud share the audio session.
        readAloud.stop()

        let granted = await Self.requestPermission()
        // Cancelled (or restarted) while the permission prompt was showing.
        guard current == operation else { return }
        guard granted else {
            fail(LocalMessage("voiceInputPermissionDenied"))
            return
        }

        let recorder = VoiceRecorder(
            bandCount: Self.bandCount,
            onLimit: { [weak self] in self?.recordingStoppedAutomatically(current, limit: true) },
            onInterrupted: { [weak self] in self?.recordingStoppedAutomatically(current, limit: false) }
        )
        do {
            try recorder.start()
        } catch {
            recorder.cancel()
            fail(Self.describeRecordingError(error))
            return
        }
        guard current == operation else {
            recorder.cancel()
            return
        }
        self.recorder = recorder
        startedAt = Date()
        startMeter(current)
    }

    /// Stops recording and transcribes. Returns the trimmed transcript, or `nil` when cancelled,
    /// empty (sets `voiceInputEmpty`) or failed (sets `error`). While an automatic transcription is
    /// in flight, this awaits and returns it instead.
    func stopAndTranscribe() async -> String? {
        switch state {
        case .idle:
            return nil
        case .transcribing:
            guard let transcription else { return nil }
            transcriptionClaimed = true
            return await transcription.value
        case .recording:
            guard let recorder else {
                // Still waiting for the permission prompt: treat as cancel.
                cancel()
                return nil
            }
            let current = operation
            self.recorder = nil
            stopMeter()
            guard let audio = recorder.stop() else {
                // Nothing captured (like the web: silently back to idle).
                state = .idle
                return nil
            }
            transcriptionClaimed = true
            return await transcribe(audio, operation: current).value
        }
    }

    /// Cancels recording (discarding audio) or an in-flight transcription.
    func cancel() {
        operation += 1
        recorder?.cancel()
        recorder = nil
        stopMeter()
        transcription?.cancel()
        transcription = nil
        state = .idle
        resetLevels()
    }

    // MARK: Private

    private func fail(_ message: LocalMessage) {
        state = .idle
        resetLevels()
        error = message
    }

    private func resetLevels() {
        levels = [Float](repeating: 0, count: Self.bandCount)
    }

    private func startMeter(_ current: Int) {
        meterTask?.cancel()
        meterTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard let self, current == self.operation, let recorder = self.recorder else { return }
                var next = self.levels
                SpectrumAnalyzer.ease(&next, toward: recorder.currentTargets(), frames: 2)
                self.levels = next
                let seconds = Int(Date().timeIntervalSince(self.startedAt))
                if seconds != self.elapsedSeconds { self.elapsedSeconds = seconds }
            }
        }
    }

    private func stopMeter() {
        meterTask?.cancel()
        meterTask = nil
    }

    /// 120 s limit reached, or the session was interrupted: stop and still transcribe.
    private func recordingStoppedAutomatically(_ current: Int, limit: Bool) {
        guard current == operation, state == .recording, let recorder else { return }
        if limit { notice = LocalMessage("voiceInputLimitReached") }
        self.recorder = nil
        stopMeter()
        guard let audio = recorder.stop() else {
            state = .idle
            resetLevels()
            return
        }
        transcriptionClaimed = false
        let task = transcribe(audio, operation: current)
        Task { [weak self] in
            let text = await task.value
            guard let self, !self.transcriptionClaimed, let text else { return }
            self.onAutoTranscript?(text)
        }
    }

    private func transcribe(_ audio: Data, operation current: Int) -> Task<String?, Never> {
        state = .transcribing
        resetLevels()
        let config = settings.apiConfig
        let client = client
        let task = Task<String?, Never> { [weak self] in
            var result: String?
            var failure: LocalMessage?
            do {
                let text = try await client.transcribe(config, audio: audio, filename: "recording.wav", mimeType: "audio/wav")
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if Task.isCancelled {
                    result = nil
                } else if trimmed.isEmpty {
                    failure = LocalMessage("voiceInputEmpty")
                } else {
                    result = trimmed
                }
            } catch {
                if !(error is CancellationError) && !Task.isCancelled {
                    failure = Self.describeTranscriptionError(error)
                }
            }
            guard let self, current == self.operation else { return nil }
            self.transcription = nil
            self.state = .idle
            if let failure { self.error = failure }
            return result
        }
        transcription = task
        return task
    }

    private static func requestPermission() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .denied: return false
        default: return await AVAudioApplication.requestRecordPermission()
        }
    }

    /// `describeRecordingError` for iOS (permission is checked before starting).
    private static func describeRecordingError(_ error: Error) -> LocalMessage {
        if case VoiceRecorderError.noDevice = error { return LocalMessage("voiceInputNoDevice") }
        if AVAudioApplication.shared.recordPermission == .denied {
            return LocalMessage("voiceInputPermissionDenied")
        }
        return LocalMessage("voiceInputFailed")
    }

    private static func describeTranscriptionError(_ error: Error) -> LocalMessage {
        switch APIErrorCondition.classify(error) {
        case .tooLarge: LocalMessage("voiceInputTooLong")
        case .unauthorized: LocalMessage("apiKeyInvalidRetry")
        case .insufficientBalance: LocalMessage("insufficientBalance")
        case .rateLimited: LocalMessage("rateLimited")
        default: LocalMessage("voiceInputFailed")
        }
    }
}

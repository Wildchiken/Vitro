import AVFoundation
import MediaPlayer
import Observation
import SwiftUI

/// Read aloud (port of readAloud.ts): one reply at a time. Streams raw TTS PCM and schedules it on
/// an `AVAudioPlayerNode` as it arrives, so audio starts with the first chunk.
/// Status: loading (requested, silent) → playing ⇄ paused → idle when the last buffer has played.
/// Keeps reading in the background and on the lock screen, where the system's Now Playing controls pause,
/// resume and stop it.
@MainActor
@Observable
final class ReadAloudController: ReadAloudControlling {

    enum Status { case idle, loading, playing, paused }

    /// Reply currently being read.
    private(set) var messageId: String?
    private(set) var status: Status = .idle
    /// Last error to toast; the UI clears it.
    var error: LocalMessage?
    /// Letters and digits of the sentence being read (see `ReadAlong`), for highlighting it in the reply.
    private(set) var spokenKey: String?

    @ObservationIgnored private let client: any DeepSeekClientProtocol
    @ObservationIgnored private let settings: any SettingsProviding
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var player: PCMStreamPlayer?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var follower: Task<Void, Never>?
    @ObservationIgnored private var pauses = PauseDetector(sampleRate: DeepSeekAPI.ttsSampleRate)
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var remoteTargets: [Any] = []
    /// Shown on the lock screen while reading.
    @ObservationIgnored private var nowPlayingTitle = ""

    /// Extra buffering before the first chunk to absorb network jitter (`START_DELAY`).
    private static let startDelay: TimeInterval = 0.1

    init(client: any DeepSeekClientProtocol, settings: any SettingsProviding) {
        self.client = client
        self.settings = settings
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: session, queue: .main
        ) { [weak self] notification in
            guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            // A call or an alarm: pause, so reading can go on from the lock screen afterwards.
            Task { @MainActor [weak self] in self?.pause() }
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: session, queue: .main
        ) { [weak self] notification in
            // Headphones unplugged / Bluetooth gone: pause rather than blast from the speaker.
            guard let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
            Task { @MainActor [weak self] in self?.pause() }
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.stop() }
        })
    }

    /// Starts reading a reply; calling it again for the reply being read stops it, or resumes it if paused.
    func toggle(messageId: String, text: String) {
        let reading = self.messageId
        if reading == messageId, status == .paused {
            resume()
            return
        }
        stop()
        guard reading != messageId else { return }

        generation += 1
        let current = generation
        self.messageId = messageId
        status = .loading
        // The voice is read when reading starts; a change in settings applies next time.
        let config = settings.voiceAPIConfig
        let voice = settings.ttsVoice
        let client = client

        let player: PCMStreamPlayer
        do {
            player = try PCMStreamPlayer(sampleRate: DeepSeekAPI.ttsSampleRate) { [weak self] in
                self?.engineStopped(current)
            }
        } catch {
            finish(current)
            self.error = LocalMessage("ttsFailed")
            return
        }
        self.player = player
        pauses = PauseDetector(sampleRate: DeepSeekAPI.ttsSampleRate)
        follow(ReadAlongTimeline(text: text), player: player, generation: current)
        nowPlayingTitle = Self.nowPlayingTitle(for: text)
        installRemoteCommands()
        updateNowPlaying()

        task = Task { [weak self] in
            var decoder = PCM16Decoder()
            do {
                for try await chunk in client.synthesize(config, text: text, voice: voice) {
                    guard let self, current == self.generation else { return }
                    let samples = decoder.decode(chunk)
                    guard !samples.isEmpty else { continue }
                    self.pauses.append(samples)
                    player.schedule(samples, startDelay: Self.startDelay)
                    if self.status == .loading {
                        self.status = .playing
                        self.updateNowPlaying()
                    }
                }
                guard let self, current == self.generation, !Task.isCancelled else { return }
                player.finishScheduling { [weak self] in
                    self?.finish(current)
                }
            } catch {
                guard let self, current == self.generation, !Task.isCancelled,
                      !(error is CancellationError) else { return }
                self.finish(current)
                self.error = Self.describeError(error)
            }
        }
    }

    /// Stops the current reading (send, stop generating, switching chats, recording...).
    func stop() {
        guard messageId != nil || player != nil || task != nil else { return }
        finish(generation)
    }

    /// Holds the reading where it is; the rest keeps downloading.
    func pause() {
        guard status == .playing, let player else { return }
        player.pause()
        status = .paused
        updateNowPlaying()
    }

    func resume() {
        guard status == .paused, let player else { return }
        do {
            try player.resume()
            status = .playing
            updateNowPlaying()
        } catch {
            finish(generation)
            self.error = LocalMessage("ttsFailed")
        }
    }

    // MARK: Private

    /// Publishes the sentence being read whenever it changes.
    private func follow(_ timeline: ReadAlongTimeline, player: PCMStreamPlayer, generation current: Int) {
        guard !timeline.sentences.isEmpty else { return }
        follower = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(60))
                guard let self, current == self.generation else { return }
                guard self.status == .playing, let time = player.heardSeconds else { continue }
                let key = timeline.sentence(at: time, pauses: self.pauses.found).map { timeline.keys[$0] }
                if key != self.spokenKey { self.spokenKey = key }
            }
        }
    }

    private func finish(_ current: Int) {
        guard current == generation else { return }
        generation += 1
        task?.cancel()
        task = nil
        follower?.cancel()
        follower = nil
        spokenKey = nil
        player?.stop()
        player = nil
        messageId = nil
        status = .idle
        removeRemoteCommands()
    }

    // MARK: Lock screen

    /// The reply's first line, without Markdown marks, as the Now Playing title.
    static func nowPlayingTitle(for text: String) -> String {
        let line = ReadAlong.sentences(text).first ?? ""
        let plain = line
            .replacingOccurrences(of: #"[#*_`>|~\[\]]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return plain.count > 60 ? String(plain.prefix(60)) + "…" : plain
    }

    private func updateNowPlaying() {
        guard messageId != nil else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: nowPlayingTitle,
            MPMediaItemPropertyArtist: Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Vitro",
            MPNowPlayingInfoPropertyPlaybackRate: status == .playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let elapsed = player?.heardSeconds {
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func installRemoteCommands() {
        guard remoteTargets.isEmpty else { return }
        let center = MPRemoteCommandCenter.shared()
        remoteTargets = [
            center.playCommand.addTarget { [weak self] _ in
                MainActor.assumeIsolated { self?.resume() }
                return .success
            },
            center.pauseCommand.addTarget { [weak self] _ in
                MainActor.assumeIsolated { self?.pause() }
                return .success
            },
            center.togglePlayPauseCommand.addTarget { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.status == .paused { self.resume() } else { self.pause() }
                }
                return .success
            },
            center.stopCommand.addTarget { [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
                return .success
            },
        ]
        for command in [center.playCommand, center.pauseCommand, center.togglePlayPauseCommand, center.stopCommand] {
            command.isEnabled = true
        }
    }

    private func removeRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        let commands = [center.playCommand, center.pauseCommand, center.togglePlayPauseCommand, center.stopCommand]
        for target in remoteTargets {
            for command in commands { command.removeTarget(target) }
        }
        remoteTargets = []
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func engineStopped(_ current: Int) {
        guard current == generation else { return }
        finish(current)
    }

    /// `describeReadAloudError`.
    static func describeError(_ error: Error) -> LocalMessage {
        if let apiError = error as? APIError {
            if apiError.kind == .protocolError {
                return LocalMessage("speechRawMessage", ["message": apiError.message])
            }
            // 400: the server can't synthesize this text — distinct from other failures.
            if apiError.status == 400 { return LocalMessage("ttsUnavailable") }
        }
        switch APIErrorCondition.classify(error) {
        case .unauthorized: return LocalMessage("apiKeyInvalidRetry")
        case .insufficientBalance: return LocalMessage("insufficientBalance")
        case .rateLimited: return LocalMessage("rateLimited")
        default: return LocalMessage("ttsFailed")
        }
    }
}

/// Plays a stream of Float32 mono buffers through AVAudioEngine. Main-thread API; completion
/// callbacks from the audio thread are hopped to the main queue.
@MainActor
private final class PCMStreamPlayer {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format: AVAudioFormat
    private var scheduled = 0
    private var played = 0
    /// Lengths in samples of buffers scheduled and not yet played, oldest first.
    private var pendingLengths: [Int] = []
    private var playedSamples = 0
    /// When the clock last moved on: the last buffer finished (or playback was due to start), host seconds.
    private var clockMark: Double?
    /// While paused, how far into the playing buffer the clock had got.
    private var pausedInto: Double?
    private var started = false
    private var finished = false
    private var stopped = false
    private var onFinish: (@MainActor () -> Void)?
    private var configurationObserver: NSObjectProtocol?

    init(sampleRate: Double, onEngineStopped: @escaping @MainActor @Sendable () -> Void) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
            throw VoiceRecorderError.setupFailed
        }
        self.format = format
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio)
        try session.setActive(true)
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            throw error
        }
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.stopped, !self.engine.isRunning else { return }
                onEngineStopped()
            }
        }
    }

    /// Seconds of the voice heard so far, or nil before it starts. Counted from buffers played back, not
    /// the player's clock, which runs on through gaps when the network falls behind and would then run ahead
    /// of the voice for the rest of the reply. Between buffers it moves on with the time, at most the length
    /// of the buffer playing.
    var heardSeconds: Double? {
        guard started, !stopped, let clockMark else { return nil }
        let rate = format.sampleRate
        let current = Double(pendingLengths.first ?? 0) / rate
        let into = pausedInto ?? max(0, CACurrentMediaTime() - clockMark)
        guard into >= 0 else { return nil }
        return Double(playedSamples) / rate + min(into, current)
    }

    func pause() {
        guard started, !stopped, pausedInto == nil else { return }
        pausedInto = clockMark.map { max(0, CACurrentMediaTime() - $0) } ?? 0
        node.pause()
    }

    func resume() throws {
        guard !stopped, let into = pausedInto else { return }
        if !engine.isRunning { try engine.start() }
        node.play()
        clockMark = CACurrentMediaTime() - into
        pausedInto = nil
    }

    func schedule(_ samples: [Float], startDelay: TimeInterval) {
        guard !stopped,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            channel.update(from: source.baseAddress!, count: samples.count)
        }
        scheduled += 1
        // After a gap (nothing left to play), the voice picks up when this buffer arrives, not before.
        if started, pendingLengths.isEmpty, pausedInto == nil { clockMark = CACurrentMediaTime() }
        pendingLengths.append(samples.count)
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.bufferPlayed()
            }
        }
        if !started {
            started = true
            // Start slightly in the future so the next chunk has time to arrive.
            let start = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: startDelay))
            node.play(at: start)
            clockMark = CACurrentMediaTime() + startDelay + AVAudioSession.sharedInstance().outputLatency
        }
    }

    /// No more buffers will come; `completion` runs once everything scheduled has played.
    func finishScheduling(_ completion: @escaping @MainActor () -> Void) {
        guard !stopped else { return }
        finished = true
        onFinish = completion
        checkFinished()
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        onFinish = nil
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        node.stop()
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func bufferPlayed() {
        guard !stopped else { return }
        played += 1
        if !pendingLengths.isEmpty { playedSamples += pendingLengths.removeFirst() }
        if pausedInto == nil { clockMark = CACurrentMediaTime() }
        checkFinished()
    }

    private func checkFinished() {
        guard finished, played >= scheduled, let onFinish else { return }
        self.onFinish = nil
        onFinish()
    }
}

import AVFoundation
import Foundation
import MediaPlayer
import Observation

enum SentencePlayMode: String, CaseIterable, Sendable {
    case single
    case loop
    case continuous

    var title: String {
        switch self {
        case .single: return String(localized: "单句")
        case .loop: return String(localized: "循环")
        case .continuous: return String(localized: "连播")
        }
    }
}

@MainActor
@Observable
final class AudioEngine {
    enum SourceState: Equatable {
        case idle
        case ready(isOfflineLocal: Bool)
        case failed(String)
    }

    private var player: AVPlayer?
    private var timeObserverToken: Any?
    private var endObserver: NSObjectProtocol?
    private var loopPauseTask: Task<Void, Never>?

    private(set) var currentLesson: Lesson?
    @ObservationIgnored private var nowPlayingSubtitle = ""
    private(set) var sourceState: SourceState = .idle
    private(set) var isPlaying: Bool = false
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 60
    var playbackRate: Float = 1.0 {
        didSet {
            if isPlaying {
                player?.rate = playbackRate
            }
        }
    }

    // Sentence-scoped playback state (Dictation, Analysis, Recitation)
    private(set) var sentenceScoped: Bool = false
    var sentenceMode: SentencePlayMode = .single {
        didSet {
            if sentenceMode != oldValue { cancelLoopWait() }
        }
    }
    /// The learner's "current sentence", shared across stages.
    private(set) var focusedSentenceID: String?
    private var focusedRange: ClosedRange<Double>?
    private var playOnceOverride = false
    private var pendingPlay = false
    var loopPauseSeconds: Double = 1.4
    private(set) var currentSentenceLoopCount: Int = 0
    var onTrackCompletedPass: (() -> Void)?

    // British English single-word synthesizer for Stage 3 lexical inspection
    private let synthesizer = AVSpeechSynthesizer()

    init() {
        configureAudioSessionForPlayback()
    }

    // MARK: - Load & Play Lesson Audio

    /// Loads a lesson's audio from the library. `subtitle` shows on the lock screen.
    func prepareLesson(_ lesson: Lesson, audioURL: URL, subtitle: String = "", autoPlay: Bool = false) {
        if currentLesson?.id == lesson.id, case .ready = sourceState {
            if autoPlay && !isPlaying {
                play()
            }
            return
        }

        // A stage may already have focused (and asked to play) a sentence of this lesson
        // before the player finished loading; keep that request alive across the reset.
        let focusBelongsToLesson = focusedSentenceID?.hasPrefix(lesson.id + "-") ?? false
        let resumeRequested = pendingPlay && (focusBelongsToLesson || !sentenceScoped)

        stop()
        currentLesson = lesson
        duration = max(10, lesson.duration)
        currentTime = 0
        if !focusBelongsToLesson {
            focusedSentenceID = nil
            focusedRange = nil
            currentSentenceLoopCount = 0
        }
        pendingPlay = resumeRequested

        guard FileManager.default.fileExists(atPath: audioURL.path) else {
            sourceState = .failed(String(localized: "找不到这一课的音频文件，请重新导入。"))
            return
        }
        nowPlayingSubtitle = subtitle
        attachPlayer(url: audioURL, lesson: lesson, isOfflineLocal: true, autoPlay: autoPlay)
    }

    /// Picks up re-aligned timings or new notes for the lesson that is loaded.
    func refresh(_ lesson: Lesson) {
        guard currentLesson?.id == lesson.id else { return }
        currentLesson = lesson
    }

    private func attachPlayer(url: URL, lesson: Lesson, isOfflineLocal: Bool, autoPlay: Bool) {
        cleanupObservers()
        configureAudioSessionForPlayback()

        let item = AVPlayerItem(url: url)
        item.audioTimePitchAlgorithm = .timeDomain
        let avPlayer = AVPlayer(playerItem: item)
        self.player = avPlayer
        self.sourceState = .ready(isOfflineLocal: isOfflineLocal)
        updateNowPlayingInfo(lesson: lesson)

        let interval = CMTime(seconds: 0.05, preferredTimescale: 600)
        timeObserverToken = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let secs = time.seconds
                if secs.isFinite && secs >= 0 {
                    self.currentTime = secs
                    self.handlePlaybackTick(at: secs)
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.sentenceScoped, self.sentenceMode != .continuous, let range = self.focusedRange {
                    self.completeSentencePass(range: range)
                } else {
                    self.isPlaying = false
                    self.currentTime = 0
                    self.player?.seek(to: .zero)
                    self.onTrackCompletedPass?()
                }
            }
        }

        if autoPlay || pendingPlay {
            pendingPlay = false
            play()
        }
    }

    // MARK: - Sentence-Scoped Playback (Dictation · Analysis · Recitation)

    /// Called by the studio whenever the stage changes. Stops whatever the previous stage was doing.
    func configure(sentenceScoped: Bool, mode: SentencePlayMode) {
        pause()
        self.sentenceScoped = sentenceScoped
        self.sentenceMode = mode
        playOnceOverride = false
    }

    /// Plays one sentence. In `.single` it stops at the sentence end, in `.loop` it repeats after
    /// `loopPauseSeconds`, in `.continuous` it carries on and the focus follows the narration.
    /// `once: true` plays a single pass regardless of mode (e.g. right after checking a dictation).
    func playSentence(_ sentence: LessonSentence, once: Bool = false) {
        focus(sentence)
        seek(to: sentence.startTime)
        startPlayback(once: once)
    }

    func stepSentence(by delta: Int, in sentences: [LessonSentence]) {
        guard !sentences.isEmpty else { return }
        let current = sentences.firstIndex { $0.id == focusedSentenceID }
            ?? activeSentence(in: sentences).flatMap { s in sentences.firstIndex { $0.id == s.id } }
            ?? 0
        let target = min(max(0, current + delta), sentences.count - 1)
        playSentence(sentences[target])
    }

    /// While the learner is typing, hold the next loop repeat until they pause for a moment.
    func deferLoopReplay(by seconds: Double = 1.8) {
        guard loopPauseTask != nil, let range = focusedRange else { return }
        cancelLoopWait()
        scheduleLoopReplay(range: range, after: seconds, countsAsPass: false)
    }

    private func focus(_ sentence: LessonSentence) {
        if focusedSentenceID != sentence.id {
            currentSentenceLoopCount = 0
        }
        focusedSentenceID = sentence.id
        focusedRange = sentence.startTime...max(sentence.startTime + 0.8, sentence.endTime)
    }

    private func handlePlaybackTick(at time: Double) {
        guard isPlaying, sentenceScoped else { return }
        if sentenceMode == .continuous {
            if let lesson = currentLesson,
               let s = activeSentence(in: lesson.contentSentences),
               s.id != focusedSentenceID {
                focus(s)
            }
            return
        }
        guard let range = focusedRange, time >= range.upperBound - 0.04 else { return }
        completeSentencePass(range: range)
    }

    private func completeSentencePass(range: ClosedRange<Double>) {
        if sentenceMode == .loop && !playOnceOverride {
            scheduleLoopReplay(range: range, after: loopPauseSeconds, countsAsPass: true)
        } else {
            player?.pause()
            isPlaying = false
            playOnceOverride = false
            currentSentenceLoopCount += 1
        }
    }

    private func scheduleLoopReplay(range: ClosedRange<Double>, after delay: Double, countsAsPass: Bool) {
        guard loopPauseTask == nil else { return }
        player?.pause()
        isPlaying = false
        if countsAsPass {
            currentSentenceLoopCount += 1
        }
        loopPauseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(max(0.25, delay) * 1000)))
            guard !Task.isCancelled, let self else { return }
            self.loopPauseTask = nil
            guard self.focusedRange == range, self.sentenceMode == .loop, self.player != nil else { return }
            self.seek(to: range.lowerBound)
            self.player?.playImmediately(atRate: self.playbackRate)
            self.isPlaying = true
        }
    }

    private func cancelLoopWait() {
        loopPauseTask?.cancel()
        loopPauseTask = nil
    }

    // MARK: - Playback Controls

    /// True while audio plays or a sentence loop is waiting to repeat (the transport shows "pause").
    var isPlayingOrLooping: Bool {
        isPlaying || loopPauseTask != nil
    }

    func togglePlayPause() {
        if isPlayingOrLooping {
            pause()
        } else {
            play()
        }
    }

    func play() {
        startPlayback(once: false)
    }

    private func startPlayback(once: Bool) {
        cancelLoopWait()
        playOnceOverride = once
        guard let player else {
            pendingPlay = true
            return
        }
        configureAudioSessionForPlayback()
        if sentenceScoped, sentenceMode != .continuous {
            if focusedRange == nil, let first = currentLesson?.contentSentences.first {
                focus(first)
            }
            if let range = focusedRange,
               currentTime < range.lowerBound - 0.2 || currentTime >= range.upperBound - 0.05 {
                seek(to: range.lowerBound)
            }
        }
        player.playImmediately(atRate: playbackRate)
        isPlaying = true
    }

    func pause() {
        cancelLoopWait()
        pendingPlay = false
        player?.pause()
        isPlaying = false
    }

    func stop() {
        pause()
        cleanupObservers()
        player = nil
    }

    func seek(to seconds: Double) {
        let clamped = max(0, min(duration, seconds))
        currentTime = clamped
        let cm = CMTime(seconds: clamped, preferredTimescale: 600)
        player?.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func activeSentence(in sentences: [LessonSentence]) -> LessonSentence? {
        guard !sentences.isEmpty else { return nil }
        return sentences.last(where: { currentTime >= $0.startTime - 0.08 }) ?? sentences.first
    }

    // MARK: - Speak Word (British RP Accent)

    func speakWord(_ word: String) {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        let utterance = AVSpeechUtterance(string: word)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-GB") ?? AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = 0.44
        synthesizer.speak(utterance)
    }

    // MARK: - Audio Session & Lock Screen Metadata

    private func configureAudioSessionForPlayback() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.allowBluetoothHFP, .allowAirPlay])
        try? session.setActive(true)
    }

    private func updateNowPlayingInfo(lesson: Lesson) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: lesson.title,
            MPMediaItemPropertyArtist: nowPlayingSubtitle.isEmpty ? "Toot Speak" : nowPlayingSubtitle,
            MPMediaItemPropertyAlbumTitle: lesson.subtitle,
            MPMediaItemPropertyPlaybackDuration: lesson.duration
        ]
        info[MPNowPlayingInfoPropertyPlaybackRate] = playbackRate
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func cleanupObservers() {
        if let token = timeObserverToken {
            player?.removeTimeObserver(token)
            timeObserverToken = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
    }
}

// MARK: - Voice Shadowing & Speed-Synced Recitation Recorder

@MainActor
@Observable
final class VoiceShadowRecorder: NSObject {
    private var recorder: AVAudioRecorder?
    private var replayPlayer: AVAudioPlayer?
    private var meterTask: Task<Void, Never>?
    private var recordStartTime: Date?

    private(set) var isRecording: Bool = false
    private(set) var isPlayingRecording: Bool = false
    private(set) var recordedDuration: Double = 0
    private(set) var hasRecording: Bool = false
    private(set) var liveLevels: [CGFloat] = Array(repeating: 0.15, count: 24)
    private(set) var permissionDenied: Bool = false

    private var recordingFileURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("nceflow_shadow_take.m4a")
    }

    func toggleRecording(onBeforeRecordPauseNative: () -> Void) async {
        if isRecording {
            stopRecording()
        } else {
            onBeforeRecordPauseNative()
            await startRecording()
        }
    }

    private func startRecording() async {
        let granted = await AVAudioApplication.requestRecordPermission()
        guard granted else {
            permissionDenied = true
            return
        }
        permissionDenied = false

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)

            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 44100.0,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
            ]

            if FileManager.default.fileExists(atPath: recordingFileURL.path) {
                try? FileManager.default.removeItem(at: recordingFileURL)
            }

            let rec = try AVAudioRecorder(url: recordingFileURL, settings: settings)
            rec.isMeteringEnabled = true
            rec.prepareToRecord()
            rec.record()

            self.recorder = rec
            self.isRecording = true
            self.recordStartTime = Date()
            self.recordedDuration = 0
            startMeterLoop()
        } catch {
            isRecording = false
        }
    }

    func stopRecording() {
        guard isRecording else { return }
        meterTask?.cancel()
        meterTask = nil
        recorder?.stop()
        isRecording = false
        if let start = recordStartTime {
            recordedDuration = max(0.5, Date().timeIntervalSince(start))
        }
        hasRecording = FileManager.default.fileExists(atPath: recordingFileURL.path)
        // Restore normal spoken audio session
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
    }

    func playRecordedVoice() {
        guard hasRecording else { return }
        if isPlayingRecording {
            replayPlayer?.stop()
            isPlayingRecording = false
            return
        }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.defaultToSpeaker])
            let p = try AVAudioPlayer(contentsOf: recordingFileURL)
            p.play()
            self.replayPlayer = p
            self.isPlayingRecording = true
            let dur = p.duration
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(Int(dur * 1000) + 120))
                self?.isPlayingRecording = false
            }
        } catch {
            isPlayingRecording = false
        }
    }

    private func startMeterLoop() {
        meterTask?.cancel()
        meterTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, let rec = self.recorder, self.isRecording else { break }
                rec.updateMeters()
                let power = rec.averagePower(forChannel: 0) // -160 ... 0 dB
                let normalized = CGFloat(max(0.12, min(1.0, (power + 52.0) / 52.0)))
                var next = Array(self.liveLevels.dropFirst())
                next.append(normalized)
                self.liveLevels = next
                if let start = self.recordStartTime {
                    self.recordedDuration = Date().timeIntervalSince(start)
                }
                try? await Task.sleep(for: .milliseconds(70))
            }
        }
    }
}

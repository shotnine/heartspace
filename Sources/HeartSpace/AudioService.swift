@preconcurrency import AVFoundation
import Speech

/// Speaks the guide's words, listens to the user, and records the session as it was heard.
@MainActor
final class AudioService: NSObject {
    /// Everything (playback and recording) is converted to this format.
    nonisolated static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let synth = AVSpeechSynthesizer()
    /// Plain system speech, used if rendering speech to buffers produces nothing on this device.
    private let directSynth = AVSpeechSynthesizer()
    private var directDone: CheckedContinuation<Void, Never>?
    private nonisolated let renderState = RenderState()
    private var running = false
    /// Set when the fallback was needed (that speech is heard but isn't in the recording).
    private(set) var usedFallback = false
    nonisolated let recorder = Recorder()
    private let renderConverter = StreamConverter()

    /// Called when a spoken sentence starts playing, with its position in the recording.
    var onSegment: ((String, Double) -> Void)?
    /// Labels of scheduled buffers that haven't finished playing (nil = silence).
    private var pending: [String?] = []

    /// Use the iPhone's echo cancellation so you can talk while the guide is speaking.
    var listenWhileSpeaking = false
    private(set) var isPaused = false

    // Speech queue
    private var queue: [String] = []
    private var speakingTask: Task<Void, Never>?
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    var isSpeaking: Bool { speakingTask != nil }

    // Listening
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")) ?? SFSpeechRecognizer()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private(set) var transcript = ""
    /// Text from earlier recognition passes in this turn (recognition restarts after long silences).
    private var committed = ""
    private(set) var lastHeard: Date?
    /// When speech was first heard this turn, as a position in the recording.
    private(set) var speechStartedAt: Double?
    var onTranscript: ((String) -> Void)?

    // Voice settings
    /// Kokoro voice id when the natural voice is on; nil uses the iOS voice.
    var neuralVoice: String?
    var neuralSpeed: Float = 0.85
    var voiceID: String?
    var rate: Float = 0.42
    var pitch: Float = 0.92
    var pauseSeconds: Double = 3

    override init() {
        super.init()
        engine.attach(player)
        synth.delegate = self
        directSynth.delegate = self
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.restartAfterRouteChange() }
        }
    }

    /// Route changes (headphones, Bluetooth) stop the engine; bring it back.
    private func restartAfterRouteChange() {
        guard running else { return }
        player.stop() // releases anything waiting on scheduled audio
        pending.removeAll()
        connectPlayer()
        installTaps()
        try? engine.start()
        if !isPaused { player.play() }
    }

    /// The input tap feeds speech recognition and the recording; the mixer tap records what's played.
    /// Installed once per session (re-installing every turn made listening unreliable).
    private func installTaps() {
        let input = engine.inputNode
        let mixer = engine.mainMixerNode
        input.removeTap(onBus: 0)
        mixer.removeTap(onBus: 0)
        let rec = recorder
        let feed = recognitionFeed
        // An invalid input format (no mic route yet) makes installTap throw an exception and crash.
        let fmt = input.outputFormat(forBus: 0)
        Diag.log("audio: input \(fmt.sampleRate) Hz × \(fmt.channelCount)")
        if fmt.sampleRate > 0, fmt.channelCount > 0 {
            input.installTap(onBus: 0, bufferSize: 2048, format: fmt) { buf, _ in
                feed.append(buf)
                rec.micInput(buf)
            }
        } else {
            Diag.log("audio: no valid microphone input, listening disabled")
        }
        mixer.installTap(onBus: 0, bufferSize: 2048, format: nil) { buf, _ in
            rec.outputInput(buf)
        }
    }

    private nonisolated let recognitionFeed = RecognitionFeed()

    private func connectPlayer() {
        engine.disconnectNodeOutput(player)
        engine.connect(player, to: engine.mainMixerNode, format: Self.format)
        engine.mainMixerNode.outputVolume = 1
    }

    // MARK: Permissions & setup

    static func requestPermissions() async -> Bool {
        let mic = await AVAudioApplication.requestRecordPermission()
        let speech = await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
        return mic && speech
    }

    func start() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
        try session.setActive(true)
        Diag.log("audio: start (listen while speaking: \(listenWhileSpeaking))")
        if engine.isRunning { engine.stop() }
        // Echo cancellation lets the mic ignore the guide's voice. Only touch it when it changes.
        if engine.inputNode.isVoiceProcessingEnabled != listenWhileSpeaking {
            do { try engine.inputNode.setVoiceProcessingEnabled(listenWhileSpeaking) } catch {
                Diag.log("audio: voice processing failed: \(error.localizedDescription)")
            }
        }
        connectPlayer() // connect after the session is configured, so the output format is current
        installTaps()
        engine.prepare()
        if !engine.isRunning { try engine.start() }
        player.play()
        running = true
        Diag.log("audio: engine running")
        usedFallback = false
    }

    func stop() {
        running = false
        isPaused = false
        recorder.paused = false
        stopSpeaking()
        stopListening()
        engine.inputNode.removeTap(onBus: 0)
        engine.mainMixerNode.removeTap(onBus: 0)
        engine.stop()
        if engine.inputNode.isVoiceProcessingEnabled { try? engine.inputNode.setVoiceProcessingEnabled(false) }
        Diag.log("audio: stopped")
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: Recording

    func beginRecording(to url: URL) throws { try recorder.begin(url) }

    /// Position in the recording right now, in seconds.
    var recordingTime: Double { recorder.seconds }

    /// Closes the recording. Keeps it as m4a, or deletes it if `keep` is false.
    /// Returns the session's m4a URL either way (transcripts are named after it).
    func endRecording(keep: Bool) async -> URL? {
        guard let caf = recorder.end() else { return nil }
        let m4a = caf.deletingPathExtension().appendingPathExtension("m4a")
        guard keep else {
            try? FileManager.default.removeItem(at: caf)
            return m4a
        }
        return await Task.detached { Self.finalize(caf) }.value
    }

    // MARK: Pause

    func pause() {
        guard !isPaused else { return }
        isPaused = true
        recorder.paused = true
        player.pause()
        directSynth.pauseSpeaking(at: .word)
    }

    func resume() {
        guard isPaused else { return }
        isPaused = false
        recorder.paused = false
        if !engine.isRunning { try? engine.start() }
        player.play()
        directSynth.continueSpeaking()
    }

    /// Converts a session CAF to a compact m4a and removes the CAF.
    /// Also used at launch to rescue a session that was interrupted.
    nonisolated static func finalize(_ caf: URL) -> URL? {
        let m4a = caf.deletingPathExtension().appendingPathExtension("m4a")
        do {
            let input = try AVAudioFile(forReading: caf)
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: input.fileFormat.sampleRate,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 64_000,
            ]
            try? FileManager.default.removeItem(at: m4a)
            let output = try AVAudioFile(forWriting: m4a, settings: settings,
                                         commonFormat: input.processingFormat.commonFormat, interleaved: false)
            let buf = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 32_768)!
            while true {
                try input.read(into: buf)
                if buf.frameLength == 0 { break }
                try output.write(from: buf)
            }
        } catch {
            return FileManager.default.fileExists(atPath: m4a.path) ? m4a : caf // keep the CAF if conversion failed
        }
        try? FileManager.default.removeItem(at: caf)
        return m4a
    }

    /// Converts any session left as CAF (e.g. the app was closed mid-session).
    nonisolated static func recoverInterruptedSessions() {
        let files = (try? FileManager.default.contentsOfDirectory(at: Store.sessionsDir, includingPropertiesForKeys: nil)) ?? []
        for caf in files where caf.pathExtension == "caf" { _ = finalize(caf) }
    }

    // MARK: Speaking

    /// Queues text to be spoken. `[pause]` becomes a few seconds of silence.
    func enqueue(_ text: String) {
        queue.append(text)
        if speakingTask == nil {
            speakingTask = Task { await drain() }
        }
    }

    func waitUntilIdle() async {
        if speakingTask == nil { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    func stopSpeaking() {
        queue.removeAll()
        generation += 1
        speakingTask?.cancel()
        speakingTask = nil
        synth.stopSpeaking(at: .immediate)
        directSynth.stopSpeaking(at: .immediate)
        renderState.finish()
        directDone?.resume()
        directDone = nil
        pending.removeAll()
        player.stop()
        if !isPaused { player.play() }
        resumeWaiters()
    }

    private var generation = 0

    private func resumeWaiters() {
        let waiters = idleWaiters
        idleWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    private func drain() async {
        let gen = generation
        while !queue.isEmpty, !Task.isCancelled, gen == generation {
            let text = queue.removeFirst()
            let parts = text.components(separatedBy: "[pause]")
            for (i, part) in parts.enumerated() {
                if Task.isCancelled { break }
                let spoken = Self.cleanForSpeech(part)
                if let voice = neuralVoice {
                    // Natural voice: synthesize ahead and queue, so speech flows without gaps.
                    if !spoken.isEmpty, await !speakNeural(spoken, voice: voice) { await speak(spoken) }
                    if i < parts.count - 1 { schedule(Self.silentBuffer(seconds: pauseSeconds), label: nil) }
                } else {
                    if !spoken.isEmpty { await speak(spoken) }
                    if i < parts.count - 1 { await silence(seconds: pauseSeconds) }
                }
            }
        }
        // Wait for everything queued to finish playing.
        if gen == generation, !Task.isCancelled { await play([Self.silentBuffer(seconds: 0.05)]) }
        guard gen == generation else { return }
        speakingTask = nil
        resumeWaiters()
    }

    static func cleanForSpeech(_ s: String) -> String {
        s.replacingOccurrences(of: "*", with: "")
            .replacingOccurrences(of: "#", with: "")
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func makeUtterance(_ text: String) -> AVSpeechUtterance {
        let u = AVSpeechUtterance(string: text)
        u.voice = voiceID.flatMap(AVSpeechSynthesisVoice.init(identifier:)) ?? Self.bestVoice()
        u.rate = rate
        u.pitchMultiplier = pitch
        u.postUtteranceDelay = 0.4
        return u
    }

    private func speak(_ text: String) async {
        if !engine.isRunning { try? engine.start(); if !isPaused { player.play() } }
        let frames = await render(text)
        if Task.isCancelled { return }
        if frames == 0 {
            // Nothing came back from rendering: speak it the ordinary way so it's still heard.
            usedFallback = true
            await speakDirect(text)
            return
        }
        // A short breath between sentences; this also waits for the sentence to finish playing.
        await play([Self.silentBuffer(seconds: 0.35)])
    }

    /// Renders speech to audio, playing and recording each piece as it arrives.
    /// Returns the number of frames produced. Doesn't rely on the end-of-speech marker,
    /// which some iOS versions never send: it also stops on the delegate's finish or a timeout.
    private func render(_ text: String) async -> Int {
        let state = renderState
        return await withCheckedContinuation { (c: CheckedContinuation<Int, Never>) in
            let utt = makeUtterance(text)
            state.begin(c, utterance: ObjectIdentifier(utt))
            let converter = renderConverter
            let gen = generation
            var first = true
            synth.write(utt) { [weak self] buf in
                guard let pcm = buf as? AVAudioPCMBuffer, pcm.frameLength > 0 else {
                    state.finish()
                    return
                }
                guard let conv = converter.convert(pcm) else { return }
                let label: String? = first ? text : nil
                first = false
                state.add(Int(conv.frameLength))
                // Schedule on the main queue, in order, so sentence timing can be tracked.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, gen == self.generation else { return } // interrupted meanwhile
                        self.schedule(conv, label: label)
                    }
                }
            }
            Task { @MainActor in
                // Watchdog: nothing at all after 4 s, or a 2 s gap once audio has started.
                while state.isActive {
                    try? await Task.sleep(for: .milliseconds(250))
                    if state.stalled(first: 4, gap: 2) { state.finish() }
                }
            }
        }
    }

    private func speakDirect(_ text: String) async {
        let u = makeUtterance(text)
        u.postUtteranceDelay = 0.35
        onSegment?(text, recordingTime)
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            directDone = c
            directSynth.speak(u)
        }
    }

    /// Returns false if the natural voice failed, so the caller can fall back.
    private func speakNeural(_ text: String, voice: String) async -> Bool {
        if !engine.isRunning { try? engine.start(); if !isPaused { player.play() } }
        guard let samples = try? await NeuralVoice.shared.synthesize(text, voice: voice, speed: neuralSpeed),
              !samples.isEmpty, !Task.isCancelled else { return false }
        let buf = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(samples.count))!
        buf.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            buf.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
        }
        schedule(buf, label: text)
        schedule(Self.silentBuffer(seconds: 0.35), label: nil)
        return true
    }

    /// Plays a buffer without waiting for it. A label marks the start of a spoken sentence.
    private func schedule(_ b: AVAudioPCMBuffer, label: String?, done: (() -> Void)? = nil) {
        if !engine.isRunning { try? engine.start(); if !isPaused { player.play() } }
        let gen = generation
        pending.append(label)
        if pending.count == 1, let label { onSegment?(label, recordingTime) }
        player.scheduleBuffer(b, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { done?(); return }
                    if gen == self.generation, !self.pending.isEmpty {
                        self.pending.removeFirst()
                        if let next = self.pending.first, let label = next { self.onSegment?(label, self.recordingTime) }
                    }
                    done?()
                }
            }
        }
    }

    private func silence(seconds: Double) async {
        await play([Self.silentBuffer(seconds: seconds)])
    }

    private func play(_ buffers: [AVAudioPCMBuffer]) async {
        guard !buffers.isEmpty, !Task.isCancelled else { return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            for (i, b) in buffers.enumerated() {
                schedule(b, label: nil, done: i == buffers.count - 1 ? { c.resume() } : nil)
            }
        }
    }

    static func silentBuffer(seconds: Double) -> AVAudioPCMBuffer {
        let frames = AVAudioFrameCount(seconds * format.sampleRate)
        let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        b.frameLength = frames // memory is zeroed
        return b
    }

    static func englishVoices() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") }
            .sorted { ($0.quality.rawValue, $0.name) > ($1.quality.rawValue, $1.name) }
    }

    static func bestVoice() -> AVSpeechSynthesisVoice? {
        englishVoices().first ?? AVSpeechSynthesisVoice(language: "en-US")
    }

    // MARK: Listening

    var isListening: Bool { request != nil }

    /// Starts a listening turn. The mic tap is already running; this starts recognition.
    func startListening() throws {
        guard request == nil else { return }
        transcript = ""
        committed = ""
        lastHeard = nil
        speechStartedAt = nil
        recorder.micEnabled = true
        startRecognition()
    }

    private func startRecognition() {
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.taskHint = .dictation
        if recognizer?.supportsOnDeviceRecognition == true { req.requiresOnDeviceRecognition = true }
        request = req
        recognitionFeed.set(req)
        recognition = recognizer?.recognitionTask(with: req) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let ended = error != nil || result?.isFinal == true
            Task { @MainActor in
                guard let self, self.request === req else { return }
                if let text, !text.isEmpty {
                    let full = [self.committed, text].filter { !$0.isEmpty }.joined(separator: " ")
                    if full != self.transcript {
                        if self.speechStartedAt == nil {
                            // Recognition lags speech by roughly a second.
                            self.speechStartedAt = max(0, self.recordingTime - 1.2)
                        }
                        self.transcript = full
                        self.lastHeard = Date()
                        self.onTranscript?(full)
                    }
                }
                // iOS ends recognition after a long silence (or an error). Keep listening with a new pass.
                if ended {
                    self.committed = self.transcript
                    self.recognitionFeed.set(nil)
                    self.recognition = nil
                    try? await Task.sleep(for: .milliseconds(300))
                    guard self.request === req else { return } // stopped meanwhile
                    self.startRecognition()
                }
            }
        }
    }

    /// Stops listening and returns what was heard.
    @discardableResult
    func stopListening() -> String {
        guard let req = request else { return transcript }
        request = nil
        recognitionFeed.set(nil)
        req.endAudio()
        recognition?.cancel()
        recognition = nil
        recorder.micEnabled = false
        return transcript
    }
}

/// Hands mic buffers from the audio thread to the current recognition request, if any.
final class RecognitionFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    func set(_ r: SFSpeechAudioBufferRecognitionRequest?) { lock.lock(); request = r; lock.unlock() }
    func append(_ b: AVAudioPCMBuffer) {
        lock.lock(); let r = request; lock.unlock()
        r?.append(b)
    }
}

extension AudioService: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        handleFinish(s, ObjectIdentifier(u))
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        handleFinish(s, ObjectIdentifier(u))
    }

    private nonisolated func handleFinish(_ s: AVSpeechSynthesizer, _ u: ObjectIdentifier) {
        Task { @MainActor in
            if s === self.directSynth {
                self.directDone?.resume()
                self.directDone = nil
            } else {
                // For rendered speech, give the last buffers a moment to arrive.
                try? await Task.sleep(for: .milliseconds(300))
                self.renderState.finish(only: u)
            }
        }
    }
}

/// Tracks one speech render across the synthesizer's callback thread and the main actor.
final class RenderState: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<Int, Never>?
    private var frames = 0
    private var started = Date()
    private var lastBuffer: Date?
    private var utterance: ObjectIdentifier?

    func begin(_ c: CheckedContinuation<Int, Never>, utterance u: ObjectIdentifier) {
        lock.lock(); defer { lock.unlock() }
        cont?.resume(returning: frames)
        cont = c; frames = 0; started = Date(); lastBuffer = nil; utterance = u
    }

    /// Finishes only if this utterance is the one being rendered.
    func finish(only u: ObjectIdentifier) {
        lock.lock(); let match = utterance == u; lock.unlock()
        if match { finish() }
    }

    func add(_ n: Int) {
        lock.lock(); frames += n; lastBuffer = Date(); lock.unlock()
    }

    var isActive: Bool { lock.lock(); defer { lock.unlock() }; return cont != nil }

    func stalled(first: TimeInterval, gap: TimeInterval) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let lastBuffer { return Date().timeIntervalSince(lastBuffer) > gap }
        return Date().timeIntervalSince(started) > first
    }

    /// Resumes the waiting render exactly once.
    func finish() {
        lock.lock()
        let c = cont; cont = nil
        let n = frames
        lock.unlock()
        c?.resume(returning: n)
    }
}

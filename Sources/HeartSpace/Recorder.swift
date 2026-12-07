@preconcurrency import AVFoundation

/// One line of a session transcript, positioned in the recording.
struct Cue: Codable, Identifiable, Equatable {
    enum Role: String, Codable { case guide, you }
    var id = UUID()
    var t: Double
    var role: Role
    var text: String
}

/// Converts a continuous stream of buffers to `AudioService.format`, keeping
/// converter state between buffers so there are no clicks at the joins.
final class StreamConverter {
    private var conv: AVAudioConverter?
    private var inFormat: AVAudioFormat?

    func convert(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let target = AudioService.format
        if b.format == target { return b }
        if inFormat != b.format {
            conv = AVAudioConverter(from: b.format, to: target)
            inFormat = b.format
        }
        guard let conv else { return nil }
        let cap = AVAudioFrameCount(Double(b.frameLength) * target.sampleRate / b.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: cap) else { return nil }
        var fed = false
        var err: NSError?
        conv.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return b
        }
        return err == nil && out.frameLength > 0 ? out : nil
    }
}

/// Records the session as it was heard: everything the app plays, mixed in real time
/// with the microphone while you're speaking. Written as CAF (safe if the app is
/// interrupted), converted to m4a at the end.
final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var file: AVAudioFile?
    private var url: URL?
    private var mic: [Float] = []
    private var frames: Int64 = 0
    private var micOn = false
    private var isPaused = false
    private let outConv = StreamConverter()
    private let micConv = StreamConverter()

    var micEnabled: Bool {
        get { lock.lock(); defer { lock.unlock() }; return micOn }
        set { lock.lock(); micOn = newValue; if !newValue { mic.removeAll() }; lock.unlock() }
    }

    /// While paused nothing is written, so the recording (and its clock) skips the pause.
    var paused: Bool {
        get { lock.lock(); defer { lock.unlock() }; return isPaused }
        set { lock.lock(); isPaused = newValue; mic.removeAll(); lock.unlock() }
    }

    /// Seconds recorded so far: the position in the recording right now.
    var seconds: Double {
        lock.lock(); defer { lock.unlock() }
        return Double(frames) / AudioService.format.sampleRate
    }

    var isRecording: Bool { lock.lock(); defer { lock.unlock() }; return file != nil }

    func begin(_ url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: AudioService.format.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
        ]
        let f = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        lock.lock(); file = f; self.url = url; frames = 0; mic.removeAll(); lock.unlock()
    }

    /// Where the recording is being written, if recording.
    var currentURL: URL? { lock.lock(); defer { lock.unlock() }; return url }

    /// Closes the CAF and returns its URL.
    func end() -> URL? {
        lock.lock(); defer { lock.unlock() }
        file = nil // AVAudioFile finalizes when released
        let u = url
        url = nil
        return u
    }

    /// Microphone audio (from the input tap).
    func micInput(_ b: AVAudioPCMBuffer) {
        guard micEnabled, !paused, let c = micConv.convert(b), let p = c.floatChannelData?[0] else { return }
        lock.lock()
        mic.append(contentsOf: UnsafeBufferPointer(start: p, count: Int(c.frameLength)))
        if mic.count > 24_000 { mic.removeFirst(mic.count - 24_000) } // keep at most 1 s of lag
        lock.unlock()
    }

    /// What's being played (from the main mixer tap). Drives the recording clock.
    func outputInput(_ b: AVAudioPCMBuffer) {
        guard isRecording, !paused, let c = outConv.convert(b), let p = c.floatChannelData?[0] else { return }
        let n = Int(c.frameLength)
        lock.lock()
        let take = min(n, mic.count)
        for i in 0..<take { p[i] = max(-1, min(1, p[i] + mic[i])) }
        if take > 0 { mic.removeFirst(take) }
        let f = file
        frames += Int64(n)
        lock.unlock()
        try? f?.write(from: c)
    }
}

import Foundation
import Observation
import UIKit

/// Runs a meditation: the model writes the guide's words, the audio service speaks them,
/// then it listens. If you speak, the guide answers you; if you stay quiet, it continues.
@MainActor
@Observable
final class SessionModel {
    enum Phase: Equatable { case idle, loading, thinking, speaking, listening }

    var phase: Phase = .idle
    var messages: [ChatMessage] = []
    var heard = ""
    var error: String?
    var lastSaved: URL?
    /// True if the voice had to use the backup speech path last session.
    var usedVoiceFallback = false
    var active: Bool { phase != .idle }

    private let engine = LlamaEngine()
    private let audio = AudioService()
    private let store = Store.shared
    private var loop: Task<Void, Never>?
    private var interruptText: String?
    /// You started talking while the guide was speaking.
    private var bargedIn = false
    /// Timed transcript of the recording.
    private var cues: [Cue] = []

    init() {
        audio.onTranscript = { [weak self] t in self?.heard = t }
        audio.onSegment = { [weak self] text, t in
            self?.cues.append(Cue(t: t, role: .guide, text: text))
        }
    }

    var visibleMessages: [ChatMessage] { messages.filter { $0.role != .system && !$0.hidden } }

    // MARK: Control

    func begin() {
        guard !active else { return }
        error = nil
        lastSaved = nil
        cues = []
        loop = Task { await run() }
    }

    func end() {
        loop?.cancel()
        loop = nil
        engine.cancel()
        audio.stopSpeaking()
        audio.stopListening()
        usedVoiceFallback = audio.usedFallback
        audio.stop()
        let cues = self.cues.sorted { $0.t < $1.t }
        let saveText = store.saveTranscripts
        Task {
            guard let url = await audio.endRecording() else { return }
            lastSaved = url
            if saveText { Transcript.save(cues, beside: url) }
        }
        phase = .idle
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// Typed message, or tapping the mic to speak right away.
    func send(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, active else { return }
        cues.append(Cue(t: audio.recordingTime, role: .you, text: t))
        interruptText = t
        engine.cancel()
        audio.stopSpeaking()
        audio.stopListening()
    }

    /// Plays the fixed affirmation track (no model needed) and records it like a session.
    func playAffirmations() {
        guard !active else { return }
        error = nil
        lastSaved = nil
        cues = []
        loop = Task {
            phase = .loading
            guard await AudioService.requestPermissions() else {
                error = "HeartSpace needs microphone and speech recognition access (Settings › Privacy)."
                phase = .idle
                return
            }
            do {
                applyVoiceSettings()
                audio.listenWhileSpeaking = false // nothing to listen for here
                await prepareVoice()
                try audio.start()
                try audio.beginRecording(to: store.newSessionURL())
            } catch {
                self.error = error.localizedDescription
                phase = .idle
                return
            }
            UIApplication.shared.isIdleTimerDisabled = true
            messages = []
            phase = .speaking
            for part in Prompts.affirmations(for: store.desires) {
                messages.append(ChatMessage(role: .assistant, text: part))
                audio.enqueue(part)
            }
            await audio.waitUntilIdle()
            if !Task.isCancelled { end() }
        }
    }

    func talkNow() {
        guard active else { return }
        engine.cancel()
        audio.stopSpeaking()
        interruptText = "" // empty: listen without a time limit
    }

    // MARK: Loop

    private func run() async {
        guard let modelURL = store.modelURL else {
            error = "Add a model first: Settings › Model › Import .gguf."
            return
        }
        phase = .loading
        guard await AudioService.requestPermissions() else {
            error = "HeartSpace needs microphone and speech recognition access (Settings › Privacy)."
            phase = .idle
            return
        }
        do {
            try await engine.load(path: modelURL.path)
            applyVoiceSettings()
            await prepareVoice()
            try audio.start()
            try audio.beginRecording(to: store.newSessionURL())
        } catch {
            self.error = error.localizedDescription
            phase = .idle
            return
        }
        UIApplication.shared.isIdleTimerDisabled = true

        messages = [
            ChatMessage(role: .system, text: Prompts.guide(template: store.guideTemplate, desires: store.desires, depth: store.depth)),
            ChatMessage(role: .user, text: Prompts.beginMessage, hidden: true),
        ]

        var quietTurns = 0
        while !Task.isCancelled {
            // iOS doesn't allow GPU work while locked, so wait to write more until the app is open again.
            while UIApplication.shared.applicationState == .background, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
            }
            await guideSpeaks()
            if Task.isCancelled { break }
            if error != nil { end(); break }

            // Listen. A typed message or "talk now" skips the wait; if you started
            // talking over the guide, keep listening until you finish.
            var said: String
            if let pending = interruptText, !pending.isEmpty {
                audio.stopListening()
                said = pending
            } else {
                said = await listen(untimed: interruptText != nil || bargedIn)
                if !said.isEmpty {
                    cues.append(Cue(t: audio.speechStartedAt ?? audio.recordingTime, role: .you, text: said))
                }
            }
            interruptText = nil
            bargedIn = false
            if Task.isCancelled { break }

            if said.isEmpty {
                quietTurns += 1
                messages.append(ChatMessage(role: .user, hidden: true, quietTurn: quietTurns))
            } else {
                messages.append(ChatMessage(role: .user, text: said))
            }
        }
    }

    private func guideSpeaks() async {
        phase = .thinking
        bargedIn = false
        // Listen while the guide speaks: the first couple of words you say interrupt it.
        var watcher: Task<Void, Never>?
        if store.listenWhileSpeaking {
            try? audio.startListening()
            watcher = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(150))
                    guard let self else { return }
                    let words = self.audio.transcript.split(separator: " ").count
                    if words >= 2 {
                        self.bargedIn = true
                        self.engine.cancel()
                        self.audio.stopSpeaking()
                        self.phase = .listening
                        return
                    }
                }
            }
        }
        defer {
            watcher?.cancel()
            // Discard stray sounds that didn't add up to an interruption.
            if store.listenWhileSpeaking, !bargedIn { audio.stopListening() }
        }
        var reply = ChatMessage(role: .assistant, text: "")
        messages.append(reply)
        let index = messages.count - 1
        let history = Array(messages.dropLast())

        let stream = SentenceStream()
        let temp = Float(store.temperature)
        let pieces = AsyncStream<String> { cont in
            Task.detached { [engine] in
                do {
                    try await engine.reply(to: history, temperature: temp) { cont.yield($0) }
                } catch {
                    cont.yield("\u{0}ERR\(error.localizedDescription)")
                }
                cont.finish()
            }
        }
        for await p in pieces {
            if Task.isCancelled || interruptText != nil || bargedIn { break }
            if p.hasPrefix("\u{0}ERR") { error = String(p.dropFirst(4)); break }
            for sentence in stream.add(p) {
                reply.text += sentence
                messages[index].text = reply.text
                audio.enqueue(sentence)
                phase = .speaking
            }
        }
        if let rest = stream.flush(), interruptText == nil, !bargedIn, !Task.isCancelled {
            reply.text += rest
            messages[index].text = reply.text
            audio.enqueue(rest)
        }
        if messages[index].text.isEmpty { messages.remove(at: index) }
        if bargedIn { return }
        phase = .speaking
        await audio.waitUntilIdle()
    }

    private func listen(untimed: Bool) async -> String {
        phase = .listening
        if !audio.isListening {
            heard = ""
            do { try audio.startListening() } catch { return "" }
        }
        let started = Date()
        let window = store.listenWindow
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            if let typed = interruptText, !typed.isEmpty { audio.stopListening(); return typed }
            if let last = audio.lastHeard {
                if Date().timeIntervalSince(last) > store.endOfSpeechPause { break } // finished a thought
            } else if !untimed, Date().timeIntervalSince(started) > window {
                break // stayed quiet: the guide continues
            }
        }
        return audio.stopListening().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Loads the natural voice up front so the first sentence isn't delayed.
    private func prepareVoice() async {
        guard let v = audio.neuralVoice else { return }
        await NeuralVoice.shared.prepare(voice: v)
        if NeuralVoice.shared.state != .ready { audio.neuralVoice = nil } // fall back to the iOS voice
    }

    private func applyVoiceSettings() {
        audio.neuralVoice = store.useNeural && NeuralVoice.shared.isInstalled ? store.neuralVoice : nil
        audio.neuralSpeed = Float(store.neuralSpeed)
        audio.listenWhileSpeaking = store.listenWhileSpeaking
        audio.voiceID = store.voiceID
        audio.rate = Float(store.rate)
        audio.pitch = Float(store.pitch)
        audio.pauseSeconds = store.pauseSeconds
    }

}

extension ChatMessage {
    /// What the model is told when the listener stays quiet.
    init(role: Role, hidden: Bool, quietTurn: Int) {
        self.init(role: role, text: "(The listener is quiet, breathing with you. This is continuation \(quietTurn). Continue the meditation gently from where you left off, moving on to the next part when the current one has been held long enough. If the meditation has already closed, rest with them in one or two quiet sentences.)", hidden: hidden)
    }
}

/// Splits streamed text into speakable sentences, and hides any <think>…</think> reasoning.
final class SentenceStream {
    private var buffer = ""
    private var inThink = false
    private var thinking = ""

    func add(_ piece: String) -> [String] {
        buffer += piece
        stripThinking()
        var out: [String] = []
        while let end = boundary() {
            let s = String(buffer[..<end])
            buffer = String(buffer[end...])
            if !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(s) }
        }
        return out
    }

    func flush() -> String? {
        stripThinking()
        defer { buffer = "" }
        return inThink || buffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : buffer
    }

    private func stripThinking() {
        while true {
            if !inThink {
                guard let r = buffer.range(of: "<think>") else { return }
                thinking = String(buffer[r.upperBound...])
                buffer = String(buffer[..<r.lowerBound])
                inThink = true
            } else {
                // New text arrives in `buffer` while thinking; move it over and look for the end tag.
                thinking += buffer
                buffer = ""
                guard let r = thinking.range(of: "</think>") else { return }
                buffer = String(thinking[r.upperBound...])
                thinking = ""
                inThink = false
            }
        }
    }

    /// End index of the first complete sentence, if any.
    private func boundary() -> String.Index? {
        if let r = buffer.range(of: "[pause]") { return r.upperBound }
        var i = buffer.startIndex
        while i < buffer.endIndex {
            let c = buffer[i]
            let next = buffer.index(after: i)
            if ".!?\n".contains(c), next < buffer.endIndex, buffer[next].isWhitespace, buffer.distance(from: buffer.startIndex, to: i) > 12 {
                return next
            }
            i = next
        }
        return nil
    }
}

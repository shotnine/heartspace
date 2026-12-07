import Foundation

/// Timed transcripts saved beside each recording: `.json` (for synced playback) and `.txt` (to read).
enum Transcript {
    static func jsonURL(for audio: URL) -> URL { audio.deletingPathExtension().appendingPathExtension("json") }
    static func textURL(for audio: URL) -> URL { audio.deletingPathExtension().appendingPathExtension("txt") }

    static func save(_ cues: [Cue], beside audio: URL) {
        let enc = JSONEncoder()
        enc.outputFormatting = .prettyPrinted
        try? enc.encode(cues).write(to: jsonURL(for: audio), options: .atomic)
        try? text(cues).write(to: textURL(for: audio), atomically: true, encoding: .utf8)
    }

    /// Readable transcript: one timestamped line per sentence.
    static func text(_ cues: [Cue]) -> String {
        cues.map { "[\(time($0.t))] \($0.role == .you ? "You" : "Guide"): \($0.text.trimmingCharacters(in: .whitespaces))" }
            .joined(separator: "\n\n")
    }

    /// Timed cues if available; otherwise untimed lines from an older plain transcript.
    static func load(for audio: URL) -> (cues: [Cue], timed: Bool) {
        if let data = try? Data(contentsOf: jsonURL(for: audio)), let cues = try? JSONDecoder().decode([Cue].self, from: data) {
            return (cues, true)
        }
        guard let text = try? String(contentsOf: textURL(for: audio), encoding: .utf8) else { return ([], false) }
        let cues = text.components(separatedBy: "\n\n").compactMap { block -> Cue? in
            let b = block.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !b.isEmpty else { return nil }
            if b.hasPrefix("You: ") { return Cue(t: 0, role: .you, text: String(b.dropFirst(5))) }
            return Cue(t: 0, role: .guide, text: b.hasPrefix("Guide: ") ? String(b.dropFirst(7)) : b)
        }
        return (cues, false)
    }

    static func time(_ t: Double) -> String {
        let s = Int(max(0, t))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

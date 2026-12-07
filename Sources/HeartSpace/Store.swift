import Foundation
import Observation

/// Settings and on-device files. Nothing here is ever sent off the phone.
@MainActor
@Observable
final class Store {
    static let shared = Store()
    private let d = UserDefaults.standard

    var desires: [String] { didSet { save("desires", try? JSONEncoder().encode(desires)) } }
    var guideTemplate: String { didSet { d.set(guideTemplate, forKey: "guideTemplate") } }
    var modelFile: String? { didSet { d.set(modelFile, forKey: "modelFile") } }
    var voiceID: String? { didSet { d.set(voiceID, forKey: "voiceID") } }
    /// Use the natural (Kokoro) voice instead of the iOS voice.
    var useNeural: Bool { didSet { d.set(useNeural, forKey: "useNeural") } }
    var neuralVoice: String { didSet { d.set(neuralVoice, forKey: "neuralVoice") } }
    var neuralSpeed: Double { didSet { d.set(neuralSpeed, forKey: "neuralSpeed") } }
    var rate: Double { didSet { d.set(rate, forKey: "rate") } }
    var pitch: Double { didSet { d.set(pitch, forKey: "pitch") } }
    var pauseSeconds: Double { didSet { d.set(pauseSeconds, forKey: "pauseSeconds") } }
    var listenWindow: Double { didSet { d.set(listenWindow, forKey: "listenWindow") } }
    var temperature: Double { didSet { d.set(temperature, forKey: "temperature") } }
    var faceIDLock: Bool { didSet { d.set(faceIDLock, forKey: "faceIDLock") } }
    var saveTranscripts: Bool { didSet { d.set(saveTranscripts, forKey: "saveTranscripts") } }
    var saveAudio: Bool { didSet { d.set(saveAudio, forKey: "saveAudio") } }
    /// Show the transcript on the session screen as the guide speaks.
    var showLiveTranscript: Bool { didSet { d.set(showLiveTranscript, forKey: "showLiveTranscript") } }
    /// Keep listening while the guide speaks (uses echo cancellation); talking interrupts it.
    var listenWhileSpeaking: Bool { didSet { d.set(listenWhileSpeaking, forKey: "listenWhileSpeaking") } }
    /// How long a pause means you've finished speaking.
    var endOfSpeechPause: Double { didSet { d.set(endOfSpeechPause, forKey: "endOfSpeechPause") } }
    /// Roughly how many passages the guide spends on each desire.
    var depth: Int { didSet { d.set(depth, forKey: "depth") } }

    private init() {
        d.register(defaults: [
            "rate": 0.42, "useNeural": true, "neuralVoice": "af_heart", "neuralSpeed": 0.85, "pitch": 0.92, "pauseSeconds": 3.0, "listenWindow": 6.0,
            "temperature": 0.75, "faceIDLock": false, "saveTranscripts": true, "saveAudio": true, "showLiveTranscript": true, "listenWhileSpeaking": false, "endOfSpeechPause": 2.0, "depth": 3,
        ])
        desires = d.data(forKey: "desires").flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        guideTemplate = d.string(forKey: "guideTemplate") ?? Prompts.defaultGuide
        modelFile = d.string(forKey: "modelFile")
        voiceID = d.string(forKey: "voiceID")
        useNeural = d.bool(forKey: "useNeural")
        neuralVoice = d.string(forKey: "neuralVoice") ?? "af_heart"
        neuralSpeed = d.double(forKey: "neuralSpeed")
        rate = d.double(forKey: "rate")
        pitch = d.double(forKey: "pitch")
        pauseSeconds = d.double(forKey: "pauseSeconds")
        listenWindow = d.double(forKey: "listenWindow")
        temperature = d.double(forKey: "temperature")
        faceIDLock = d.bool(forKey: "faceIDLock")
        saveTranscripts = d.bool(forKey: "saveTranscripts")
        saveAudio = d.bool(forKey: "saveAudio")
        showLiveTranscript = d.bool(forKey: "showLiveTranscript")
        listenWhileSpeaking = d.bool(forKey: "listenWhileSpeaking")
        endOfSpeechPause = d.double(forKey: "endOfSpeechPause")
        depth = d.integer(forKey: "depth")
        _ = Self.modelsDir; _ = Self.sessionsDir
    }

    private func save(_ key: String, _ data: Data?) { d.set(data, forKey: key) }

    // MARK: Files (visible in the Files app under On My iPhone › HeartSpace, never backed up to iCloud)

    nonisolated static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    nonisolated static var modelsDir: URL { dir("Models") }
    nonisolated static var sessionsDir: URL { dir("Sessions") }

    nonisolated private static func dir(_ name: String) -> URL {
        var url = documents.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return url
    }

    var availableModels: [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.modelsDir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.filter { $0.pathExtension.lowercased() == "gguf" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    var modelURL: URL? {
        if let modelFile {
            let url = Self.modelsDir.appendingPathComponent(modelFile)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return availableModels.first
    }

    func importModel(from src: URL) throws {
        let scoped = src.startAccessingSecurityScopedResource()
        defer { if scoped { src.stopAccessingSecurityScopedResource() } }
        let dest = Self.modelsDir.appendingPathComponent(src.lastPathComponent)
        if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
        try FileManager.default.copyItem(at: src, to: dest)
        modelFile = dest.lastPathComponent
    }

    func newSessionURL() -> URL {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        // Recorded as CAF, which stays playable if the app is interrupted; converted to m4a at the end.
        return Self.sessionsDir.appendingPathComponent("HeartSpace \(f.string(from: Date())).caf")
    }
}

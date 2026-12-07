import FluidAudio
import Foundation
import Observation

/// Natural on-device voice (Kokoro-82M on the Neural Engine via FluidAudio).
/// Its files download once from Hugging Face, then everything runs on the phone.
@MainActor
@Observable
final class NeuralVoice {
    static let shared = NeuralVoice()

    enum State: Equatable { case notInstalled, preparing, ready, failed(String) }

    struct Voice: Identifiable, Hashable {
        let id: String
        let name: String
        let note: String
    }

    /// Feminine English voices, softest first.
    static let voices: [Voice] = [
        Voice(id: "af_heart", name: "Heart", note: "warm, gentle, most natural"),
        Voice(id: "af_nicole", name: "Nicole", note: "soft, breathy, close"),
        Voice(id: "af_bella", name: "Bella", note: "rich and soothing"),
        Voice(id: "af_sky", name: "Sky", note: "light and calm"),
        Voice(id: "af_sarah", name: "Sarah", note: "clear and kind"),
        Voice(id: "af_river", name: "River", note: "even and grounded"),
        Voice(id: "bf_emma", name: "Emma", note: "British, gentle"),
        Voice(id: "bf_isabella", name: "Isabella", note: "British, warm"),
    ]

    var state: State
    /// Download progress 0…1 while preparing the first time (nil when not measurable).
    var progress: Double?
    /// About 100 MB: ~82 MB of Core ML stages, the G2P model, and the English lexicon.
    static let expectedBytes: Int64 = 100_000_000
    static let sizeText = "about 100 MB"
    private var manager: KokoroAneManager?
    private var loadedVoices: Set<String> = []
    private static let installedKey = "neuralVoiceInstalled"

    nonisolated static var directory: URL {
        var url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Voice", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? url.setResourceValues(v)
        return url
    }

    private init() {
        state = UserDefaults.standard.bool(forKey: Self.installedKey) ? .ready : .notInstalled
    }

    var isInstalled: Bool { UserDefaults.standard.bool(forKey: Self.installedKey) }

    /// Downloads (first time only) and loads the voice model.
    func prepare(voice: String) async {
        if manager != nil, loadedVoices.contains(voice) { state = .ready; return }
        state = .preparing
        let firstInstall = !isInstalled
        let watcher: Task<Void, Never>? = firstInstall ? Task { await watchDownload() } : nil
        defer { watcher?.cancel(); progress = nil }
        do {
            let m = manager ?? KokoroAneManager(defaultVoice: voice, directory: Self.directory)
            try await m.initialize(preloadVoices: [voice])
            manager = m
            loadedVoices.insert(voice)
            UserDefaults.standard.set(true, forKey: Self.installedKey)
            state = .ready
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// FluidAudio doesn't report progress, so measure the download folder as it fills.
    private func watchDownload() async {
        progress = 0
        while !Task.isCancelled {
            let bytes = await Task.detached { Self.folderSize(Self.directory) }.value
            progress = min(0.99, Double(bytes) / Double(Self.expectedBytes))
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    nonisolated static func folderSize(_ url: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let f as URL in e {
            let v = try? f.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
            if v?.isRegularFile == true { total += Int64(v?.totalFileAllocatedSize ?? 0) }
        }
        return total
    }

    /// 24 kHz mono samples, ready for playback.
    func synthesize(_ text: String, voice: String, speed: Float) async throws -> [Float] {
        if manager == nil || !loadedVoices.contains(voice) { await prepare(voice: voice) }
        guard let manager else { throw NSError(domain: "HeartSpace", code: 1, userInfo: [NSLocalizedDescriptionKey: "The natural voice isn't ready."]) }
        let result = try await manager.synthesizeDetailed(text: text, voice: voice, speed: speed)
        return result.samples
    }

    /// WAV data for a quick preview.
    func previewWAV(_ text: String, voice: String, speed: Float) async throws -> Data {
        if manager == nil || !loadedVoices.contains(voice) { await prepare(voice: voice) }
        guard let manager else { throw NSError(domain: "HeartSpace", code: 1) }
        return try await manager.synthesize(text: text, voice: voice, speed: speed)
    }

    func remove() async {
        await manager?.cleanup()
        manager = nil
        loadedVoices = []
        try? FileManager.default.removeItem(at: Self.directory)
        UserDefaults.standard.set(false, forKey: Self.installedKey)
        state = .notInstalled
    }
}

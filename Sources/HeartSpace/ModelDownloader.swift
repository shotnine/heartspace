import Foundation
import Observation
import UIKit

/// Downloads the recommended model into Models/. This is the app's only network use besides
/// the voice, and it happens only when you ask.
///
/// The file is fetched in 64 MB pieces, four at a time, by an iOS background download, so it's
/// faster, keeps going when you leave the app, and resumes where it stopped (finished pieces
/// are written into place and remembered).
@MainActor
@Observable
final class ModelDownloader {
    static let shared = ModelDownloader()

    static let name = "Llama 3.2 3B Instruct (Q4_K_M)"
    static let fileName = "Llama-3.2-3B-Instruct-Q4_K_M.gguf"
    static let url = URL(string: "https://huggingface.co/bartowski/Llama-3.2-3B-Instruct-GGUF/resolve/main/Llama-3.2-3B-Instruct-Q4_K_M.gguf")!
    static let sizeText = "2.0 GB"

    /// Fraction done while downloading; nil when not.
    var progress: Double?
    /// Fraction done of a paused or interrupted download, if any.
    var partial: Double?
    /// Bytes per second, smoothed.
    var speed: Double = 0
    var error: String?
    var isDownloading: Bool { progress != nil }
    var isInstalled: Bool { FileManager.default.fileExists(atPath: Store.modelsDir.appendingPathComponent(Self.fileName).path) }

    @ObservationIgnored private let core = DownloadCore(url: ModelDownloader.url, fileName: ModelDownloader.fileName)
    @ObservationIgnored private var lastSample: (Date, Int64)?

    /// Set by the app delegate when iOS wakes the app for background download events.
    @ObservationIgnored var backgroundCompletion: (() -> Void)?

    private init() {
        core.onProgress = { [weak self] done, total in
            Task { @MainActor in self?.update(done: done, total: total) }
        }
        core.onFinish = { [weak self] error in
            Task { @MainActor in self?.finished(error: error) }
        }
        core.onEventsDone = { [weak self] in
            Task { @MainActor in self?.backgroundCompletion?(); self?.backgroundCompletion = nil }
        }
        partial = core.savedFraction()
    }

    /// Reattaches to a download that kept running while the app was closed.
    func reconnect() {
        core.reconnect { [weak self] running in
            Task { @MainActor in
                guard let self else { return }
                if running { self.progress = self.core.savedFraction() ?? 0; self.partial = nil }
            }
        }
    }

    func start() {
        guard !isDownloading else { return }
        error = nil
        progress = partial ?? 0
        partial = nil
        lastSample = nil
        Diag.log("model download: start")
        core.start()
    }

    /// Stops for now; finished pieces are kept for resuming.
    func pause() {
        Diag.log("model download: pause")
        core.pause()
        partial = core.savedFraction()
        progress = nil
        speed = 0
    }

    /// Throws away a partial download.
    func discard() {
        core.discard()
        partial = nil
        progress = nil
    }

    private func update(done: Int64, total: Int64) {
        guard progress != nil, total > 0 else { return }
        progress = Double(done) / Double(total)
        let now = Date()
        if let (t, b) = lastSample {
            let dt = now.timeIntervalSince(t)
            if dt >= 1 {
                let s = Double(done - b) / dt
                speed = speed == 0 ? s : speed * 0.7 + s * 0.3
                lastSample = (now, done)
            }
        } else {
            lastSample = (now, done)
        }
    }

    private func finished(error: String?) {
        progress = nil
        speed = 0
        if let error {
            self.error = error
            partial = core.savedFraction()
            Diag.log("model download: stopped: \(error)")
        } else {
            partial = nil
            Store.shared.modelFile = Self.fileName
            Diag.log("model download: complete")
        }
    }
}

/// The URLSession side: runs on the session's delegate queue, never the main thread.
final class DownloadCore: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let chunk: Int64 = 64 * 1024 * 1024
    static let sessionID = "com.heartspace.model-download"

    struct Manifest: Codable {
        var url: String
        var total: Int64
        var done: Set<Int>
    }

    let url: URL
    let fileName: String
    var onProgress: ((Int64, Int64) -> Void)?
    var onFinish: ((String?) -> Void)?
    var onEventsDone: (() -> Void)?

    private let lock = NSLock()
    private var manifest: Manifest?
    private var inflight: [Int: Int64] = [:]
    private var retries: [Int: Int] = [:]
    private var stopping = false

    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1 // serial: file writes and state changes never overlap
        return q
    }()

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionID)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = 60
        return URLSession(configuration: config, delegate: self, delegateQueue: queue)
    }()

    init(url: URL, fileName: String) {
        self.url = url
        self.fileName = fileName
        super.init()
        manifest = loadManifest()
    }

    private var dir: URL { Store.modelsDir }
    private var partURL: URL { dir.appendingPathComponent(fileName + ".part") }
    private var manifestURL: URL { dir.appendingPathComponent("." + fileName + ".download.json") }
    private var finalURL: URL { dir.appendingPathComponent(fileName) }

    private func loadManifest() -> Manifest? {
        guard let d = try? Data(contentsOf: manifestURL), let m = try? JSONDecoder().decode(Manifest.self, from: d),
              m.url == url.absoluteString, FileManager.default.fileExists(atPath: partURL.path) else { return nil }
        return m
    }

    private func saveManifest() {
        guard let m = manifest, let d = try? JSONEncoder().encode(m) else { return }
        try? d.write(to: manifestURL, options: .atomic)
    }

    private func chunkCount(_ total: Int64) -> Int { Int((total + Self.chunk - 1) / Self.chunk) }
    private func range(_ i: Int, _ total: Int64) -> ClosedRange<Int64> {
        let start = Int64(i) * Self.chunk
        return start...min(total, start + Self.chunk) - 1
    }

    private func doneBytes(_ m: Manifest) -> Int64 {
        m.done.reduce(0) { $0 + Int64(range($1, m.total).count) }
    }

    func savedFraction() -> Double? {
        lock.lock(); defer { lock.unlock() }
        guard let m = manifest, m.total > 0, !m.done.isEmpty else { return nil }
        return Double(doneBytes(m)) / Double(m.total)
    }

    // MARK: Control

    func reconnect(_ completion: @escaping (Bool) -> Void) {
        session.getAllTasks { tasks in completion(!tasks.isEmpty) }
    }

    func start() {
        lock.lock(); stopping = false; retries = [:]; lock.unlock()
        Task {
            do {
                let m = try await prepareManifest()
                session.getAllTasks { tasks in
                    let running = Set(tasks.compactMap { $0.taskDescription.flatMap(Int.init) })
                    for i in 0..<self.chunkCount(m.total) where !m.done.contains(i) && !running.contains(i) {
                        self.enqueue(i, total: m.total)
                    }
                    self.report()
                }
            } catch {
                onFinish?("Couldn't reach the download server: \(error.localizedDescription)")
            }
        }
    }

    func pause() {
        lock.lock(); stopping = true; inflight = [:]; lock.unlock()
        session.getAllTasks { $0.forEach { $0.cancel() } }
    }

    func discard() {
        pause()
        lock.lock(); manifest = nil; lock.unlock()
        try? FileManager.default.removeItem(at: partURL)
        try? FileManager.default.removeItem(at: manifestURL)
    }

    /// Finds the file size (via a 1-byte range request) and sets up the partial file.
    private func prepareManifest() async throws -> Manifest {
        if let m = withLock({ manifest }) { return m }
        var req = URLRequest(url: url)
        req.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        let (_, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse,
              let cr = http.value(forHTTPHeaderField: "Content-Range"),
              let total = cr.split(separator: "/").last.flatMap({ Int64($0) }), total > 0 else {
            throw URLError(.badServerResponse)
        }
        FileManager.default.createFile(atPath: partURL.path, contents: nil)
        let m = Manifest(url: url.absoluteString, total: total, done: [])
        withLock { manifest = m }
        saveManifest()
        return m
    }

    private func enqueue(_ i: Int, total: Int64) {
        let r = range(i, total)
        var req = URLRequest(url: url)
        req.setValue("bytes=\(r.lowerBound)-\(r.upperBound)", forHTTPHeaderField: "Range")
        let task = session.downloadTask(with: req)
        task.taskDescription = String(i)
        task.resume()
    }

    private func withLock<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }

    private func report() {
        let (done, total) = withLock { () -> (Int64, Int64) in
            guard let m = manifest else { return (0, 0) }
            return (doneBytes(m) + inflight.values.reduce(0, +), m.total)
        }
        onProgress?(done, total)
    }

    // MARK: URLSession delegate (serial queue)

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite _: Int64) {
        guard let i = downloadTask.taskDescription.flatMap(Int.init) else { return }
        withLock { if !stopping { inflight[i] = totalBytesWritten } }
        report()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let i = downloadTask.taskDescription.flatMap(Int.init), let m = withLock({ manifest }) else { return }
        let r = range(i, m.total)
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        let size = (try? FileManager.default.attributesOfItem(atPath: location.path)[.size] as? Int64) ?? -1
        guard status == 206, size == Int64(r.count) else {
            // Wrong piece (e.g. the server ignored the range): retried in didCompleteWithError.
            withLock { retries[i, default: 0] += 1 }
            Diag.log("model download: piece \(i) bad (HTTP \(status), \(size) bytes)")
            return
        }
        do {
            let out = try FileHandle(forWritingTo: partURL)
            defer { try? out.close() }
            let input = try FileHandle(forReadingFrom: location)
            defer { try? input.close() }
            try out.seek(toOffset: UInt64(r.lowerBound))
            while let data = try input.read(upToCount: 4 * 1024 * 1024), !data.isEmpty {
                try out.write(contentsOf: data)
            }
        } catch {
            withLock { retries[i, default: 0] += 1 }
            return
        }
        let complete = withLock { () -> Bool in
            manifest?.done.insert(i)
            inflight[i] = nil
            return manifest.map { $0.done.count == chunkCount($0.total) } ?? false
        }
        saveManifest()
        report()
        if complete { finish() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let i = task.taskDescription.flatMap(Int.init) else { return }
        let (stopping, isDone, tries, total) = withLock { () -> (Bool, Bool, Int, Int64) in
            inflight[i] = nil
            return (self.stopping, manifest?.done.contains(i) ?? false, retries[i] ?? 0, manifest?.total ?? 0)
        }
        if stopping || isDone || total == 0 { return }
        if let e = error as NSError?, e.code == NSURLErrorCancelled { return }
        // Failed or bad piece: retry a few times, then stop (finished pieces are kept).
        let attempt = tries + (error == nil ? 0 : 1)
        withLock { retries[i] = attempt }
        if attempt <= 4 {
            Diag.log("model download: retrying piece \(i) (\(attempt))")
            enqueue(i, total: total)
        } else {
            pause()
            onFinish?("Download interrupted. Tap Resume to continue where it left off.")
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        onEventsDone?()
    }

    private func finish() {
        try? FileManager.default.removeItem(at: finalURL)
        do {
            try FileManager.default.moveItem(at: partURL, to: finalURL)
            try? FileManager.default.removeItem(at: manifestURL)
            withLock { manifest = nil; inflight = [:] }
            onFinish?(nil)
        } catch {
            onFinish?(error.localizedDescription)
        }
    }
}

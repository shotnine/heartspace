import Foundation
import Observation
import UIKit

/// Downloads the recommended model straight into Models/. This is the app's only network use,
/// and it happens only when you tap Download.
@MainActor
@Observable
final class ModelDownloader: NSObject {
    static let shared = ModelDownloader()

    static let name = "Llama 3.2 3B Instruct (Q4_K_M)"
    static let fileName = "Llama-3.2-3B-Instruct-Q4_K_M.gguf"
    static let url = URL(string: "https://huggingface.co/bartowski/Llama-3.2-3B-Instruct-GGUF/resolve/main/Llama-3.2-3B-Instruct-Q4_K_M.gguf")!
    static let sizeText = "2.0 GB"

    var progress: Double?
    var error: String?
    var isDownloading: Bool { progress != nil }
    var isInstalled: Bool { FileManager.default.fileExists(atPath: Store.modelsDir.appendingPathComponent(Self.fileName).path) }

    @ObservationIgnored private var task: URLSessionDownloadTask?
    @ObservationIgnored private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)

    func start() {
        guard task == nil else { return }
        error = nil
        progress = 0
        UIApplication.shared.isIdleTimerDisabled = true
        task = session.downloadTask(with: Self.url)
        task?.resume()
    }

    func cancel() {
        task?.cancel()
        finish(error: nil)
    }

    private func finish(error: String?) {
        task = nil
        progress = nil
        self.error = error
        UIApplication.shared.isIdleTimerDisabled = false
    }
}

extension ModelDownloader: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData _: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let p = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        Task { @MainActor in if self.task != nil { self.progress = p } }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The temp file is deleted when this returns, so move it now.
        let dest = Store.modelsDir.appendingPathComponent(Self.fileName)
        var failure: String?
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            failure = "Download failed (HTTP \(http.statusCode))."
        } else {
            do {
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: location, to: dest)
            } catch {
                failure = error.localizedDescription
            }
        }
        Task { @MainActor in
            if failure == nil { Store.shared.modelFile = Self.fileName }
            self.finish(error: failure)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, (error as NSError).code != NSURLErrorCancelled else { return }
        Task { @MainActor in self.finish(error: error.localizedDescription) }
    }
}

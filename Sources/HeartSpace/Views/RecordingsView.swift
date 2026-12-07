import AVFoundation
import SwiftUI

/// Saved sessions. They also appear in the Files app under On My iPhone › HeartSpace › Sessions,
/// each with its transcript (.txt) beside it.
struct RecordingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var files: [URL] = []
    @State private var exporting: [URL] = []

    var body: some View {
        NavigationStack {
            List {
                if files.isEmpty {
                    Text("No sessions yet.").foregroundStyle(.secondary)
                }
                ForEach(files, id: \.self) { url in
                    NavigationLink(value: url) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "HeartSpace ", with: ""))
                            HStack(spacing: 8) {
                                Text(duration(url))
                                if hasTranscript(url) { Label("Transcript", systemImage: "text.alignleft").labelStyle(.titleAndIcon) }
                            }
                            .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .contextMenu {
                        Button { exporting = copiesForExport(url) } label: { Label("Save audio + transcript to Files…", systemImage: "folder") }
                        Button(role: .destructive) { delete(url) } label: { Label("Delete", systemImage: "trash") }
                    }
                    .swipeActions(edge: .leading) {
                        Button { exporting = copiesForExport(url) } label: { Label("Save", systemImage: "folder") }.tint(Theme.heart)
                    }
                }
                .onDelete { $0.map { files[$0] }.forEach(delete) }
            }
            .navigationDestination(for: URL.self) { PlayerView(url: $0) }
            .navigationTitle("Sessions")
            .toolbar { Button("Done") { dismiss() } }
            .onAppear(perform: reload)
            .fileMover(isPresented: Binding(get: { !exporting.isEmpty }, set: { if !$0 { exporting = [] } }),
                       files: exporting) { _ in exporting = [] }
        }
    }

    private func reload() {
        let all = (try? FileManager.default.contentsOfDirectory(at: Store.sessionsDir, includingPropertiesForKeys: nil)) ?? []
        files = all.filter { $0.pathExtension == "m4a" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    private func hasTranscript(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: Transcript.textURL(for: url).path)
    }

    private func delete(_ url: URL) {
        for u in [url, Transcript.textURL(for: url), Transcript.jsonURL(for: url)] {
            try? FileManager.default.removeItem(at: u)
        }
        reload()
    }

    /// fileMover moves its files, so hand it temporary copies of the audio and transcript.
    private func copiesForExport(_ url: URL) -> [URL] {
        [url, Transcript.textURL(for: url)].compactMap { src in
            guard FileManager.default.fileExists(atPath: src.path) else { return nil }
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(src.lastPathComponent)
            try? FileManager.default.removeItem(at: tmp)
            return (try? FileManager.default.copyItem(at: src, to: tmp)) != nil ? tmp : nil
        }
    }

    private func duration(_ url: URL) -> String {
        guard let p = try? AVAudioPlayer(contentsOf: url) else { return "" }
        return Transcript.time(p.duration)
    }
}

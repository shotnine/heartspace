import AVFoundation
import SwiftUI

/// Saved sessions: audio, transcript, or both. They also appear in the Files app under
/// On My iPhone › HeartSpace › Sessions.
struct RecordingsView: View {
    /// One saved session, named after its audio file even when only the transcript was kept.
    struct Item: Hashable {
        let url: URL
        let hasAudio: Bool
        let hasTranscript: Bool
        var title: String { url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "HeartSpace ", with: "") }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var items: [Item] = []
    @State private var exporting: [URL] = []

    var body: some View {
        NavigationStack {
            List {
                if items.isEmpty {
                    Text("No sessions yet.").foregroundStyle(.secondary)
                }
                ForEach(items, id: \.self) { item in
                    NavigationLink(value: item.url) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                            HStack(spacing: 10) {
                                if item.hasAudio { Label(duration(item.url), systemImage: "waveform") }
                                if item.hasTranscript { Label("Transcript", systemImage: "text.alignleft") }
                            }
                            .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .contextMenu {
                        if item.hasAudio, item.hasTranscript {
                            Button { exporting = copies([item.url, Transcript.textURL(for: item.url)]) } label: {
                                Label("Save audio + transcript to Files…", systemImage: "folder")
                            }
                        }
                        if item.hasAudio {
                            Button { exporting = copies([item.url]) } label: { Label("Save audio to Files…", systemImage: "waveform") }
                        }
                        if item.hasTranscript {
                            Button { exporting = copies([Transcript.textURL(for: item.url)]) } label: {
                                Label("Export transcript…", systemImage: "text.alignleft")
                            }
                        }
                        Button(role: .destructive) { delete(item) } label: { Label("Delete", systemImage: "trash") }
                    }
                    .swipeActions(edge: .leading) {
                        Button { exporting = copies([item.url, Transcript.textURL(for: item.url)]) } label: {
                            Label("Save", systemImage: "folder")
                        }
                        .tint(Theme.heart)
                    }
                }
                .onDelete { $0.map { items[$0] }.forEach(delete) }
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
        let bases = Set(all.filter { ["m4a", "txt", "json"].contains($0.pathExtension) }.map { $0.deletingPathExtension() })
        let fm = FileManager.default
        items = bases.map { base in
            let audio = base.appendingPathExtension("m4a")
            return Item(url: audio,
                        hasAudio: fm.fileExists(atPath: audio.path),
                        hasTranscript: fm.fileExists(atPath: Transcript.textURL(for: audio).path))
        }
        .sorted { $0.url.lastPathComponent > $1.url.lastPathComponent }
    }

    private func delete(_ item: Item) {
        for u in [item.url, Transcript.textURL(for: item.url), Transcript.jsonURL(for: item.url)] {
            try? FileManager.default.removeItem(at: u)
        }
        reload()
    }

    /// fileMover moves its files, so hand it temporary copies.
    private func copies(_ urls: [URL]) -> [URL] {
        urls.compactMap { src in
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

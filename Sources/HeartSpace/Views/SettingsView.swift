import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable private var store = Store.shared
    @State private var importing = false
    @State private var copying = false
    @State private var importError: String?
    @State private var newDesire = ""
    @State private var models: [URL] = []
    private var downloader = ModelDownloader.shared
    private let preview = AVSpeechSynthesizer()
    @State private var previewPlayer: AVAudioPlayer?
    @State private var previewing = false
    private var neural = NeuralVoice.shared

    var body: some View {
        NavigationStack {
            Form {
                modelSection
                desiresSection
                naturalVoiceSection
                voiceSection
                Section {
                    Toggle("Listen while the guide speaks", isOn: $store.listenWhileSpeaking)
                    LabeledContent("Pause that ends your turn") {
                        Stepper(String(format: "%.1f s", store.endOfSpeechPause), value: $store.endOfSpeechPause, in: 1.0...5.0, step: 0.5)
                    }
                    LabeledContent("Silence before the guide continues") {
                        Stepper("\(Int(store.listenWindow)) s", value: $store.listenWindow, in: 3...30)
                    }
                } header: { Text("Conversation") } footer: {
                    Text("With listening on, just start talking and the guide will stop and listen. It uses the iPhone's echo cancellation so it doesn't hear itself; this can make the voice slightly quieter. Headphones work best.")
                }
                Section("Guide") {
                    LabeledContent("Time with each item") {
                        Stepper("\(store.depth) passages", value: $store.depth, in: 1...6)
                    }
                    NavigationLink("Guide instructions") { GuideEditor() }
                    LabeledContent("Creativity") {
                        Slider(value: $store.temperature, in: 0.3...1.2)
                    }
                }
                Section {
                    Toggle("Lock with Face ID", isOn: $store.faceIDLock)
                    Toggle("Save audio by default", isOn: $store.saveAudio)
                    Toggle("Save transcript by default", isOn: $store.saveTranscripts)
                    Toggle("Show transcript while the guide speaks", isOn: $store.showLiveTranscript)
                    NavigationLink("Diagnostics") { DiagnosticsView() }
                } header: { Text("Saving & privacy") } footer: {
                    Text("Everything stays on this iPhone: the model, your words, and recordings. HeartSpace connects to the internet only to download the AI model and the natural voice, when you ask it to. Your sessions never leave the phone, and its files are excluded from iCloud backup.")
                }
            }
            .navigationTitle("Settings")
            .toolbar { Button("Done") { dismiss() } }
            .onAppear { models = store.availableModels }
            .onChange(of: downloader.isDownloading) { models = store.availableModels }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .item]) { result in
                guard case .success(let url) = result else { return }
                copying = true
                Task.detached {
                    do { try await Store.shared.importModel(from: url) } catch {
                        await MainActor.run { importError = error.localizedDescription }
                    }
                    await MainActor.run { copying = false; models = Store.shared.availableModels }
                }
            }
            .alert("Import failed", isPresented: .constant(importError != nil)) {
                Button("OK") { importError = nil }
            } message: { Text(importError ?? "") }
        }
    }

    private var modelSection: some View {
        Section {
            if models.isEmpty {
                Text("No model yet.").foregroundStyle(.secondary)
            }
            ForEach(models, id: \.self) { url in
                Button {
                    store.modelFile = url.lastPathComponent
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(url.lastPathComponent).lineLimit(1)
                            Text(size(url)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if store.modelURL == url { Image(systemName: "checkmark") }
                    }
                }
                .foregroundStyle(.primary)
            }
            .onDelete { idx in
                idx.map { models[$0] }.forEach { try? FileManager.default.removeItem(at: $0) }
                models = store.availableModels
            }
            downloadRow
            Button {
                importing = true
            } label: {
                if copying { HStack { ProgressView(); Text("Copying…") } } else { Label("Import .gguf model", systemImage: "square.and.arrow.down") }
            }
            .disabled(copying)
        } header: { Text("Model") } footer: {
            Text("Any GGUF chat model works. For an iPhone 15 Pro Max, a 3–4B model at Q4_K_M (about 2–2.5 GB) runs smoothly. You can also drop .gguf files into On My iPhone › HeartSpace › Models in the Files app.")
        }
    }

    @ViewBuilder private var downloadRow: some View {
        if let p = downloader.progress {
            VStack(alignment: .leading, spacing: 6) {
                Text("Downloading \(ModelDownloader.name)…")
                ProgressView(value: p)
                HStack {
                    Text(downloadDetail(p)).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Pause") { downloader.pause() }.font(.caption)
                }
                Text("Keeps going in the background, and resumes where it left off if interrupted.")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        } else if !downloader.isInstalled {
            Button {
                downloader.start()
            } label: {
                VStack(alignment: .leading) {
                    if let part = downloader.partial {
                        Label("Resume download (\(Int(part * 100))% done)", systemImage: "arrow.down.circle")
                    } else {
                        Label("Download recommended model", systemImage: "arrow.down.circle")
                    }
                    Text("\(ModelDownloader.name) · \(ModelDownloader.sizeText) · from Hugging Face").font(.caption).foregroundStyle(.secondary)
                }
            }
            if downloader.partial != nil {
                Button("Discard partial download", role: .destructive) { downloader.discard() }.font(.caption)
            }
        }
        if let e = downloader.error {
            Text(e).font(.caption).foregroundStyle(.red)
        }
    }

    private func downloadDetail(_ p: Double) -> String {
        var t = "\(Int(p * 100))% of \(ModelDownloader.sizeText)"
        if downloader.speed > 0 {
            t += String(format: " · %.1f MB/s", downloader.speed / 1_000_000)
            let remaining = (1 - p) * 2_019_377_696 / downloader.speed
            if remaining.isFinite, remaining > 0 { t += " · \(Int(remaining / 60) + 1) min left" }
        }
        return t
    }

    private var desiresSection: some View {
        Section {
            ForEach(store.desires.indices, id: \.self) { i in
                // Bounds-checked: after a delete, SwiftUI can still ask for the removed row.
                TextField("Item", text: Binding(
                    get: { store.desires.indices.contains(i) ? store.desires[i] : "" },
                    set: { if store.desires.indices.contains(i) { store.desires[i] = $0 } }
                ), axis: .vertical)
            }
            .onDelete { store.desires.remove(atOffsets: $0) }
            .onMove { store.desires.move(fromOffsets: $0, toOffset: $1) }
            HStack {
                TextField("Add, in your own words", text: $newDesire, axis: .vertical)
                    .lineLimit(2...6)
                Button {
                    store.desires.append(newDesire)
                    newDesire = ""
                } label: { Image(systemName: "plus.circle.fill") }
                    .disabled(newDesire.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } header: { Text("What you'd like to accept") } footer: {
            Text("The guide moves through these one at a time, in this order. Swipe to delete; they're stored only on this iPhone.")
        }
    }

    private var naturalVoiceSection: some View {
        Section {
            Toggle("Use natural voice", isOn: $store.useNeural)
            switch neural.state {
            case .notInstalled:
                Button {
                    Task { await neural.prepare(voice: store.neuralVoice) }
                } label: {
                    VStack(alignment: .leading) {
                        Label("Download natural voice", systemImage: "arrow.down.circle")
                        Text("One-time download (\(NeuralVoice.sizeText)) from Hugging Face, then it runs on this iPhone.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            case .preparing:
                if let p = neural.progress {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(p < 0.95 ? "Downloading natural voice…" : "Preparing the voice for this iPhone…")
                        ProgressView(value: p)
                        Text(p < 0.95
                             ? "\(Int(p * 100))% of \(NeuralVoice.sizeText). Keep HeartSpace open."
                             : "Almost done. This last step can take a minute.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    HStack { ProgressView(); Text("Loading voice…") }
                }
            case .failed(let msg):
                VStack(alignment: .leading) {
                    Text(msg).font(.caption).foregroundStyle(.red)
                    Button("Try again") { Task { await neural.prepare(voice: store.neuralVoice) } }
                }
            case .ready:
                EmptyView()
            }
            Picker("Voice", selection: $store.neuralVoice) {
                ForEach(NeuralVoice.voices) { v in
                    Text("\(v.name) · \(v.note)").tag(v.id)
                }
            }
            LabeledContent("Speed") { Slider(value: $store.neuralSpeed, in: 0.7...1.1) }
            Button {
                previewing = true
                Task {
                    defer { previewing = false }
                    guard let wav = try? await neural.previewWAV(
                        "Breathe in slowly. Let your chest soften. Whatever you want is welcome here.",
                        voice: store.neuralVoice, speed: Float(store.neuralSpeed)) else { return }
                    try? AVAudioSession.sharedInstance().setCategory(.playback)
                    try? AVAudioSession.sharedInstance().setActive(true)
                    previewPlayer = try? AVAudioPlayer(data: wav)
                    previewPlayer?.play()
                }
            } label: {
                if previewing { HStack { ProgressView(); Text("Preparing preview…") } } else { Text("Preview natural voice") }
            }
            .disabled(previewing || neural.state == .preparing)
        } header: { Text("Natural voice") } footer: {
            Text("A neural voice (Kokoro) running on the iPhone's Neural Engine. It sounds far more human than the built-in iOS voices. Each voice downloads the first time you pick it. If it ever fails, HeartSpace switches to the iOS voice below.")
        }
    }

    private var voiceSection: some View {
        Section {
            Picker("Voice", selection: $store.voiceID) {
                Text("Best available").tag(String?.none)
                ForEach(AudioService.englishVoices(), id: \.identifier) { v in
                    Text("\(v.name) · \(quality(v)) · \(v.language)").tag(Optional(v.identifier))
                }
            }
            LabeledContent("Speed") { Slider(value: $store.rate, in: 0.30...0.55) }
            LabeledContent("Pitch") { Slider(value: $store.pitch, in: 0.75...1.15) }
            LabeledContent("Pause length") {
                Stepper("\(Int(store.pauseSeconds)) s", value: $store.pauseSeconds, in: 1...10)
            }
            Button("Preview voice") {
                let u = AVSpeechUtterance(string: "Breathe in slowly. Let your chest soften. Whatever you want is welcome here.")
                u.voice = store.voiceID.flatMap(AVSpeechSynthesisVoice.init(identifier:)) ?? AudioService.bestVoice()
                u.rate = Float(store.rate)
                u.pitchMultiplier = Float(store.pitch)
                preview.stopSpeaking(at: .immediate)
                preview.speak(u)
            }
        } header: { Text("iOS voice (backup)") } footer: {
            Text("For the softest voice, download a Premium or Enhanced voice in iOS Settings › Accessibility › Spoken Content › Voices › English.")
        }
    }

    private func quality(_ v: AVSpeechSynthesisVoice) -> String {
        switch v.quality {
        case .premium: "Premium"
        case .enhanced: "Enhanced"
        default: "Default"
        }
    }

    private func size(_ url: URL) -> String {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

struct GuideEditor: View {
    @Bindable private var store = Store.shared
    @State private var importing = false
    var body: some View {
        TextEditor(text: $store.guideTemplate)
            .font(.footnote.monospaced())
            .padding(.horizontal, 8)
            .navigationTitle("Guide instructions")
            .toolbar {
                Menu {
                    Button { if let t = UIPasteboard.general.string, !t.isEmpty { store.guideTemplate = t } } label: {
                        Label("Paste from clipboard", systemImage: "doc.on.clipboard")
                    }
                    Button { importing = true } label: { Label("Import text file…", systemImage: "doc") }
                    Button(role: .destructive) { store.guideTemplate = Prompts.defaultGuide } label: {
                        Label("Reset to default", systemImage: "arrow.counterclockwise")
                    }
                } label: { Image(systemName: "ellipsis.circle") }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .text]) { result in
                guard case .success(let url) = result else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let t = try? String(contentsOf: url, encoding: .utf8), !t.isEmpty { store.guideTemplate = t }
            }
            .safeAreaInset(edge: .bottom) {
                Text("{DESIRES} is replaced with your list. [pause] becomes silence.")
                    .font(.caption).foregroundStyle(.secondary).padding(8)
            }
    }
}

/// Shows the on-device diagnostics log (app steps and errors, no session content).
struct DiagnosticsView: View {
    @State private var text = Diag.read()
    var body: some View {
        ScrollView {
            Text(text.isEmpty ? "Nothing logged yet." : text)
                .font(.caption2.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle("Diagnostics")
        .toolbar {
            Menu {
                Button { UIPasteboard.general.string = text } label: { Label("Copy log", systemImage: "doc.on.doc") }
                Button(role: .destructive) { Diag.clear(); text = "" } label: { Label("Clear log", systemImage: "trash") }
            } label: { Image(systemName: "ellipsis.circle") }
        }
    }
}

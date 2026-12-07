import SwiftUI

struct SessionView: View {
    @Bindable var session: SessionModel
    @State private var showSettings = false
    @State private var showRecordings = false
    @Bindable private var store = Store.shared
    @State private var typed = ""
    @State private var showHeartMenu = false
    @State private var exporting: [URL] = []
    @FocusState private var typing: Bool

    private var showTranscript: Bool { store.showLiveTranscript }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                VStack(spacing: 0) {
                    HeartOrb(phase: session.phase, paused: session.paused)
                        .frame(height: showTranscript ? (typing ? 110 : 180) : 380)
                        .padding(.top, 8)
                        .contentShape(Rectangle())
                        .onTapGesture { if session.active { showHeartMenu = true } }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel(session.active ? "Session options" : "Heart")
                    Text(status).font(.callout).foregroundStyle(.secondary).padding(.bottom, 8)
                    if showTranscript { transcript } else { Spacer() }
                    controls
                }
            }
            .navigationTitle("HeartSpace")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showRecordings = true } label: { Image(systemName: "waveform") }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { withAnimation { store.showLiveTranscript.toggle() } } label: {
                        Image(systemName: showTranscript ? "text.bubble.fill" : "text.bubble")
                    }
                    if session.active {
                        Menu {
                            Toggle(isOn: $session.saveAudio) { Label("Save audio", systemImage: "waveform") }
                            Toggle(isOn: $session.saveTranscript) { Label("Save transcript", systemImage: "text.alignleft") }
                            Divider()
                            Button { if let u = session.transcriptSoFar() { exporting = [u] } } label: {
                                Label("Export transcript so far…", systemImage: "square.and.arrow.up")
                            }
                            .disabled(session.cues.isEmpty)
                        } label: { Image(systemName: "ellipsis.circle") }
                    } else {
                        Button { showSettings = true } label: { Image(systemName: "gearshape") }
                    }
                }
            }
            .confirmationDialog("Session", isPresented: $showHeartMenu, titleVisibility: .hidden) {
                Button(session.paused ? "Resume" : "Pause") { session.togglePause() }
                Button("Talk now") { session.talkNow() }
                Button("End session", role: .destructive) { session.end() }
                Button("Cancel", role: .cancel) {}
            }
            .fileMover(isPresented: Binding(get: { !exporting.isEmpty }, set: { if !$0 { exporting = [] } }),
                       files: exporting) { _ in exporting = [] }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $showRecordings) { RecordingsView() }
            .alert("Something went wrong", isPresented: .constant(session.error != nil)) {
                Button("OK") { session.error = nil }
            } message: { Text(session.error ?? "") }
        }
    }

    private var status: String {
        switch session.phase {
        case _ where session.paused: "Paused. Tap the heart to resume."
        case .idle: session.lastSaved == nil ? "Find a comfortable place. Headphones help."
            : session.usedVoiceFallback ? "Session saved. Backup voice was used, so parts of the guide may be missing from the recording."
            : "Session saved. Find it under the waveform icon."
        case .loading: "Preparing…"
        case .thinking: "…"
        case .speaking: "Breathe and listen"
        case .listening: session.heard.isEmpty ? "Listening… speak, or just breathe" : session.heard
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    // Lines appear as the guide speaks them, so reading keeps pace with the voice.
                    ForEach(session.liveLines) { line in
                        Text(line.text.replacingOccurrences(of: "[pause]", with: "…"))
                            .font(line.role == .you ? .body.italic() : .body)
                            .foregroundStyle(line.role == .you ? Theme.warm : .primary.opacity(0.9))
                            .multilineTextAlignment(line.role == .you ? .trailing : .leading)
                            .frame(maxWidth: .infinity, alignment: line.role == .you ? .trailing : .leading)
                            .id(line.id)
                    }
                    if session.phase == .listening, !session.heard.isEmpty {
                        Text(session.heard)
                            .font(.body.italic()).foregroundStyle(Theme.warm.opacity(0.6))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .id("heard")
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 20)
            }
            .onChange(of: session.liveLines.last?.text) { withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
            .onChange(of: session.heard) { proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }

    private var controls: some View {
        VStack(spacing: 12) {
            if session.active {
                HStack(alignment: .bottom, spacing: 10) {
                    TextField("Write to your guide…", text: $typed, axis: .vertical)
                        .lineLimit(typing ? 5...12 : 2...6)
                        .focused($typing)
                        .padding(12)
                        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.12)))
                    VStack(spacing: 8) {
                        Button {
                            session.send(typed)
                            typed = ""
                            typing = false
                        } label: {
                            Image(systemName: "arrow.up.circle.fill").font(.system(size: 34))
                        }
                        .disabled(typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .tint(Theme.heart)
                        Button {
                            session.talkNow()
                        } label: {
                            Image(systemName: session.phase == .listening ? "mic.fill" : "mic")
                                .font(.title2).frame(width: 34, height: 34)
                        }
                        .tint(Theme.warm)
                    }
                }
                Button(role: .destructive) { session.end() } label: {
                    Text(session.saveAudio || session.saveTranscript ? "End & save session" : "End session")
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
            } else {
                Button { session.begin() } label: {
                    Label("Begin meditation", systemImage: "heart").frame(maxWidth: .infinity).padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.heart.opacity(0.8))
                Button { session.playAffirmations() } label: {
                    Label("Play affirmations", systemImage: "sparkles").frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .tint(Theme.warm)
                .disabled(Store.shared.desires.isEmpty)
                if Store.shared.desires.isEmpty {
                    Text("Tip: add what you'd like to work with in Settings › What you'd like to accept.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .padding()
    }
}

/// A soft glowing heart light that breathes slowly.
struct HeartOrb: View {
    var phase: SessionModel.Phase
    var paused = false
    @State private var breathe = false

    var body: some View {
        ZStack {
            ForEach(0..<3) { i in
                Circle()
                    .fill(RadialGradient(colors: [color.opacity(0.55 - Double(i) * 0.15), .clear],
                                         center: .center, startRadius: 4, endRadius: 140))
                    .scaleEffect(breathe ? 1.0 + Double(i) * 0.18 : 0.72 + Double(i) * 0.1)
            }
            Image(systemName: paused ? "pause.fill" : "heart.fill")
                .font(.system(size: 44))
                .foregroundStyle(color.opacity(0.9))
                .scaleEffect(breathe ? 1.08 : 0.94)
                .contentTransition(.symbolEffect(.replace))
        }
        .saturation(paused ? 0.2 : 1)
        .opacity(paused ? 0.6 : 1)
        .animation(.easeInOut(duration: 0.4), value: paused)
        .onAppear {
            // About 5 seconds in, 5 seconds out.
            withAnimation(.easeInOut(duration: 5).repeatForever(autoreverses: true)) { breathe = true }
        }
    }

    private var color: Color { phase == .listening ? Theme.warm : Theme.heart }
}

import SwiftUI

struct SessionView: View {
    @Bindable var session: SessionModel
    @State private var showSettings = false
    @State private var showRecordings = false
    @State private var showTranscript = true
    @State private var typed = ""
    @FocusState private var typing: Bool

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                VStack(spacing: 0) {
                    HeartOrb(phase: session.phase)
                        .frame(height: showTranscript ? 200 : 380)
                        .padding(.top, 8)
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
                    Button { withAnimation { showTranscript.toggle() } } label: {
                        Image(systemName: showTranscript ? "text.bubble.fill" : "text.bubble")
                    }
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                        .disabled(session.active)
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $showRecordings) { RecordingsView() }
            .alert("Something went wrong", isPresented: .constant(session.error != nil)) {
                Button("OK") { session.error = nil }
            } message: { Text(session.error ?? "") }
        }
    }

    private var status: String {
        switch session.phase {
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
                    ForEach(session.visibleMessages) { m in
                        Text(m.text.replacingOccurrences(of: "[pause]", with: "…"))
                            .font(m.role == .user ? .body.italic() : .body)
                            .foregroundStyle(m.role == .user ? Theme.warm : .primary.opacity(0.9))
                            .frame(maxWidth: .infinity, alignment: m.role == .user ? .trailing : .leading)
                            .id(m.id)
                    }
                }
                .padding(.horizontal, 20)
            }
            .onChange(of: session.visibleMessages.last?.text) {
                if let id = session.visibleMessages.last?.id { withAnimation { proxy.scrollTo(id, anchor: .bottom) } }
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 12) {
            if session.active {
                HStack {
                    TextField("Type to your guide", text: $typed)
                        .textFieldStyle(.roundedBorder)
                        .focused($typing)
                        .submitLabel(.send)
                        .onSubmit { session.send(typed); typed = "" }
                    Button {
                        session.talkNow()
                    } label: {
                        Image(systemName: session.phase == .listening ? "mic.fill" : "mic")
                            .font(.title2).frame(width: 44, height: 44)
                    }
                    .tint(Theme.warm)
                }
                Button(role: .destructive) { session.end() } label: {
                    Text("End & save session").frame(maxWidth: .infinity).padding(.vertical, 6)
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
    @State private var breathe = false

    var body: some View {
        ZStack {
            ForEach(0..<3) { i in
                Circle()
                    .fill(RadialGradient(colors: [color.opacity(0.55 - Double(i) * 0.15), .clear],
                                         center: .center, startRadius: 4, endRadius: 140))
                    .scaleEffect(breathe ? 1.0 + Double(i) * 0.18 : 0.72 + Double(i) * 0.1)
            }
            Image(systemName: "heart.fill")
                .font(.system(size: 44))
                .foregroundStyle(color.opacity(0.9))
                .scaleEffect(breathe ? 1.08 : 0.94)
        }
        .onAppear {
            // About 5 seconds in, 5 seconds out.
            withAnimation(.easeInOut(duration: 5).repeatForever(autoreverses: true)) { breathe = true }
        }
    }

    private var color: Color { phase == .listening ? Theme.warm : Theme.heart }
}

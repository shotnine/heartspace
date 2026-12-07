import AVFoundation
import MediaPlayer
import SwiftUI

/// Plays a saved session with a transcript that follows along. Tap a line to jump there.
@MainActor
@Observable
final class Playback {
    let url: URL
    private(set) var cues: [Cue] = []
    private(set) var timed = false
    private(set) var duration: Double = 0
    var current: Double = 0
    private(set) var isPlaying = false
    var rate: Float = 1 { didSet { player?.rate = rate; updateNowPlaying() } }

    private var player: AVAudioPlayer?
    private var ticker: Task<Void, Never>?
    private var finishObserver: FinishObserver?

    init(url: URL) {
        self.url = url
        (cues, timed) = Transcript.load(for: url)
        player = try? AVAudioPlayer(contentsOf: url)
        player?.enableRate = true
        player?.prepareToPlay()
        duration = player?.duration ?? 0
        let obs = FinishObserver { [weak self] in self?.didFinish() }
        finishObserver = obs
        player?.delegate = obs
    }

    var hasAudio: Bool { player != nil }

    /// A copy of the transcript as a .txt in the temp folder, for exporting.
    func transcriptFile() -> URL? {
        guard !cues.isEmpty else { return nil }
        let name = url.deletingPathExtension().lastPathComponent + " transcript.txt"
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let text = timed ? Transcript.text(cues)
            : cues.map { ($0.role == .you ? "You: " : "Guide: ") + $0.text }.joined(separator: "\n\n")
        return (try? text.write(to: tmp, atomically: true, encoding: .utf8)) != nil ? tmp : nil
    }

    var plainText: String {
        timed ? Transcript.text(cues) : cues.map { ($0.role == .you ? "You: " : "Guide: ") + $0.text }.joined(separator: "\n\n")
    }

    var title: String { url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "HeartSpace ", with: "") }

    /// Index of the line being heard now.
    var currentIndex: Int? {
        guard timed, !cues.isEmpty else { return nil }
        return cues.lastIndex { $0.t <= current + 0.15 }
    }

    func toggle() { isPlaying ? pause() : play() }

    func play() {
        guard let player else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        player.rate = rate
        player.play()
        isPlaying = true
        startTicker()
        setUpRemoteCommands()
        updateNowPlaying()
    }

    func pause() {
        player?.pause()
        isPlaying = false
        ticker?.cancel()
        updateNowPlaying()
    }

    func seek(to t: Double) {
        let t = max(0, min(duration, t))
        player?.currentTime = t
        current = t
        updateNowPlaying()
    }

    func skip(_ by: Double) { seek(to: (player?.currentTime ?? current) + by) }

    func jump(to cue: Cue) {
        seek(to: max(0, cue.t - 0.2))
        if !isPlaying { play() }
    }

    func stop() {
        player?.stop()
        isPlaying = false
        ticker?.cancel()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        let c = MPRemoteCommandCenter.shared()
        [c.playCommand, c.pauseCommand, c.togglePlayPauseCommand, c.skipForwardCommand,
         c.skipBackwardCommand, c.changePlaybackPositionCommand].forEach { $0.removeTarget(nil) }
    }

    private func didFinish() {
        isPlaying = false
        ticker?.cancel()
        current = duration
        updateNowPlaying()
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let p = self.player else { return }
                self.current = p.currentTime
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    // MARK: Lock screen / Control Center

    private var remoteReady = false

    private func setUpRemoteCommands() {
        guard !remoteReady else { return }
        remoteReady = true
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in self?.play(); return .success }
        c.pauseCommand.addTarget { [weak self] _ in self?.pause(); return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in self?.toggle(); return .success }
        c.skipForwardCommand.preferredIntervals = [15]
        c.skipBackwardCommand.preferredIntervals = [15]
        c.skipForwardCommand.addTarget { [weak self] _ in self?.skip(15); return .success }
        c.skipBackwardCommand.addTarget { [weak self] _ in self?.skip(-15); return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.seek(to: e.positionTime)
            return .success
        }
    }

    private func updateNowPlaying() {
        // Kept generic on purpose: the lock screen shows no session content.
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: "Meditation",
            MPMediaItemPropertyArtist: "HeartSpace",
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: player?.currentTime ?? current,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0,
        ]
    }
}

private final class FinishObserver: NSObject, AVAudioPlayerDelegate {
    let onFinish: @MainActor () -> Void
    init(_ f: @escaping @MainActor () -> Void) { onFinish = f }
    func audioPlayerDidFinishPlaying(_: AVAudioPlayer, successfully _: Bool) {
        Task { @MainActor in onFinish() }
    }
}

struct PlayerView: View {
    @State private var playback: Playback
    @State private var follow = true
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0
    @State private var exporting: [URL] = []

    init(url: URL) { _playback = State(initialValue: Playback(url: url)) }

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 0) {
                transcript
                if playback.hasAudio { controls }
            }
        }
        .navigationTitle(playback.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if playback.timed, playback.hasAudio {
                Button { follow.toggle() } label: {
                    Image(systemName: follow ? "text.line.first.and.arrowtriangle.forward" : "text.alignleft")
                }
                .accessibilityLabel(follow ? "Following audio" : "Not following audio")
            }
            Menu {
                Button { if let u = playback.transcriptFile() { exporting = [u] } } label: {
                    Label("Export transcript…", systemImage: "square.and.arrow.up")
                }
                Button { UIPasteboard.general.string = playback.plainText } label: {
                    Label("Copy transcript", systemImage: "doc.on.doc")
                }
            } label: { Image(systemName: "ellipsis.circle") }
            .disabled(playback.cues.isEmpty)
        }
        .fileMover(isPresented: Binding(get: { !exporting.isEmpty }, set: { if !$0 { exporting = [] } }),
                   files: exporting) { _ in exporting = [] }
        .onDisappear { playback.stop() }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if playback.cues.isEmpty {
                        Text("No transcript was saved with this session.").foregroundStyle(.secondary).padding(.top, 40)
                    }
                    ForEach(Array(playback.cues.enumerated()), id: \.element.id) { i, cue in
                        line(cue, active: i == playback.currentIndex)
                            .id(cue.id)
                            .onTapGesture { if playback.timed, playback.hasAudio { playback.jump(to: cue); follow = true } }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .simultaneousGesture(DragGesture().onChanged { _ in follow = false })
            .onChange(of: playback.currentIndex) { _, i in
                guard follow, let i, playback.cues.indices.contains(i) else { return }
                withAnimation(.easeInOut(duration: 0.4)) { proxy.scrollTo(playback.cues[i].id, anchor: .center) }
            }
        }
    }

    private func line(_ cue: Cue, active: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if playback.timed {
                Text(Transcript.time(cue.t)).font(.caption.monospacedDigit()).foregroundStyle(.tertiary).frame(width: 44, alignment: .leading)
            }
            Text(cue.text.replacingOccurrences(of: "[pause]", with: "…"))
                .font(cue.role == .you ? .body.italic() : .body)
                .foregroundStyle(cue.role == .you ? Theme.warm : .primary)
                .opacity(active || !playback.timed ? 1 : 0.55)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(active ? Theme.heart.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
    }

    private var controls: some View {
        VStack(spacing: 10) {
            Slider(value: Binding(
                get: { scrubbing ? scrubValue : playback.current },
                set: { scrubValue = $0 }
            ), in: 0...max(1, playback.duration)) { editing in
                if editing { scrubValue = playback.current; scrubbing = true } else { playback.seek(to: scrubValue); scrubbing = false }
            }
            .tint(Theme.heart)
            HStack {
                Text(Transcript.time(scrubbing ? scrubValue : playback.current))
                Spacer()
                Text("-" + Transcript.time(playback.duration - (scrubbing ? scrubValue : playback.current)))
            }
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)

            HStack(spacing: 36) {
                Menu {
                    ForEach([0.75, 1.0, 1.25, 1.5], id: \.self) { r in
                        Button(String(format: "%.2g×", r)) { playback.rate = Float(r) }
                    }
                } label: {
                    Text(String(format: "%.2g×", playback.rate)).font(.callout.monospacedDigit()).frame(width: 44)
                }
                Button { playback.skip(-15) } label: { Image(systemName: "gobackward.15").font(.title2) }
                Button { playback.toggle() } label: {
                    Image(systemName: playback.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 56))
                }
                Button { playback.skip(15) } label: { Image(systemName: "goforward.15").font(.title2) }
                Color.clear.frame(width: 44, height: 1)
            }
            .tint(Theme.heart)
            .foregroundStyle(Theme.heart)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(.ultraThinMaterial)
    }
}

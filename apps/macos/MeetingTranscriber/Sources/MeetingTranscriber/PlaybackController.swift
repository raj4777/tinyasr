import AVFoundation
import Foundation

@MainActor
final class PlaybackController: ObservableObject {
    @Published var isPlaying = false
    @Published var currentTime: Float = 0
    @Published var duration: Float = 0
    /// Loudness outline of the loaded file; empty until it has been read.
    @Published var peaks: [Float] = []
    private var peakTask: Task<Void, Never>?
    @Published var followSegmentID: UUID?

    private var player: AVAudioPlayer?
    private var timer: Timer?
    var onTick: ((Float) -> Void)?

    var hasAudio: Bool { player != nil }

    /// Loads the first file that really contains audio.
    func load(_ urls: [URL]) {
        stop()
        player = urls.lazy.compactMap { try? AVAudioPlayer(contentsOf: $0) }.first { $0.duration > 0 }
        peaks = []
        peakTask?.cancel()
        if let url = player?.url {
            peakTask = Task { [weak self] in
                let found = await Task.detached(priority: .utility) {
                    (try? AudioImport.loadMono16k(url)).map { Waveform.peaks($0, count: 2000) } ?? []
                }.value
                // Another meeting may have been opened meanwhile.
                if !Task.isCancelled { self?.peaks = found }
            }
        }
        player?.prepareToPlay()
        duration = Float(player?.duration ?? 0)
        currentTime = 0
        followSegmentID = nil
    }

    func play() {
        guard let player else { return }
        player.play()
        isPlaying = true
        startTimer()
    }

    func pause() {
        player?.pause()
        isPlaying = false
    }

    func toggle() {
        if isPlaying { pause() } else { play() }
    }

    func seek(_ time: Float) {
        player?.currentTime = TimeInterval(max(0, time))
        currentTime = time
        onTick?(time)
    }

    func replayBackFive() {
        seek(max(0, currentTime - 5))
        if !isPlaying { play() }
    }

    func stop() {
        player?.stop()
        isPlaying = false
        timer?.invalidate()
        timer = nil
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let player = self.player else { return }
                self.currentTime = Float(player.currentTime)
                self.isPlaying = player.isPlaying
                self.onTick?(self.currentTime)
            }
        }
    }
}

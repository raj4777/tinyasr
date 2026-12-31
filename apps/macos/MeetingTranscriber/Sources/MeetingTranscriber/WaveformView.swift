import SwiftUI

enum Waveform {
    /// 0…1 bar height on a -54…0 dB scale, so quiet speech is still visible.
    static func height(_ peak: Float) -> CGFloat {
        CGFloat(max(0, min(1, 1 + 20 * log10(max(peak, 1e-6)) / 54)))
    }

    /// Loudest sample in each of `count` equal parts.
    static func peaks(_ pcm: [Float], count: Int) -> [Float] {
        guard !pcm.isEmpty, count > 0 else { return [] }
        return pcm.withUnsafeBufferPointer { samples in
            (0..<count).map { i in
                let from = samples.count * i / count
                let to = max(from + 1, samples.count * (i + 1) / count)
                var top: Float = 0
                for k in from..<min(to, samples.count) { top = max(top, abs(samples[k])) }
                return top
            }
        }
    }
}

/// Scrolling waveform of the last seconds; the newest sound is at the right edge.
struct LiveWaveform: View {
    var name: String
    var symbol: String
    var peaks: [Float]
    var tint: Color

    var body: some View {
        HStack(spacing: 10) {
            Label(name, systemImage: symbol).font(.callout).foregroundStyle(.secondary).frame(width: 90, alignment: .leading)
            Canvas { context, size in
                let step: CGFloat = 4
                let visible = peaks.suffix(Int(size.width / step))
                var x = size.width - CGFloat(visible.count) * step
                for peak in visible {
                    let h = max(2, Waveform.height(peak) * size.height)
                    context.fill(Path(roundedRect: CGRect(x: x, y: (size.height - h) / 2, width: 2.5, height: h), cornerRadius: 1.25), with: .color(tint))
                    x += step
                }
            }
            .frame(height: 36)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) waveform")
    }
}

/// Waveform of a whole meeting. Click or drag to move the playhead.
struct SeekWaveform: View {
    @ObservedObject var playback: PlaybackController

    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in
                let step: CGFloat = 3
                let bars = Int(size.width / step)
                guard bars > 0 else { return }
                let played = size.width * CGFloat(playback.currentTime / max(playback.duration, 0.1))
                for i in 0..<bars {
                    var peak: Float = 0
                    if !playback.peaks.isEmpty {
                        let from = playback.peaks.count * i / bars
                        let to = min(playback.peaks.count, max(from + 1, playback.peaks.count * (i + 1) / bars))
                        peak = playback.peaks[from..<to].max() ?? 0
                    }
                    let h = max(2, Waveform.height(peak) * size.height)
                    let x = CGFloat(i) * step
                    context.fill(Path(roundedRect: CGRect(x: x, y: (size.height - h) / 2, width: 2, height: h), cornerRadius: 1), with: .color(x < played ? .accentColor : .secondary.opacity(0.45)))
                }
                context.fill(Path(CGRect(x: min(played, size.width - 1.5), y: 0, width: 1.5, height: size.height)), with: .color(.primary))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                playback.seek(playback.duration * Float(max(0, min(1, drag.location.x / max(geo.size.width, 1)))))
            })
        }
        .frame(height: 36)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Position")
        .accessibilityValue("\(clock(playback.currentTime)) of \(clock(playback.duration))")
        .accessibilityAdjustableAction { direction in
            let delta: Float = direction == .increment ? 5 : -5
            playback.seek(max(0, min(playback.duration, playback.currentTime + delta)))
        }
    }
}

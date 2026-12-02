import BitSpringModel
import SwiftUI

/// L and R level meters, 30 segments from −60 dB. They ask the core for the level once per
/// 40 ms while music plays, and keep going after a stop only until they have fallen back to rest.
struct LevelMeters: View {
    @Environment(AppModel.self) private var model
    @State private var meters = MeterState()

    var body: some View {
        let playing = model.store.playing
        VStack(spacing: 8) {
            MeterRow(name: "L", channel: 0, meters: meters)
            MeterRow(name: "R", channel: 1, meters: meters)
        }
        // A level meter reads left to right in every language, like a scale.
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
        .task(id: playing) {
            let start = ContinuousClock.now
            while playing || !meters.ballistics.atRest {
                let peaks = playing ? await model.store.meter() : []
                let ms = start.duration(to: .now).components
                meters.ballistics.step(peaks, nowMs: ms.seconds * 1000 + ms.attoseconds / 1_000_000_000_000_000)
                do { try await Task.sleep(for: MeterBallistics.frame) } catch { return }
            }
        }
    }
}

/// The ballistics, kept by the view and read by its rows when they draw.
@MainActor
@Observable
final class MeterState {
    var ballistics = MeterBallistics()
}

private struct MeterRow: View {
    let name: String
    let channel: Int
    let meters: MeterState
    /// The figure's column, as wide as "−60" at the reader's text size.
    @ScaledMetric(relativeTo: .caption) private var figureWidth: CGFloat = 30

    var body: some View {
        HStack(spacing: 10) {
            Text(name)
                .font(BrandType.caption)
                .foregroundStyle(Palette.mist)
                .fixedSize()
            Canvas { context, size in
                let b = meters.ballistics
                let gap: CGFloat = 3
                let segments = MeterBallistics.segments
                let w = (size.width - gap * CGFloat(segments - 1)) / CGFloat(segments)
                let hold = b.holdSegment(channel)
                for i in 0..<segments {
                    let db = MeterBallistics.segmentDb(i)
                    let lit = b.level[channel] >= db - 0.01 || i == hold
                    let color = !lit ? Palette.track : db > -1 ? Palette.alarm : Palette.played
                    let rect = CGRect(x: CGFloat(i) * (w + gap), y: 0, width: w, height: size.height)
                    context.fill(RoundedRectangle(cornerRadius: 1).path(in: rect), with: .color(color))
                }
            }
            .frame(height: 11)
            Text(meters.ballistics.figure(channel))
                .font(BrandType.figures)
                .foregroundStyle(Palette.mist)
                .lineLimit(1)
                .fixedSize()
                .frame(minWidth: figureWidth, alignment: .trailing)
        }
    }
}

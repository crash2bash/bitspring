import BitSpringModel
import SwiftUI

/// L and R level meters (design/mock `.meters`): 30 segments from −60 dB, 2.5 apart, lit to the
/// level, the held peak in the signal's colour (red within 1 dB of full scale), the figure beside
/// each, and the scale under them. They ask the core for the level once per 40 ms while music
/// plays, and draw every frame of the display (120 a second where it has them), the ballistics
/// moved on by the time each frame took, until they have fallen back to rest.
struct LevelMeters: View {
    var compact = false
    @Environment(AppModel.self) private var model
    @State private var meters = FrameMeters()
    /// The label's and the figure's columns at the reader's text size.
    @ScaledMetric(relativeTo: .caption) private var labelWidth: CGFloat = 12
    @ScaledMetric(relativeTo: .caption) private var figureWidth: CGFloat = 30

    var body: some View {
        let playing = model.store.playing
        let peak = Look.live(model.store.signal)
        TimelineView(.animation(minimumInterval: nil, paused: !playing && meters.resting)) { context in
            let b = meters.frame(at: context.date)
            VStack(spacing: compact ? 3 : 7) {
                MeterRow(name: "L", channel: 0, ballistics: b, peak: peak, labelWidth: labelWidth, figureWidth: figureWidth)
                MeterRow(name: "R", channel: 1, ballistics: b, peak: peak, labelWidth: labelWidth, figureWidth: figureWidth)
                MeterScale()
                    .padding(.leading, labelWidth + 9)
                    .padding(.trailing, figureWidth + 9)
                    .padding(.top, -1)
            }
        }
        // A level meter reads left to right in every language, like a scale.
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
        .task(id: playing) {
            meters.resting = false
            while playing {
                meters.peaks = await model.store.meter()
                do { try await Task.sleep(for: MeterBallistics.frame) } catch { return }
            }
            meters.peaks = []
        }
    }
}

/// The ballistics, kept by the view and read by its rows when they draw (the Mac's meters).
@MainActor
@Observable
final class MeterState {
    var ballistics = MeterBallistics()
}

/// The ballistics, moved on by each frame drawn (not observed: the timeline redraws them), and
/// the last level heard (the phone's meters).
@MainActor
@Observable
final class FrameMeters {
    @ObservationIgnored private var ballistics = MeterBallistics()
    @ObservationIgnored private var last: Date?
    @ObservationIgnored var peaks: [Double] = []
    /// Fallen back to rest with nothing playing: the timeline may stop.
    var resting = true

    /// The ballistics at `date` (a frame being drawn).
    func frame(at date: Date) -> MeterBallistics {
        let elapsed = last.map { date.timeIntervalSince($0) * 1000 } ?? 40
        last = date
        ballistics.advance(peaks, nowMs: Int64(date.timeIntervalSinceReferenceDate * 1000), elapsedMs: elapsed)
        if peaks.isEmpty, ballistics.atRest, !resting {
            // (After this frame: not while the view is being drawn.)
            Task { @MainActor in self.resting = true }
        }
        return ballistics
    }
}

private struct MeterRow: View {
    let name: String
    let channel: Int
    let ballistics: MeterBallistics
    let peak: Color
    let labelWidth: CGFloat
    let figureWidth: CGFloat

    var body: some View {
        HStack(spacing: 9) {
            Text(verbatim: name)
                .font(Look.font(.regular, 12, .caption))
                .foregroundStyle(Look.mistDim)
                .frame(width: labelWidth, alignment: .leading)
            Canvas { context, size in
                let b = ballistics
                let gap: CGFloat = 2.5
                let n = MeterBallistics.segments
                let w = (size.width - gap * CGFloat(n - 1)) / CGFloat(n)
                let hold = b.holdSegment(channel)
                for i in 0..<n {
                    let db = MeterBallistics.segmentDb(i)
                    let lit = b.level[channel] >= db - 0.01
                    let color: Color = db > -1 && (lit || i == hold) ? Look.alarm : i == hold ? peak : lit ? Look.lit : Look.unlit
                    let rect = CGRect(x: CGFloat(i) * (w + gap), y: 0, width: w, height: size.height)
                    context.fill(RoundedRectangle(cornerRadius: 1.5).path(in: rect), with: .color(color))
                }
            }
            .frame(height: 11)
            Text(ballistics.figure(channel))
                .font(Look.font(.regular, 12, .caption, num: true))
                .foregroundStyle(Look.mist)
                .lineLimit(1)
                .fixedSize()
                .frame(minWidth: figureWidth, alignment: .trailing)
        }
    }
}

/// −60 … 0 under the meters (10.5, mist-dim), spread evenly from end to end as the design sets
/// them (`.scale`: space-between).
private struct MeterScale: View {
    private static let marks = ["−60", "−40", "−20", "−12", "−6", "0"]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(Self.marks.enumerated()), id: \.offset) { i, mark in
                if i > 0 { Spacer(minLength: 2) }
                Text(verbatim: mark)
                    .font(Look.font(.regular, 10.5, .caption2, num: true))
                    .foregroundStyle(Look.mistDim)
                    .fixedSize()
            }
        }
    }
}

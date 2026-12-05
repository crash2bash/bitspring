#if os(macOS)
import AppKit
import BitSpringModel
import SwiftUI

/// The source supplies one sample every 40 ms. Each of the 30 segments covers
/// 2 dB, larger than a single release step (0.8 dB).
struct MacMeterDisplay: NSViewRepresentable {
    let store: PlayerStore
    let playing: Bool
    let signal: SignalState

    func makeNSView(context: Context) -> Display { Display() }

    func updateNSView(_ view: Display, context: Context) {
        view.configure(store: store, playing: playing, signal: signal)
    }

    static func dismantleNSView(_ view: Display, coordinator: ()) { view.stop() }

    final class Display: NSView {
        private struct Reading: Equatable {
            let count: Int
            let hold: Int
            let figure: String

            init(_ ballistics: MeterBallistics, _ channel: Int) {
                let level = ballistics.level[channel] - MeterBallistics.floor + 0.01
                count = min(MeterBallistics.segments, Int(level * Double(MeterBallistics.segments) / -MeterBallistics.floor))
                hold = ballistics.holdSegment(channel)
                figure = ballistics.figure(channel)
            }
        }

        private var ballistics = MeterBallistics()
        private var readings = [Reading(MeterBallistics(), 0), Reading(MeterBallistics(), 1)]
        private weak var store: PlayerStore?
        private var playing = false
        private var signal = SignalState.none
        private var polling: Task<Void, Never>?
        private let epoch = ContinuousClock.now
        private let unlit = NSColor.white.withAlphaComponent(0.10)
        private let lit = NSColor(Color(hex: 0xDFE6E3))
        private let alarm = NSColor(Web.alarm)
        private var peak = NSColor(Web.live(.none))
        private let textAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont(name: Web.Face.regular.rawValue, size: 12) ?? NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor(Web.mist)
        ]

        private var barWidth: CGFloat = -1
        private var segments = NSBezierPath()

        override var isFlipped: Bool { true }

        private func barPath(width: CGFloat) -> NSBezierPath {
            if width != barWidth {
                barWidth = width
                let path = NSBezierPath()
                for i in 0..<MeterBallistics.segments {
                    let rect = NSRect(x: CGFloat(i) * (width + 2.5), y: 0, width: width, height: 11)
                    path.appendRoundedRect(rect, xRadius: 1.5, yRadius: 1.5)
                }
                segments = path
            }
            return segments
        }

        func configure(store: PlayerStore, playing: Bool, signal: SignalState) {
            if self.signal != signal {
                self.signal = signal
                peak = NSColor(Web.live(signal))
                needsDisplay = true
            }
            self.store = store
            self.playing = playing
            updatePolling()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(updatePolling), name: NSWindow.didChangeOcclusionStateNotification, object: window)
            }
            updatePolling()
        }

        func stop() {
            polling?.cancel()
            polling = nil
        }

        @objc private func updatePolling() {
            guard window?.occlusionState.contains(.visible) == true else {
                stop()
                ballistics = MeterBallistics()
                updateReadings()
                return
            }
            guard polling == nil, playing || !ballistics.atRest, let store else { return }
            polling = Task { [weak self] in
                while let self, !Task.isCancelled {
                    let peaks = playing ? await store.meter() : []
                    guard !Task.isCancelled else { return }
                    let elapsed = epoch.duration(to: .now).components
                    ballistics.step(peaks, nowMs: elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000)
                    updateReadings()
                    if !playing && ballistics.atRest {
                        polling = nil
                        return
                    }
                    do { try await Task.sleep(for: MeterBallistics.frame) } catch { return }
                }
            }
        }

        private func updateReadings() {
            let next = [Reading(ballistics, 0), Reading(ballistics, 1)]
            if next != readings {
                readings = next
                needsDisplay = true
            }
        }

        override func draw(_ dirtyRect: NSRect) {
            let gap: CGFloat = 2.5
            let count = MeterBallistics.segments
            let width = max(0, (bounds.width - 39 - gap * CGFloat(count - 1)) / CGFloat(count))
            for (channel, reading) in readings.enumerated() {
                let top = CGFloat(channel) * 21
                let path = barPath(width: width)
                NSGraphicsContext.saveGraphicsState()
                let transform = NSAffineTransform()
                transform.translateX(by: 0, yBy: top + 1.5)
                transform.concat()
                path.addClip()
                let stride = width + gap
                let bar = NSRect(x: 0, y: 0, width: CGFloat(count) * stride, height: 11)
                unlit.setFill()
                bar.fill()
                lit.setFill()
                NSRect(x: 0, y: 0, width: max(0, CGFloat(reading.count) * stride - gap), height: 11).fill()
                if reading.hold >= 0 {
                    peak.setFill()
                    NSRect(x: CGFloat(reading.hold) * stride, y: 0, width: width, height: 11).fill()
                }
                if reading.count == count || reading.hold == count - 1 {
                    alarm.setFill()
                    NSRect(x: CGFloat(count - 1) * stride, y: 0, width: width, height: 11).fill()
                }
                NSGraphicsContext.restoreGraphicsState()
                let figure = reading.figure as NSString
                let size = figure.size(withAttributes: textAttributes)
                figure.draw(at: NSPoint(x: bounds.width - size.width, y: top + (14 - size.height) / 2), withAttributes: textAttributes)
            }
        }
    }
}
#endif

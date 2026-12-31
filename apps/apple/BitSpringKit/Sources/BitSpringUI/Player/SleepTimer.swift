import BitSpringModel
import SwiftUI

/// `content` with the whole seconds left on `timer` (nil: none is set, or it is for the end of
/// the track), made again as each second passes, and nothing else with it. It stands still while
/// the app is out of sight.
struct SleepCountdown<Content: View>: View {
    let timer: SleepTimer?
    @ViewBuilder let content: (Int?) -> Content

    var body: some View {
        TimelineView(SleepSeconds(timer: timer)) { _ in
            content(timer?.secondsLeft())
        }
    }
}

/// The moments the time left on a sleep timer changes, until it is over.
private struct SleepSeconds: TimelineSchedule {
    let timer: SleepTimer?

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> [Date] {
        let changes = timer.map { Array($0.changes(from: SleepTimer.clock())) } ?? []
        return [startDate] + changes.map { startDate.addingTimeInterval(Double($0) / 1000) }
    }
}

/// The sleep timer's key (Android's SleepKey): a moon, dim while no timer is set; lit while one
/// runs, with the time left under it, or the dot of every key that is on for the end of the
/// track. A tap opens its sheet.
struct SleepKey: View {
    static let side: CGFloat = 44
    private static let icon: CGFloat = 20

    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let store = model.store
        let timer = store.sleep
        SleepCountdown(timer: timer) { left in
            BareKey(side: Self.side, iconSide: Self.icon, colour: timer == nil ? Look.mistDim : Look.porcelain, on: timer != nil && left == nil, enabled: !store.testing, label: s.t("sleep.title")) {
                model.sheet = .sleep
            } icon: {
                PathIcon(layers: DesignIcon.moon, side: Self.icon)
                    .offset(y: left == nil ? 0 : -6)
            }
            .accessibilityValue(s.sleepState(timer, left: left) ?? "")
            .overlay(alignment: .bottom) {
                if let left {
                    // (Never cut short, which would read as another time: smaller instead. The
                    // sheet and VoiceOver have it at any text size.)
                    Text(Format.clock(Double(left)))
                        .font(Look.font(.medium, 11.5, .caption2, num: true))
                        .foregroundStyle(Look.porcelain)
                        .dynamicTypeSize(...DynamicTypeSize.xLarge)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .padding(.bottom, 1)
                        .environment(\.layoutDirection, .leftToRight)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.opacity)
                }
            }
        }
        .animation(Motion.moving(Motion.control, reduceMotion), value: timer)
        .help(s.t("sleep.title"))
    }
}

/// The sleep timer's sheet.
struct SleepSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        SheetFrame(title: s.t("sleep.title")) {
            ScrollView {
                SleepChoices { model.sheet = nil }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
            }
        }
    }
}

/// What the sleep timer does or how long it still has, the times to choose from, the end of the
/// track (while there is one), and off. A choice starts it over (`picked`: the sheet closes).
struct SleepChoices: View {
    let picked: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let store = model.store
        let timer = store.sleep
        let atTrackEnd = timer != nil && timer?.endsAt == nil
        VStack(alignment: .leading, spacing: 18) {
            SleepCountdown(timer: timer) { left in
                HelpText(s.sleepState(timer, left: left) ?? s.t(model.platform == .mac ? "sleep.helpComputer" : "sleep.help"))
                    .monospacedDigit()
            }
            Wrap(spacing: 10) {
                ForEach(SleepTimer.minutes, id: \.self) { n in
                    key(s.t("sleep.minutes", ["n": s.num(n)])) { store.sleepIn(n) }
                }
                key(s.t("sleep.track"), chosen: atTrackEnd) { store.sleepAfterTrack() }
                    .disabled(!store.canSleepAfterTrack)
            }
            if timer != nil {
                CardButton(s.t("sleep.off")) {
                    store.sleepOff()
                    picked()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func key(_ name: String, chosen: Bool = false, set: @escaping () -> Void) -> some View {
        Button {
            set()
            picked()
        } label: {
            HStack(spacing: 7) {
                if chosen { Image(systemName: "checkmark").font(.system(size: 13, weight: .semibold)).accessibilityHidden(true) }
                Text(name).font(BrandType.labelLarge)
            }
            .padding(.horizontal, 4)
            .frame(minHeight: 32)
        }
        .glassButton()
        .tint(Palette.porcelain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

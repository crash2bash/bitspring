// Display.svelte's ballistics, as Android's MeterBallisticsTest checks them: instant attack,
// 0.8 dB per 40 ms release, a 1.5 s peak hold.

import Testing

@testable import BitSpringModel

@Suite struct MeterBallisticsTests {
    @Test func attackIsInstantAndReleaseIsSlow() {
        var b = MeterBallistics()
        b.step([-10, -20], nowMs: 0)
        #expect(b.level == [-10, -20])
        b.step([-60, -60], nowMs: 40)
        #expect(abs(b.level[0] - -10.8) < 1e-9)
        #expect(b.figure(0) == "−11")
    }

    @Test func peakHoldsThenSinks() {
        var b = MeterBallistics()
        b.step([-6, -6], nowMs: 0)
        var t: Int64 = 0
        while t + 40 <= 1500 {
            t += 40
            b.step([-60, -60], nowMs: t)
        }
        #expect(b.hold[0] == -6)
        b.step([-60, -60], nowMs: 1540)
        #expect(abs(b.hold[0] - -6.4) < 1e-9)
        #expect((0..<30).contains(b.holdSegment(0)))
    }

    @Test func comesToRest() {
        var b = MeterBallistics()
        b.step([-3, -3], nowMs: 0)
        var t: Int64 = 0
        while !b.atRest && t < 60_000 {
            t += 40
            b.step([], nowMs: t)
        }
        #expect(b.atRest)
        #expect(b.holdSegment(0) == -1)
        #expect(b.figure(1) == "−∞")
    }
}

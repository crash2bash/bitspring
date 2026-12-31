// The sleep timer as the page counts it down (sleepTimer.ts), as the Android app's SleepTimerTest. Run: npm test
import assert from "node:assert/strict";
import test from "node:test";
import { ranOut, secondsLeft, sleepFrom, untilNextSecond } from "./sleepTimer.ts";

test("the status says none, a time left or the end of the track", () => {
  assert.equal(sleepFrom(null, 0, null), null);
  // (An older core says nothing at all.)
  assert.equal(sleepFrom(undefined, 0, null), null);
  assert.deepEqual(sleepFrom({ endsAt: 1_860_000, leftMs: 1_800_000 }, 5000, null), { ends: 1_805_000 });
  assert.deepEqual(sleepFrom({ endsAt: null, leftMs: null }, 5000, null), { ends: null });
});

test("a timer that ran out during a blind test is told from one still set", () => {
  assert.ok(ranOut({ leftMs: 60_000 }, null));
  assert.ok(ranOut({ leftMs: 60_000 }, { leftMs: 0 }));
  assert.ok(!ranOut({ leftMs: 60_000 }, { leftMs: 100 }));
  assert.ok(!ranOut({ leftMs: 60_000 }, { leftMs: null }));
  assert.ok(!ranOut({ leftMs: null }, null));
  assert.ok(!ranOut(null, null));
});

test("the time left reaches zero only at the end", () => {
  assert.equal(secondsLeft(100_000, 40_000), 60);
  assert.equal(secondsLeft(100_000, 40_001), 60);
  assert.equal(secondsLeft(100_000, 41_000), 59);
  assert.equal(secondsLeft(100_000, 99_999), 1);
  assert.equal(secondsLeft(100_000, 100_000), 0);
  assert.equal(secondsLeft(100_000, 500_000), 0);
});

test("counted down, no second is skipped or shown twice", () => {
  const ends = 10_250.4;
  const shown = [];
  for (let now = 0; ; now += untilNextSecond(ends, now)) {
    shown.push(secondsLeft(ends, now));
    if (!shown.at(-1)) break;
  }
  assert.deepEqual(shown, [11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0]);
});

test("a status that says the same end changes nothing, whenever it arrives", () => {
  const was = sleepFrom({ leftMs: 600_000 }, 1000, null);
  // (Some answers take a little longer than others.)
  assert.equal(sleepFrom({ leftMs: 599_750 }, 1262, was), was);
  assert.equal(sleepFrom({ leftMs: 599_500 }, 1488, was), was);
  const end = sleepFrom({ leftMs: null }, 0, null);
  assert.equal(sleepFrom({ leftMs: null }, 9000, end), end);
});

test("another timer, or a clock that stood still, is taken over at once", () => {
  const was = sleepFrom({ leftMs: 600_000 }, 1000, null);
  assert.deepEqual(sleepFrom({ leftMs: 900_000 }, 2000, was), { ends: 902_000 });
  // The computer slept 5 minutes, and the page's clock with it: the core's went on.
  assert.deepEqual(sleepFrom({ leftMs: 299_000 }, 2000, was), { ends: 301_000 });
  assert.deepEqual(sleepFrom({ leftMs: null }, 2000, was), { ends: null });
  assert.deepEqual(sleepFrom({ leftMs: 60_000 }, 2000, { ends: null }), { ends: 62_000 });
  assert.equal(sleepFrom(null, 2000, was), null);
});

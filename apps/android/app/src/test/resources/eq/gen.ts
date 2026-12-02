// Reference numbers from the web UI's own maths (eqmath.ts, EqCurve.svelte's scale), for the
// Kotlin port's tests: node gen.ts > reference.json (from this folder; Node 23.6 or later runs TypeScript as it is)
import { bandDb, maxBoostDb, effectivePreamp, channelGainDb, response, isSplit, logspace, freqLabel, TEMPLATES, newBand, emptyPreset, sections, curveDb } from "../../../../../../desktop/src/lib/eqmath.ts";

const KINDS = ["peak", "lowShelf", "highShelf", "lowPass", "highPass", "bandPass", "notch", "allPass"] as const;
const PROBES = [10, 20, 63, 250, 1000, 3150, 8000, 12000, 19000, 21000, 23000];
const RATES = [44100, 48000, 192000];

const bands: any[] = [];
for (const kind of KINDS) {
  for (const fs of RATES) {
    for (const freq of [30, 1000, 15000, 22050, 30000]) {
      for (const q of [0.05, 0.71, 8, 60]) {
        const gains = kind === "peak" || kind === "lowShelf" || kind === "highShelf" ? [-12, 0, 6.5, 35] : [0];
        const slopes = kind === "lowPass" || kind === "highPass" ? [6, 12, 18, 24, 30, 36, 48, 3, 60] : [12];
        for (const gain of gains)
          for (const slope of slopes) {
            const b = newBand({ kind, freq, gain, q, slope });
            bands.push({ band: b, fs, db: PROBES.map((f) => bandDb(b, f, fs)), sections: sections(b, fs).length });
          }
      }
    }
  }
}
// A disabled band draws as if on (bandDb) and designs nothing (sections).
const off = newBand({ enabled: false, gain: 6 });
bands.push({ band: off, fs: 48000, db: PROBES.map((f) => bandDb(off, f, 48000)), sections: sections(off, 48000).length });

const presets: any[] = [];
const add = (p: any) => {
  const freqs = logspace(20, 20000, 97);
  const out: any = { preset: p, freqs, split: isSplit(p) };
  for (const fs of [44100, 48000, 96000]) {
    out[`fs${fs}`] = {
      maxBoost: maxBoostDb(p, fs),
      preamp: effectivePreamp(p, fs),
      gain: [channelGainDb(p, 0, fs), channelGainDb(p, 1, fs)],
      response: response(p, freqs, fs),
    };
  }
  out.curveDb = [5, 20, 31, 100, 990, 1000, 1500, 15000, 30000].map((f) => curveDb(p, f));
  presets.push(out);
};
add(emptyPreset("Empty"));
add({ ...emptyPreset("Tone"), bands: [newBand({ kind: "lowShelf", freq: 105, q: 0.71, gain: 6 }), newBand({ freq: 1000, q: 0.7, gain: -3 }), newBand({ kind: "highShelf", freq: 10000, q: 0.71, gain: 4 })] });
add({ ...emptyPreset("Fixed"), autoPreamp: false, preamp: -2, balance: 1.5, bands: [newBand({ freq: 60, gain: 8, q: 0.9 }), newBand({ kind: "notch", freq: 4000, q: 4 })] });
add({ ...emptyPreset("Split"), balance: -2.3, bands: [newBand({ freq: 2000, gain: 5, q: 2, channels: "left" }), newBand({ freq: 300, gain: -4, q: 1, channels: "right" }), newBand({ kind: "highPass", freq: 25, slope: 36, q: 0.71 }), newBand({ kind: "lowPass", freq: 18000, slope: 18 })] });
add({ ...emptyPreset("Curve"), curve: [[20, 4], [100, 2.5], [1000, 0], [3000, -2], [10000, 3], [20000, -6]], bands: [newBand({ freq: 500, gain: 2, q: 1.2 }), newBand({ freq: 9000, gain: 9, q: 3, enabled: false })] });
add({ ...emptyPreset("Cuts only"), bands: [newBand({ freq: 3000, gain: -6, q: 2 }), newBand({ kind: "bandPass", freq: 1000, q: 0.5 }), newBand({ kind: "allPass", freq: 700, q: 0.7 })] });
add({ ...emptyPreset("Disabled split"), bands: [newBand({ freq: 100, gain: 3, channels: "left", enabled: false })] });

// EqCurve.svelte's scale, at a phone's size.
const curve: any[] = [];
for (const [width, height, range] of [[360, 240, 12], [1080, 720, 6], [800, 300, 24]]) {
  const LO = 20, HI = 20000, PAD_T = 10, PAD_B = 22;
  const x = (f: number) => (Math.log10(f / LO) / Math.log10(HI / LO)) * width;
  const fx = (px: number) => LO * Math.pow(HI / LO, Math.min(1, Math.max(0, px / width)));
  const plotH = height - PAD_T - PAD_B;
  const y = (db: number) => PAD_T + plotH / 2 - (Math.max(-range * 1.2, Math.min(range * 1.2, db)) / range) * (plotH / 2);
  const dby = (py: number) => ((PAD_T + plotH / 2 - py) / (plotH / 2)) * range;
  const dbStep = range <= 6 ? 2 : range <= 12 ? 3 : 6;
  const dbLines = Array.from({ length: Math.floor(range / dbStep) * 2 + 1 }, (_, i) => (i - Math.floor(range / dbStep)) * dbStep);
  curve.push({
    width, height, range,
    x: [20, 31.5, 1000, 20000, 25000].map(x),
    fx: [-5, 0, width / 3, width, width + 9].map(fx),
    y: [-40, -range, -1.5, 0, 3.2, range, 40].map(y),
    dby: [0, PAD_T, height / 2, height - PAD_B, height].map(dby),
    dbLines,
    points: Math.max(64, Math.round(width / 2)),
  });
}
const roundF = (f: number) => (f < 100 ? Math.round(f * 10) / 10 : f < 1000 ? Math.round(f) : Math.round(f / 10) * 10);
const roundG = (g: number) => Math.round(g * 10) / 10;
const rounding = [12.345, 99.96, 99.94, 100.5, 456.5, 999.4, 999.6, 1234.5, 12345, 19995].map((f) => [f, roundF(f)]);
const gains = [-12.35, -0.05, 0.05, 0.15, 3.25, 7.849].map((g) => [g, roundG(g)]);

console.log(
  JSON.stringify({
    probes: PROBES,
    bands,
    presets,
    logspace: [logspace(20, 20000, 5), logspace(10, 22000, 481).filter((_, i) => i % 40 === 0)],
    labels: [5, 31.5, 99.94, 100, 350.5, 999, 1000, 1005, 1234, 9999, 10000, 12345, 15950, 20000].map((f) => [f, freqLabel(f)]),
    templates: TEMPLATES.map((t) => ({ key: t.key, preset: t.make("X") })),
    curve,
    roundF: rounding,
    roundG: gains,
  }, (_k, v) => (typeof v === "number" && !Number.isInteger(v) ? +v.toPrecision(13) : v)),
);
